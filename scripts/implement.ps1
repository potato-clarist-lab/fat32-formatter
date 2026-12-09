# Usage: .\ai implement F001 TASK-001 [-Implementer local] [-Model provider/model] [-Agent opencode] [-Background]
# Builds the task package and hands it to an implementer (profiles in $Implementers, .ai/config.ps1).
# -Background starts it in a separate process and returns at once; follow it with `.\ai wait F001 TASK-001`.
# Exit codes: 0 implemented, 2 blocked (implementer stopped and reported), 1 failed (agent error or no new report),
#             4 task too big for the implementer's context budget (nothing started; the Planner must split it).
# Each run is logged to $MetricsFile for `.\ai metrics`.
param(
  [string]$Feature, [string]$TaskId,
  [string]$Implementer, [string]$Model, [string]$Agent,
  [switch]$Background
)
. "$PSScriptRoot/_lib.ps1"
if (-not $Feature -or -not $TaskId) { Fail 'usage: .\ai implement <F001> <TASK-ID> [-Implementer name] [-Model m] [-Background]' }
$impl = Get-Implementer $Implementer $Model $Agent
$dir = Get-FeatureDir $Feature
$t = "$dir/tasks/$TaskId.md"
if (-not (Test-Rel $t)) { Fail "$t not found" }
$log = "$OutDir/$Feature-$TaskId-implement.log"
$pidFile = "$OutDir/$Feature-$TaskId-implement.pid"
$resultFile = "$OutDir/$Feature-$TaskId-implement.result"

# Every task runs on exactly task/<F>-<TASK>. This happens before any file is written.
Enter-TaskBranch $Feature $TaskId

# Local server: start it if it is down, refuse if the wrong model is loaded
if ($impl.HealthUrl) {
  $up = $false
  try { Invoke-RestMethod -Uri $impl.HealthUrl -TimeoutSec 3 | Out-Null; $up = $true } catch { }
  if (-not $up -and $impl.StartScript) {
    if (-not (Test-Path -LiteralPath $impl.StartScript)) { Fail "StartScript not found: $($impl.StartScript)" }
    Write-Host "server down, starting $($impl.StartScript)"
    Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $impl.StartScript + '"'))
    for ($i = 0; $i -lt 60 -and -not $up; $i++) {
      Start-Sleep -Seconds 5
      try { Invoke-RestMethod -Uri $impl.HealthUrl -TimeoutSec 3 | Out-Null; $up = $true } catch { }
    }
  }
  if (-not $up) { Fail "local model server not reachable at $($impl.HealthUrl). Start it first (or set StartScript)." }
  if ($impl.ServedModel) {
    $modelsUrl = ($impl.HealthUrl -replace '/health$', '') + '/v1/models'
    $ids = @()
    try { $ids = @((Invoke-RestMethod -Uri $modelsUrl -TimeoutSec 5).data | ForEach-Object { $_.id }) } catch { }
    if ($ids.Count -and ($ids -notcontains $impl.ServedModel)) {
      Fail ("server is running '" + ($ids -join ', ') + "' but implementer '$($impl.Name)' needs '$($impl.ServedModel)'. Restart llama-server with that model.")
    }
  }
}

if ($Background) {
  if (Test-Rel $resultFile) { Remove-Item -LiteralPath (P $resultFile) -Force }
  # Size check now, so the caller gets exit 4 at once instead of from `wait`
  & "$PSScriptRoot/pack-task.ps1" $Feature $TaskId -Implementer $impl.Name | Out-Null
  if ($LASTEXITCODE -eq 4) { exit 4 }
  if ($LASTEXITCODE -ne 0) { exit 1 }
  Set-TaskStatus $t 'doing'
  $args2 = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), $Feature, $TaskId, '-Implementer', $impl.Name)
  if ($Model) { $args2 += @('-Model', $Model) }
  if ($Agent) { $args2 += @('-Agent', $Agent) }
  $sp = @{ FilePath = (Get-Process -Id $PID).Path; ArgumentList = $args2; PassThru = $true
           RedirectStandardOutput = (P $log); RedirectStandardError = (P "$log.err") }
  if ($env:OS -eq 'Windows_NT') { $sp.WindowStyle = 'Hidden' }
  $proc = Start-Process @sp
  Write-Text $pidFile ([string]$proc.Id)
  Write-Output "started $TaskId with '$($impl.Name)' ($($impl.Agent) $($impl.Model)) in background, pid $($proc.Id)"
  Write-Output "log: $log    next: .\ai wait $Feature $TaskId"
  exit 0
}

if (Test-Rel $resultFile) { Remove-Item -LiteralPath (P $resultFile) -Force }
$started = (Get-Date).ToUniversalTime()
$pkg = & "$PSScriptRoot/pack-task.ps1" $Feature $TaskId -Implementer $impl.Name
if ($LASTEXITCODE -eq 4) { Write-Text $resultFile '4'; exit 4 }
if ($LASTEXITCODE -ne 0 -or -not $pkg) { exit 1 }
$pkg = @($pkg)[-1]
$pkgTokens = 0
if (Test-Rel "$OutDir/$Feature-$TaskId-task.tokens") { $pkgTokens = [int](Read-Text "$OutDir/$Feature-$TaskId-task.tokens").Trim() }
$peakBefore = Get-ServerPeakTokens $impl.MetricsUrl

