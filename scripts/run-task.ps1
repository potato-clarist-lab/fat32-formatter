# Usage: .\ai run-task F001 TASK-001 [-Implementer local] [-Model m] [-Agent a]
# One command for a human-driven task round:
#   switch to the base branch, pull, check depends_on, create task/<F>-<TASK>, implement, pack-review, commit, push.
# Then a reviewer reviews on that branch and, only after ACCEPT, runs `.\ai ship`.
param([string]$Feature, [string]$TaskId, [string]$Implementer, [string]$Model, [string]$Agent)
. "$PSScriptRoot/_lib.ps1"
if (-not $Feature -or -not $TaskId) { Fail 'usage: .\ai run-task <F001> <TASK-ID> [-Implementer name] [-Model m]' }
$dir = Get-FeatureDir $Feature
$t = "$dir/tasks/$TaskId.md"
if (-not (Test-Rel $t)) { Fail "$t not found" }
$null = Get-Implementer $Implementer $Model $Agent   # fail early on a bad profile name

$dirty = @(Invoke-Git status --porcelain)
if ($dirty.Count) { Fail 'working tree has uncommitted changes. Commit or stash them first.' }

$base = Get-BaseName
$branch = "task/$Feature-$TaskId"
$hasOrigin = @(Invoke-Git remote) -contains 'origin'

# 1. Up-to-date base, then the task branch
& git switch $base
if ($LASTEXITCODE -ne 0) { Fail "cannot switch to $base" }
if ($hasOrigin) {
  & git pull --ff-only origin $base
  if ($LASTEXITCODE -ne 0) { Fail "git pull failed on $base" }
} else { Write-Host 'no origin remote: skipping pull' }
# Waits (and changes nothing) while a depends_on task is not merged into the base branch.
# An existing task branch gets the newest base merged in.
Enter-TaskBranch $Feature $TaskId -MergeBase

# 2. Implement (foreground)
$ia = @{ Feature = $Feature; TaskId = $TaskId }
if ($Implementer) { $ia.Implementer = $Implementer }
if ($Model) { $ia.Model = $Model }
if ($Agent) { $ia.Agent = $Agent }
& "$PSScriptRoot/implement.ps1" @ia
$implExit = $LASTEXITCODE
$st = Get-Front $t 'status'
if ($implExit -ne 0 -or $st -ne 'implemented') {
  Fail "implement failed for $TaskId (exit $implExit, status '$st'). Nothing was committed or pushed. See $OutDir and $dir/reports/."
}

# 3. Review package (also runs the checks)
& "$PSScriptRoot/pack-review.ps1" $Feature $TaskId

# 4. Commit and push the task branch
$title = ''
$m = [regex]::Match((Read-Text $t), '(?m)^title: *([^\r\n]*)')
if ($m.Success) { $title = $m.Groups[1].Value.Trim() }
& git add -A
& git diff --cached --quiet
if ($LASTEXITCODE -ne 0) {
  & git commit -q -m "${TaskId}: $title (implemented, awaiting review)"
  if ($LASTEXITCODE -ne 0) { Fail 'git commit failed' }
}
if ($hasOrigin) {
  & git push -u origin $branch
  if ($LASTEXITCODE -ne 0) { Fail 'git push failed' }
}
Write-Output "$TaskId implemented on $branch. Next: review it (/review $Feature $TaskId), then .\ai ship $Feature $TaskId after ACCEPT."
exit 0
