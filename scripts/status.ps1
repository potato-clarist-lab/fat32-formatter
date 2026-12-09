# Usage: .\ai status
# Lists every task with its status and latest review verdict.
. "$PSScriptRoot/_lib.ps1"
$fmt = '{0,-22} {1,-10} {2,-18} {3,-8} {4}'
Write-Output ($fmt -f 'FEATURE', 'TASK', 'STATUS', 'REVIEW', 'TITLE')
$tasks = Get-ChildItem -Path (P 'work/features') -Recurse -Filter 'TASK-*.md' -ErrorAction SilentlyContinue |
  Where-Object { $_.Directory.Name -eq 'tasks' } | Sort-Object FullName
foreach ($f in $tasks) {
  $feat = $f.Directory.Parent.Name
  $rel = "work/features/$feat/tasks/$($f.Name)"
  $title = ''
  $m = [regex]::Match((Read-Text $rel), '(?m)^title: *([^\r\n]*)')
  if ($m.Success) { $title = $m.Groups[1].Value }
  $rv = "work/features/$feat/reviews/$($f.Name)"
  $verdict = '-'
  if (Test-Rel $rv) { $verdict = Get-Front $rv 'verdict' }
  Write-Output ($fmt -f $feat, $f.BaseName, (Get-Front $rel 'status'), $verdict, $title)
}
exit 0
