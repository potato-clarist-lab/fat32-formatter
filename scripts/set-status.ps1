# Usage: .\ai set-status F001 TASK-001 done
param([string]$Feature, [string]$TaskId, [string]$Status)
. "$PSScriptRoot/_lib.ps1"
$valid = 'todo', 'doing', 'implemented', 'in-review', 'changes-requested', 'blocked', 'done'
if (-not $Feature -or -not $TaskId -or ($valid -notcontains $Status)) {
  Fail ('usage: .\ai set-status <F001> <TASK-ID> <' + ($valid -join '|') + '>')
}
$t = "$(Get-FeatureDir $Feature)/tasks/$TaskId.md"
if (-not (Test-Rel $t)) { Fail "$t not found" }
$prevStatus = Get-Front $t 'status'
Set-TaskStatus $t $Status
# A reviewer finishing a review (in-review -> verdict): log the verdict for `.\ai metrics`
$rv = "$(Get-FeatureDir $Feature)/reviews/$TaskId.md"
if ($prevStatus -eq 'in-review' -and (Test-Rel $rv)) {
  $verdict = Get-Front $rv 'verdict'
  if ($verdict -and $verdict -ne 'PENDING') {
    Add-Metric @{ event = 'review'; feature = $Feature; task = $TaskId; verdict = $verdict; issues = (Get-ReviewIssueCount $rv)
      reviewed_tree = (Get-FrontValue $rv 'reviewed_tree'); level = (Get-TaskLevel $t).Name }
  }
}
Write-Output "$TaskId -> $Status"
exit 0
