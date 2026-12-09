# Usage: .\ai new-task F001 [TASK-007]   (ID auto-increments if omitted)
param([string]$Feature, [string]$TaskId)
. "$PSScriptRoot/_lib.ps1"
if (-not $Feature) { Fail 'usage: .\ai new-task <F001> [TASK-ID]' }
$dir = Get-FeatureDir $Feature
if (-not $TaskId) {
  $nums = Get-ChildItem -Path (P 'work/features') -Recurse -Filter 'TASK-*.md' |
    Where-Object { $_.Directory.Name -eq 'tasks' -and $_.BaseName -match '^TASK-\d+$' } |
    ForEach-Object { [int]($_.BaseName.Substring(5)) }
  $max = 0
  foreach ($n in $nums) { if ($n -gt $max) { $max = $n } }
  $TaskId = 'TASK-{0:D3}' -f ($max + 1)
}
$f = "$dir/tasks/$TaskId.md"
if (Test-Rel $f) { Fail "$f exists" }
Write-Text $f ((Read-Text '.ai/templates/task.md').Replace('TASK-000', $TaskId).Replace('F000', $Feature))
Write-Output $f
exit 0
