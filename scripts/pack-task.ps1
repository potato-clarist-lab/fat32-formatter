# Usage: .\ai pack-task F001 TASK-001 [-Implementer local] [-Force]
# Builds one prompt file for the local model: rules + role + task (+ review fixes) + current content of the task's files.
# Estimates its size in tokens and refuses (exit 4) when it is over $PackageBudget of the implementer's
# Context: the Planner must split the task. -Force writes it anyway (for a human pasting by hand).
param([string]$Feature, [string]$TaskId, [string]$Implementer, [switch]$Force)
. "$PSScriptRoot/_lib.ps1"
if (-not $Feature -or -not $TaskId) { Fail 'usage: .\ai pack-task <F001> <TASK-ID> [-Implementer name] [-Force]' }
$impl = Get-Implementer $Implementer '' ''
$dir = Get-FeatureDir $Feature
$t = "$dir/tasks/$TaskId.md"
if (-not (Test-Rel $t)) { Fail "$t not found" }

$sb = New-Object System.Text.StringBuilder
function Add-Line([string]$s = '') { [void]$sb.AppendLine($s) }

Add-Line "# Implementation package: $TaskId"; Add-Line
Add-Line '## Repo rules (AGENTS.md)'; Add-Line (Read-Text 'AGENTS.md')
Add-Line '## Your role'; Add-Line (Read-Text '.ai/roles/implementer.md')
Add-Line '## Task'; Add-Line (Read-Text $t)
$rv = "$dir/reviews/$TaskId.md"
if ((Test-Rel $rv) -and ((Get-Front $rv 'verdict') -eq 'CHANGES')) {
  Add-Line '## FIX ROUND: the reviewer asked for these changes (do only these)'; Add-Line (Read-Text $rv)
}
# Previous attempt's report, as context only (implement moves it aside; a new report is required)
$prevReport = ''
foreach ($cand in "$dir/reports/$TaskId.md", "$dir/reports/$TaskId.prev.md") {
  if (-not $prevReport -and (Test-Rel $cand)) { $prevReport = $cand }
}
if ($prevReport) {
  Add-Line '## Previous attempt''s report (context only; you must write a NEW report for this attempt)'
  Add-Line (Read-Text $prevReport)
}
Add-Line "## Report template (write to $dir/reports/$TaskId.md)"; Add-Line (Read-Text '.ai/templates/report.md')
Add-Line '## Current content of allowed files'
foreach ($f in (Get-TaskFiles $t)) {
  Add-Line; Add-Line ('### `' + $f + '`')
  if (Test-Rel $f) { Add-Line $Fence; Add-Line (Read-Text $f); Add-Line $Fence } else { Add-Line '(new file)' }
}

$out = "$OutDir/$Feature-$TaskId-task.md"
$tokens = Measure-Tokens $sb.ToString()
$ctx = [int]$impl.Context
$budget = [int]($ctx * $PackageBudget)
$level = (Get-TaskLevel $t).Name
Write-Text "$OutDir/$Feature-$TaskId-task.tokens" ([string]$tokens)
if ($ctx -gt 0 -and $tokens -gt $budget) {
  $msg = "package for $TaskId is ~$tokens tokens, over the budget of $budget ($(Format-Pct $PackageBudget) of $ctx for '$($impl.Name)')."
  if (-not $Force) {
    Add-Metric @{ event = 'too-big'; feature = $Feature; task = $TaskId; level = $level; implementer = $impl.Name; pkg_tokens = $tokens; budget = $budget }
    $big = @(Get-TaskFiles $t | Where-Object { Test-Rel $_ } | ForEach-Object { [pscustomobject]@{ F = $_; T = (Measure-Tokens (Read-Text $_)) } } | Sort-Object T -Descending | Select-Object -First 3)
    [Console]::Error.WriteLine("too big: $msg")
    foreach ($b in $big) { [Console]::Error.WriteLine("  ~$($b.T) tokens  $($b.F)") }
    [Console]::Error.WriteLine('Planner: split this task (fewer or smaller files in Files, or paste only the needed parts into Context). Nothing was written.')
    exit 4
  }
  Write-Host "WARNING (-Force): $msg"
}
Write-Text $out $sb.ToString()
Set-TaskStatus $t 'doing'
Write-Host "package: $out ($($sb.Length) chars, ~$tokens tokens, budget $budget)"
Write-Output $out
exit 0