# The package already contains the previous report as context. Move it aside so that only a
# report written in THIS attempt counts as completion evidence.
$rp = "$dir/reports/$TaskId.md"
$prev = "$dir/reports/$TaskId.prev.md"
New-Item -ItemType Directory -Force -Path (P "$dir/reports") | Out-Null
if (Test-Rel $rp) {
  Move-Item -LiteralPath (P $rp) -Destination (P $prev) -Force
  Write-Host "previous report kept as $prev"
}
$msg = "Read the file $pkg and implement the task in it. Follow its rules exactly. " +
       "When done: run '.\ai check', write the report to $dir/reports/$TaskId.md, " +
       "then run '.\ai set-status $Feature $TaskId implemented' (or 'blocked' if you had to stop)."
Write-Host "implementer: $($impl.Name) ($($impl.Agent) $($impl.Model))"
$global:LASTEXITCODE = 0

switch ($impl.Agent) {
  'opencode' {
    if (-not (Get-Command opencode -ErrorAction SilentlyContinue)) { Fail 'opencode not found in PATH' }
    if ($impl.Model) { & opencode run --model $impl.Model $msg } else { & opencode run $msg }
  }
  'codex' {
    # [GUESS] Codex CLI non-interactive mode
    if (-not (Get-Command codex -ErrorAction SilentlyContinue)) { Fail 'codex CLI not found in PATH' }
    if ($impl.Model) { & codex exec --full-auto -m $impl.Model $msg } else { & codex exec --full-auto $msg }
  }
  'claude' {
    # [GUESS] Claude Code CLI non-interactive mode
    if (-not (Get-Command claude -ErrorAction SilentlyContinue)) { Fail 'claude CLI not found in PATH' }
    $ca = @('-p', $msg, '--permission-mode', 'acceptEdits', '--allowedTools', 'Bash,Read,Edit,Write,Glob,Grep')
    if ($impl.Model) { $ca += @('--model', $impl.Model) }
    & claude @ca
  }
  'gemini' {
    # [GUESS] Gemini CLI non-interactive mode
    if (-not (Get-Command gemini -ErrorAction SilentlyContinue)) { Fail 'gemini CLI not found in PATH' }
    $ga = @('-p', $msg, '--yolo')
    if ($impl.Model) { $ga += @('-m', $impl.Model) }
    & gemini @ga
  }
  'script' {
    # Your own adapter: a .ps1 that takes -Package -Feature -TaskId -Message and exits nonzero on failure
    if (-not $impl.Script -or -not (Test-Path -LiteralPath $impl.Script)) { Fail "script implementer needs an existing Script path (got '$($impl.Script)')" }
    & $impl.Script -Package $pkg -Feature $Feature -TaskId $TaskId -Message $msg
  }
  # To add another tool: add a case here that runs it non-interactively with $msg, and a profile in .ai/config.ps1.
  'manual' {
    Write-Host "Package ready: $pkg"
    Write-Host 'Paste it into your local model, then run .\ai set-status when done.'
    exit 0
  }
  default { Fail "unknown agent '$($impl.Agent)'" }
}
$agentExit = $LASTEXITCODE
if ($null -eq $agentExit) { $agentExit = 0 }

# Decide the outcome of THIS attempt: the agent must exit 0 and a new report must exist.
$st = Get-Front $t 'status'
$fresh = $false
if (Test-Rel $rp) { $fresh = (Get-Item -LiteralPath (P $rp)).LastWriteTimeUtc -ge $started.AddSeconds(-2) }
if ($agentExit -ne 0) { $result = 1; $why = "implementer exited with code $agentExit" }
elseif (-not $fresh) { $result = 1; $why = "no report was written in this attempt ($rp)" }
elseif ($st -eq 'blocked') { $result = 2; $why = 'implementer stopped and reported blocked' }
else { $result = 0; $why = 'implemented' }
if ($result -eq 0) { Set-TaskStatus $t 'implemented' } else { Set-TaskStatus $t 'blocked' }
# Peak context of this run: only known when the server's high-water mark rose during it
$peak = -1
$peakAfter = Get-ServerPeakTokens $impl.MetricsUrl
if ($peakAfter -gt 0 -and $peakAfter -gt $peakBefore) { $peak = $peakAfter }
Add-Metric @{ event = 'implement'; feature = $Feature; task = $TaskId; attempt = (Get-FrontValue $t 'attempt')
  level = (Get-TaskLevel $t).Name; implementer = $impl.Name; agent = $impl.Agent; model = $impl.Model
  context = [int]$impl.Context; pkg_tokens = $pkgTokens; peak_tokens = $peak; result = $result
  seconds = [int]((Get-Date).ToUniversalTime() - $started).TotalSeconds }
Write-Text $resultFile ([string]$result)
if ($result -eq 0) { Write-Output "${TaskId}: implemented" }
else { [Console]::Error.WriteLine("${TaskId}: blocked - $why") }
exit $result
