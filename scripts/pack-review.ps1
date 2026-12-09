# Usage: .\ai pack-review F001 TASK-001
# Runs the checks, then builds one file for the cloud reviewer: task, spec, report, real check output, diff, warnings.
param([string]$Feature, [string]$TaskId)
. "$PSScriptRoot/_lib.ps1"
if (-not $Feature -or -not $TaskId) { Fail 'usage: .\ai pack-review <F001> <TASK-ID>' }
$dir = Get-FeatureDir $Feature
$t = "$dir/tasks/$TaskId.md"; $r = "$dir/reports/$TaskId.md"
if (-not (Test-Rel $t)) { Fail "$t not found" }

& "$PSScriptRoot/check.ps1" *> $null

$db = Get-DiffBase
$base = $db.Sha; $baseLabel = $db.Label
$exclude = ':(exclude)work/features'
$untracked = @(Get-UntrackedFiles | Where-Object { -not $_.StartsWith('work/features/') })
$changed = @(Get-ChangedFiles $base | Where-Object { -not $_.StartsWith('work/features/') })
$level = Get-TaskLevel $t

$lines = 0
foreach ($row in @(Invoke-Git diff --numstat --no-renames $base -- . $exclude)) {
  $p = $row -split "`t"
  if ($p.Count -ge 2 -and $p[0] -match '^\d+$') { $lines += [int]$p[0] + [int]$p[1] }
}
foreach ($f in $untracked) { if (Test-Rel $f) { $lines += @(Get-Content -LiteralPath (P $f)).Count } }

$scope = @(Get-ScopeViolations $dir $t $changed)
$warn = @($scope)
if (@($changed).Count -gt $level.MaxFiles) { $warn += "$(@($changed).Count) files changed (limit $($level.MaxFiles), level $($level.Name))" }
if ($lines -gt $level.MaxLines) { $warn += "$lines lines changed (limit $($level.MaxLines), level $($level.Name))" }
$testDiff = @(Invoke-Git diff $base -- 'tests' '*test*')
if ($testDiff | Where-Object { $_ -match '^-[^-].*(assert|expect)' }) { $warn += 'diff removes assertions in tests' }

$sb = New-Object System.Text.StringBuilder
function Add-Line([string]$s = '') { [void]$sb.AppendLine($s) }
Add-Line "# Review package: $TaskId"; Add-Line
Add-Line '## Your role'; Add-Line (Read-Text '.ai/roles/reviewer.md')
Add-Line '## Automatic warnings'
if ($warn.Count) { foreach ($w in $warn) { Add-Line "- $w" } } else { Add-Line '- none' }
Add-Line; Add-Line '## Check output (real, from .\ai check)'; Add-Line $Fence
if (Test-Rel "$OutDir/check.log") { Add-Line (Read-Text "$OutDir/check.log") }
Add-Line $Fence; Add-Line
Add-Line '## Task'; Add-Line (Read-Text $t)
Add-Line '## Spec'; Add-Line (Read-Text "$dir/spec.md")
Add-Line '## Implementer report'
if (Test-Rel $r) { Add-Line (Read-Text $r) } else { Add-Line '(missing)' }
Add-Line "## Diff vs $baseLabel"; Add-Line ($Fence + 'diff')
foreach ($l in @(Invoke-Git diff $base -- . $exclude)) { Add-Line $l }
foreach ($f in $untracked) {
  $nd = @(Invoke-Git diff --no-index -- /dev/null $f)
  if ($nd.Count -eq 0) { Add-Line "(new file ${f}: could not show its diff)" }
  foreach ($l in $nd) { Add-Line $l }
}
Add-Line $Fence; Add-Line
# Review file: archive the previous verdict, then prepare a fresh stub bound to what is being reviewed.
$rv = "$dir/reviews/$TaskId.md"
if (Test-Rel $rv) {
  if ((Get-Front $rv 'verdict') -ne 'PENDING') {
    $k = 1
    while (Test-Rel "$dir/reviews/$TaskId.r$k.md") { $k++ }
    Move-Item -LiteralPath (P $rv) -Destination (P "$dir/reviews/$TaskId.r$k.md")
  }
}
New-Item -ItemType Directory -Force -Path (P "$dir/reviews") | Out-Null
$fingerprint = Get-ReviewFingerprint $dir $TaskId
$stub = (Read-Text '.ai/templates/review.md').Replace('TASK-000', $TaskId)
$stub = [regex]::Replace($stub, '(?m)^reviewed_tree:[^\r\n]*', "reviewed_tree: $fingerprint   # set by pack-review; do not edit")
Write-Text $rv $stub
Add-Line "## Review file (prepared at $rv)"
Add-Line 'Fill in that file. Set `verdict:` to ACCEPT, CHANGES or REPLAN. Do not edit `reviewed_tree:`; it binds your verdict to exactly this code, and `.\ai ship` refuses if the code changes afterwards.'
Add-Line; Add-Line $Fence; Add-Line $stub; Add-Line $Fence

$out = "$OutDir/$Feature-$TaskId-review.md"
Write-Text $out $sb.ToString()
Set-TaskStatus $t 'in-review'
$checkOk = (Test-Rel "$OutDir/check.log") -and ((Read-Text "$OutDir/check.log") -match 'ALL CHECKS PASSED')
Add-Metric @{ event = 'pack-review'; feature = $Feature; task = $TaskId; level = $level.Name; reviewed_tree = $fingerprint
  lines = $lines; files = @($changed).Count; scope_violations = $scope.Count; checks_passed = [bool]$checkOk }
Write-Output "package: $out ($($sb.Length) chars)"
Write-Output "diff base: $baseLabel"
foreach ($w in $warn) { Write-Output "WARN: $w" }
exit 0
