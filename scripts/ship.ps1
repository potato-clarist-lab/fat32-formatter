# Usage: .\ai ship F001 TASK-001 [-NoMerge]
# Commits the task branch, pushes it, opens a PR and (if $AutoMerge) merges it.
# Ships exactly what was reviewed. Refuses unless:
#   - you are on task/<F>-<TASK> (not the base branch, not another task's branch)
#   - the review verdict is ACCEPT and the task status is done
#   - the code is unchanged since `.\ai pack-review` prepared that review (reviewed_tree)
#   - the diff stays inside the task's `## Files` (plus its own feature folder) and touches no
#     `## Forbidden files` or $AlwaysForbidden path
#   - the checks pass
#   - the commit made here (after commit hooks) still matches the review; that exact SHA is pushed
#     and merged with --match-head-commit, so a PR head that moved on cannot merge
param([string]$Feature, [string]$TaskId, [switch]$NoMerge)
. "$PSScriptRoot/_lib.ps1"
if (-not $Feature -or -not $TaskId) { Fail 'usage: .\ai ship <F001> <TASK-ID> [-NoMerge]' }
$dir = Get-FeatureDir $Feature
$t = "$dir/tasks/$TaskId.md"; $rv = "$dir/reviews/$TaskId.md"
if (-not (Test-Rel $t)) { Fail "$t not found" }

# Guards
$base = Get-BaseName
$branch = Get-CurrentBranch
$expected = Get-TaskBranch $Feature $TaskId
if ($branch -ne $expected) { Fail "on '$branch'. $TaskId ships only from '$expected'." }
if (-not (Test-Rel $rv)) { Fail "no review at $rv. Run .\ai pack-review and review the task first." }
$verdict = Get-Front $rv 'verdict'
if ($verdict -ne 'ACCEPT') { Fail "review verdict is '$verdict', not ACCEPT" }
if ((Get-Front $t 'status') -ne 'done') { Fail "task status is '$(Get-Front $t 'status')', not done" }
$reviewed = Get-FrontValue $rv 'reviewed_tree'
if (-not $reviewed -or $reviewed -notmatch '^[0-9a-f]{40,64}$') {
  Fail "review has no reviewed_tree. Run .\ai pack-review $Feature $TaskId and review again."
}
$now = Get-ReviewFingerprint $dir $TaskId
if ($now -ne $reviewed) {
  Fail "code changed after the review (reviewed $($reviewed.Substring(0,7)), now $($now.Substring(0,7))). Run .\ai pack-review $Feature $TaskId and review again."
}
$scope = @(Get-ScopeViolations $dir $t (Get-ChangedFiles (Get-DiffBase).Sha))
if ($scope.Count) {
  foreach ($v in $scope) { [Console]::Error.WriteLine("  $v") }
  Fail "diff goes outside the task's allowed files. Revert those files, or (Planner) add them to the task's Files, then pack-review and review again."
}
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { Fail 'gh CLI not found. Install: winget install --id GitHub.cli ; then: gh auth login' }
Write-Host 'running checks...'
& "$PSScriptRoot/check.ps1"
if ($LASTEXITCODE -ne 0) { Fail 'checks failed; not shipping' }
if ((Get-ReviewFingerprint $dir $TaskId) -ne $reviewed) { Fail 'running the checks changed tracked or new files; not shipping. Ignore build output in .gitignore.' }

# Commit (task files, report and review go in with the code). Commit hooks may change files.
$title = ''
$m = [regex]::Match((Read-Text $t), '(?m)^title: *([^\r\n]*)')
if ($m.Success) { $title = $m.Groups[1].Value.Trim() }
& git add -A
& git diff --cached --quiet
if ($LASTEXITCODE -ne 0) {
  & git commit -q -m "${TaskId}: $title"
  if ($LASTEXITCODE -ne 0) { Fail 'git commit failed' }
}

# Verify the commit that will actually be pushed, after any commit hooks ran: the tree must be clean
# (so the commit is exactly what is on disk) and its content must still match the review,
# ignoring the usual review and status bookkeeping.
$sha = [string](@(Invoke-Git rev-parse HEAD)[0])
$leftover = @(Invoke-Git status --porcelain)
if ($leftover.Count) {
  Fail ("after the commit the working tree is not clean (a commit hook changed files?): " + (($leftover | Select-Object -First 5) -join '; ') +
        ". Not pushed. Inspect commit $($sha.Substring(0,7)); to redo: git reset --soft HEAD~1, then .\ai pack-review $Feature $TaskId and review again.")
}
$committed = Get-ReviewFingerprint $dir $TaskId
if ($committed -ne $reviewed) {
  Fail ("commit $($sha.Substring(0,7)) differs from the reviewed code (a commit hook changed staged files?). Not pushed. " +
        "Undo it with: git reset --soft HEAD~1 ; then .\ai pack-review $Feature $TaskId and review again.")
}
Write-Host "verified commit $sha"

# Push exactly that commit
& git push origin "${sha}:refs/heads/$branch"
if ($LASTEXITCODE -ne 0) { Fail "git push of $($sha.Substring(0,7)) failed (has origin/$branch moved on? Nothing is merged.)" }
& git branch -q --set-upstream-to "origin/$branch" 2>$null

# PR
$bodyFile = P "$OutDir/$Feature-$TaskId-pr.md"
$body = "Feature: $Feature  Task: $TaskId`n`nReview: ACCEPT (``$rv``)`n`nChecks: passed (``.\ai check``)`n`nVerified commit: $sha`n"
Write-Text "$OutDir/$Feature-$TaskId-pr.md" $body
$url = @(& gh pr view $branch --json url --jq .url 2>$null)[0]
if (-not $url) {
  $url = @(& gh pr create --base $base --head $branch --title "${TaskId}: $title" --body-file $bodyFile)[-1]
  if ($LASTEXITCODE -ne 0 -or -not $url) { Fail 'gh pr create failed' }
}
Write-Output "PR: $url"
$lvName = (Get-TaskLevel $t).Name
Add-Metric @{ event = 'review'; feature = $Feature; task = $TaskId; verdict = 'ACCEPT'; issues = (Get-ReviewIssueCount $rv); reviewed_tree = $reviewed; level = $lvName }
Add-Metric @{ event = 'ship'; feature = $Feature; task = $TaskId; level = $lvName; reviewed_tree = $reviewed; pr = $url }

if ($AutoMerge -and -not $NoMerge) {
  # --match-head-commit: GitHub refuses the merge if the PR head is not the commit verified above
  & gh pr merge $branch "--$MergeMethod" --delete-branch --match-head-commit $sha
  if ($LASTEXITCODE -ne 0) { Fail "gh pr merge failed (PR head is not the verified commit $($sha.Substring(0,7))?); PR left open: $url" }
  & git switch $base | Out-Null
  & git pull --ff-only origin $base | Out-Null
  Write-Output "merged $TaskId into $base"
} else {
  Write-Output 'auto-merge off; PR left open for you'
}
exit 0
