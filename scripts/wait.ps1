# Usage: .\ai wait F001 TASK-001 [-Minutes 8]
# Waits for a background `.\ai implement` run and reports the outcome of THAT run. Exit codes:
#   0 = implemented   2 = blocked   3 = still running (call wait again)   1 = failed (agent error, no new report, or died)
#   4 = task too big for the context budget (Planner must split it)
param([string]$Feature, [string]$TaskId, [int]$Minutes = 0)
. "$PSScriptRoot/_lib.ps1"
if (-not $Feature -or -not $TaskId) { Fail 'usage: .\ai wait <F001> <TASK-ID> [-Minutes n]' }
if ($Minutes -le 0) { $Minutes = $WaitMinutes }
$t = "$(Get-FeatureDir $Feature)/tasks/$TaskId.md"
if (-not (Test-Rel $t)) { Fail "$t not found" }
$log = "$OutDir/$Feature-$TaskId-implement.log"
$pidFile = "$OutDir/$Feature-$TaskId-implement.pid"
$resultFile = "$OutDir/$Feature-$TaskId-implement.result"
$procId = 0
if (Test-Rel $pidFile) { $procId = [int]((Read-Text $pidFile).Trim()) }

function Show-Tail {
  foreach ($f in $log, "$log.err") {
    if ((Test-Rel $f) -and (Get-Item -LiteralPath (P $f)).Length -gt 0) {
      Write-Output "--- last lines of $f ---"; Get-Content -LiteralPath (P $f) -Tail 15
    }
  }
}

# The result file is written by implement at the end of each run and removed when a run starts,
# so it always belongs to the current attempt.
function Exit-WithResult {
  $r = (Read-Text $resultFile).Trim()
  $st = Get-Front $t 'status'
  if ($r -eq '0' -and $st -eq 'implemented') { Write-Output "$TaskId implemented"; exit 0 }
  if ($r -eq '4') { Write-Output "$TaskId is too big for the context budget; split it as Planner"; exit 4 }
  if ($r -eq '2') { Write-Output "$TaskId blocked by the implementer, read the report"; Show-Tail; exit 2 }
  Write-Output "$TaskId failed in this attempt (result $r, status '$st')"; Show-Tail; exit 1
}

$deadline = (Get-Date).AddMinutes($Minutes)
while ($true) {
  if (Test-Rel $resultFile) { Exit-WithResult }
  $alive = $false
  if ($procId) { $alive = [bool](Get-Process -Id $procId -ErrorAction SilentlyContinue) }
  if (-not $alive) {
    Start-Sleep -Seconds 2
    if (Test-Rel $resultFile) { Exit-WithResult }
    Write-Output "implementer process is not running and left no result for $TaskId"; Show-Tail; exit 1
  }
  if ((Get-Date) -gt $deadline) { Write-Output "$TaskId still running. Call .\ai wait again."; Show-Tail; exit 3 }
  Start-Sleep -Seconds 3
}
