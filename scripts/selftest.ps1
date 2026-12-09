# Usage: .\ai selftest
# Runs the scripts in throwaway Git repos under the temp folder. Touches nothing in this repo.
# Uses a fake implementer (script agent) and a mock `gh`, so it needs no model, network or GitHub login.
# Works on Windows PowerShell 5.1 and PowerShell 7.
$ErrorActionPreference = 'Continue'
$src = Split-Path -Parent $PSScriptRoot
$isWin = ($env:OS -eq 'Windows_NT')
$root = Join-Path ([IO.Path]::GetTempPath()) ('ai-selftest-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $root | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding $false
$origPath = $env:PATH

$results = @()
$lastOut = ''   # output of the last Step/Refuse, for checks on error messages
function Record([string]$name, [bool]$ok, [string]$out) {
  $script:results += [pscustomobject]@{ Step = $name; Result = $(if ($ok) { 'PASS' } else { 'FAIL' }) }
  if (-not $ok) { Write-Host "--- $name output ---"; Write-Host $out }
  $global:LASTEXITCODE = 0
}
function Skip-Step([string]$name, [string]$why) {
  $script:results += [pscustomobject]@{ Step = "$name ($why)"; Result = 'SKIP' }
}
# Step: passes when the block ends with exit code 0
function Step([string]$name, [scriptblock]$block) {
  $global:LASTEXITCODE = 0
  $out = & $block 2>&1 | Out-String
  $script:lastOut = $out
  Record $name ($LASTEXITCODE -eq 0 -or $null -eq $LASTEXITCODE) $out
}
# Refuse: passes when the block ends with a nonzero exit code
function Refuse([string]$name, [scriptblock]$block) {
  $global:LASTEXITCODE = 0
  $global:AiLastError = ''
  $out = & $block 2>&1 | Out-String
  $out += [string]$global:AiLastError   # Fail() writes to the console's stderr, outside PowerShell's streams
  $script:lastOut = $out
  Record $name ($LASTEXITCODE -ne 0) $out
}
# Check: passes when the condition is true
function Check([string]$name, [scriptblock]$cond) {
  $ok = $false; $out = ''
  try { $ok = [bool](& $cond) } catch { $out = $_.ToString() }
  Record $name $ok $out
}
# Verb-Noun names on purpose: short names like `r` are built-in aliases (r = Invoke-History) and win over functions.
function Write-TestFile([string]$path, [string]$text) { [IO.File]::WriteAllText($path, $text, $utf8) }
function Read-TestFile([string]$path) { return [IO.File]::ReadAllText($path, $utf8) }
function Invoke-Shell([string]$c) { if ($isWin) { & cmd.exe /d /c "$c 2>&1" } else { & sh -c "$c 2>&1" } }
function Get-TestBranch { return [string](@(& git rev-parse --abbrev-ref HEAD)[0]) }

# --- shared fixtures: fake implementer and mock gh --------------------------------------------
$fake = Join-Path $root 'fake-impl.ps1'
Write-TestFile $fake @'
param([string]$Package, [string]$Feature, [string]$TaskId, [string]$Message)
# FAKE_IMPL_MODE: ok | fail (exit 3, no report) | fail-claims-done (sets implemented, then exit 1)
$mode = $env:FAKE_IMPL_MODE
$scripts = Join-Path (Get-Location) 'scripts'
if ($mode -eq 'fail') { Write-Host 'fake implementer: simulated crash'; exit 3 }
if ($mode -eq 'fail-claims-done') { & (Join-Path $scripts 'set-status.ps1') $Feature $TaskId implemented; exit 1 }
$dir = (Get-ChildItem -Directory -Path 'work/features' -Filter "$Feature-*" | Select-Object -First 1).FullName
New-Item -ItemType Directory -Force -Path (Join-Path $dir 'reports') | Out-Null
Add-Content -LiteralPath $env:FAKE_IMPL_FILE -Value "change by $TaskId"
if ($env:FAKE_IMPL_EXTRA) { Add-Content -LiteralPath $env:FAKE_IMPL_EXTRA -Value "out-of-scope change by $TaskId" }
Set-Content -LiteralPath (Join-Path $dir "reports/$TaskId.md") -Value "---`ntask: $TaskId`nresult: implemented`n---`nfake report $(Get-Date -Format o)"
& (Join-Path $scripts 'set-status.ps1') $Feature $TaskId implemented
exit 0
'@
$bin = Join-Path $root 'bin'
New-Item -ItemType Directory -Path $bin | Out-Null
$ghLog = Join-Path $bin 'gh.log'
# Mock gh: a gh.ps1 on PATH. PowerShell runs it in-process for `& gh ...` on every platform, with the
# arguments as given (no cmd.exe or sh quoting in between). `pr merge` behaves like GitHub with
# --match-head-commit: it refuses unless the PR head (the pushed branch, or MOCK_GH_PR_HEAD) is that commit.
Write-TestFile (Join-Path $bin 'gh.ps1') @'
$a = @($args | ForEach-Object { [string]$_ })
Add-Content -LiteralPath (Join-Path $PSScriptRoot 'gh.log') -Value ($a -join ' ')
if ($a[0] -eq 'pr' -and $a[1] -eq 'view') { exit 1 }
if ($a[0] -eq 'pr' -and $a[1] -eq 'create') { Write-Output 'https://example.invalid/pr/1'; exit 0 }
if ($a[0] -eq 'pr' -and $a[1] -eq 'merge') {
  $i = -1
  for ($k = 0; $k -lt $a.Count; $k++) { if ($a[$k] -match '^-+match-head-commit$') { $i = $k } }
  if ($i -lt 0 -or $i + 1 -ge $a.Count) { Write-Output 'mock gh: merge without --match-head-commit'; exit 1 }
  $want = $a[$i + 1]
  $head = $env:MOCK_GH_PR_HEAD
  if (-not $head) { $head = ([string](@(& git ls-remote origin "refs/heads/$($a[2])")[0]) -split '\s+')[0] }
  if ($head -ne $want) { Write-Output "mock gh: PR head is $head, not $want; not merging"; exit 1 }
  exit 0
}
exit 0
'@
$env:PATH = $bin + [IO.Path]::PathSeparator + $origPath

# New throwaway repo with the template, a local bare "origin", git identity and the fake implementer
function New-Repo([string]$name, [string]$extraConfig) {
  $dir = Join-Path $root $name
  New-Item -ItemType Directory -Path $dir | Out-Null
  Get-ChildItem -Force -Path $src | Where-Object { $_.Name -notin '.git', 'node_modules', 'work', '.venv' } |
    ForEach-Object { Copy-Item -Recurse -Force -Path $_.FullName -Destination $dir }
  Remove-Item -Recurse -Force -Path (Join-Path $dir '.ai/out') -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force -Path (Join-Path $dir '.ai/metrics') -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force -Path (Join-Path $dir 'work/features') | Out-Null
  New-Item -ItemType Directory -Force -Path (Join-Path $dir 'src') | Out-Null
  $cfg = Join-Path $dir '.ai/config.ps1'
  $add = "`n`$Implementers['fake'] = @{ Agent = 'script'; Script = '$fake'; Model = ''; Context = 86016 }`n" +
         "`$DefaultImplementer = 'fake'`n`$CheckCmds = @('git --version')`n`$AutoMerge = `$true`n" + $extraConfig + "`n"
  Write-TestFile $cfg ((Read-TestFile $cfg) + $add)
  if ((Read-TestFile $cfg) -notmatch "Implementers\['fake'\]") { throw "selftest setup failed: fake implementer not configured in $cfg" }
  Set-Location $dir
  & git init -q | Out-Null
  & git symbolic-ref HEAD refs/heads/main | Out-Null
  & git config user.email selftest@example.invalid | Out-Null
  & git config user.name selftest | Out-Null
  & git config core.autocrlf false | Out-Null
  $origin = Join-Path $root "$name-origin.git"
  & git init -q --bare $origin | Out-Null
  & git remote add origin $origin | Out-Null
  return $dir
}
function Add-Task([string]$dir, [string]$feature, [string]$task, [string]$file) {
  & (Join-Path $dir 'scripts/new-task.ps1') $feature $task | Out-Null
  $tf = Get-ChildItem -Path (Join-Path $dir 'work/features') -Recurse -Filter "$task.md" | Where-Object { $_.Directory.Name -eq 'tasks' } | Select-Object -First 1
  Write-TestFile $tf.FullName ((Read-TestFile $tf.FullName).Replace('path/to/file.ext', $file))
  Write-TestFile (Join-Path $dir $file) "content of $file`n"
}
function Commit-All([string]$msg) { & git add -A; & git commit -q -m $msg }
# What a reviewer does after reading the bundle: fill the prepared review file and set the status
function Set-Review([string]$dir, [string]$feature, [string]$task, [string]$verdict, [string]$status) {
  $rf = Get-ChildItem -Path (Join-Path $dir 'work/features') -Recurse -Filter "$task.md" | Where-Object { $_.Directory.Name -eq 'reviews' } | Select-Object -First 1
  if (-not $rf) { Write-Host "(no review file for $task; previous step must have failed)"; return }
  Write-TestFile $rf.FullName ([regex]::Replace((Read-TestFile $rf.FullName), '(?m)^verdict: *PENDING', "verdict: $verdict") + "`nReviewed by selftest.`n")
  & (Join-Path $dir 'scripts/set-status.ps1') $feature $task $status | Out-Null
}
function Get-TestStatus([string]$dir, [string]$task) {
  $tf = Get-ChildItem -Path (Join-Path $dir 'work/features') -Recurse -Filter "$task.md" | Where-Object { $_.Directory.Name -eq 'tasks' } | Select-Object -First 1
  if (-not $tf) { return '' }
  $m = [regex]::Match((Read-TestFile $tf.FullName), '(?m)^status: *([a-z-]+)')
  return $m.Groups[1].Value
}

trap { Write-Host "SELFTEST ABORTED: $_"; $env:PATH = $origPath; Set-Location $src; exit 1 }
Step 'git available' { git --version }

# === 1. Basic flow ===============================================================================
$d = New-Repo 'basic' ''
$s = Join-Path $d 'scripts'
Step 'new-feature'   { & "$s/new-feature.ps1" F001 demo }
Add-Task $d F001 TASK-001 'src/calc.txt'
Commit-All 'base'
Step 'pack-task'     { & "$s/pack-task.ps1" F001 TASK-001 }
Check 'package has file content' { (Read-TestFile "$d/.ai/out/F001-TASK-001-task.md") -match 'content of src/calc.txt' }
& git checkout -q -- .
Refuse 'unknown implementer is refused' { & "$s/implement.ps1" F001 TASK-001 -Implementer nope }
Step 'implement (manual profile)' { & "$s/implement.ps1" F001 TASK-001 -Implementer manual }
Write-TestFile "$d/src/extra.txt" "x`n"
Step 'check passes with a real command' { & "$s/check.ps1" }
Step 'pack-review'   { & "$s/pack-review.ps1" F001 TASK-001 }
Check 'review warns about extra file' { (Read-TestFile "$d/.ai/out/F001-TASK-001-review.md") -match 'not in task Files: src/extra.txt' }
Check 'review stub has reviewed_tree and PENDING' { $t = Read-TestFile "$d/work/features/F001-demo/reviews/TASK-001.md"; ($t -match '(?m)^reviewed_tree: [0-9a-f]{40}') -and ($t -match '(?m)^verdict: PENDING') }
Refuse 'ship refuses without ACCEPT review' { & "$s/ship.ps1" F001 TASK-001 }
Step 'status'        { & "$s/status.ps1" }

# === 2. Ship binds to the reviewed code and the exact task branch ================================
$d = New-Repo 'ship' ''
$s = Join-Path $d 'scripts'
& "$s/new-feature.ps1" F001 demo | Out-Null
Add-Task $d F001 TASK-001 'src/a.txt'
Add-Task $d F001 TASK-002 'src/b.txt'
Add-Task $d F001 TASK-003 'src/c.txt'
Add-Task $d F001 TASK-004 'src/d.txt'
Add-Task $d F001 TASK-005 'src/e.txt'
Commit-All 'base'
& git push -q origin main 2>$null
$env:FAKE_IMPL_MODE = 'ok'

# 2a. orchestrator style: review uncommitted work, then ship
$env:FAKE_IMPL_FILE = 'src/a.txt'
Step 'implement TASK-001' { & "$s/implement.ps1" F001 TASK-001 -Implementer fake }
Check 'TASK-001 runs on task/F001-TASK-001' { (Get-TestBranch) -eq 'task/F001-TASK-001' }
Step 'pack-review TASK-001' { & "$s/pack-review.ps1" F001 TASK-001 }
Set-Review $d F001 TASK-001 ACCEPT done
& git switch -q -c not-the-task-branch
Refuse 'ship refuses on the wrong branch' { & "$s/ship.ps1" F001 TASK-001 }
& git switch -q task/F001-TASK-001
$aOrig = Read-TestFile "$d/src/a.txt"
Write-TestFile "$d/src/a.txt" ($aOrig + "edited after review`n")
Refuse 'ship refuses after a post-review edit' { & "$s/ship.ps1" F001 TASK-001 }
& git add src/a.txt
Refuse 'ship refuses after a post-review staged edit' { & "$s/ship.ps1" F001 TASK-001 }
& git reset -q
Write-TestFile "$d/src/a.txt" $aOrig
Write-TestFile "$d/src/late.txt" "new file`n"
Refuse 'ship refuses after a post-review new file' { & "$s/ship.ps1" F001 TASK-001 }
Remove-Item "$d/src/late.txt"
if (Test-Path $ghLog) { Remove-Item $ghLog }
Step 'ship succeeds after review bookkeeping' { & "$s/ship.ps1" F001 TASK-001 }
Check 'ship created and merged a PR (mock gh)' { $g = Read-TestFile $ghLog; ($g -match 'pr create') -and ($g -match 'pr merge') }
Check 'merge was bound to the pushed commit' { $sha = [string](@(& git rev-parse task/F001-TASK-001)[0]); (Read-TestFile $ghLog) -match ('-match-head-commit ' + $sha) }
Check 'ship returned to main' { (Get-TestBranch) -eq 'main' }

# 2b. run-task style: implementation committed and pushed before review
$env:FAKE_IMPL_FILE = 'src/b.txt'
Step 'run-task TASK-002 commits and pushes' { & "$s/run-task.ps1" F001 TASK-002 -Implementer fake }
Check 'run-task pushed task/F001-TASK-002' { @(& git ls-remote origin refs/heads/task/F001-TASK-002).Count -eq 1 }
Set-Review $d F001 TASK-002 ACCEPT done
Step 'ship succeeds after run-task + review bookkeeping' { & "$s/ship.ps1" F001 TASK-002 }

# 2c. -NoMerge leaves task A open; task B must get its own branch
& git switch -q main
$env:FAKE_IMPL_FILE = 'src/c.txt'
& "$s/implement.ps1" F001 TASK-003 -Implementer fake | Out-Null
& "$s/pack-review.ps1" F001 TASK-003 | Out-Null
Set-Review $d F001 TASK-003 ACCEPT done
Step 'ship -NoMerge TASK-003' { & "$s/ship.ps1" F001 TASK-003 -NoMerge }
Check 'still on task/F001-TASK-003 with a clean tree' { ((Get-TestBranch) -eq 'task/F001-TASK-003') -and (@(& git status --porcelain).Count -eq 0) }
$env:FAKE_IMPL_FILE = 'src/d.txt'
Step 'implement TASK-004 after an open TASK-003 PR' { & "$s/implement.ps1" F001 TASK-004 -Implementer fake }
Check 'TASK-004 is on its own branch' { (Get-TestBranch) -eq 'task/F001-TASK-004' }
Check 'TASK-004 branch does not contain TASK-003' { & git merge-base --is-ancestor task/F001-TASK-003 HEAD; $LASTEXITCODE -ne 0 }
$headBefore = [string](@(& git rev-parse HEAD)[0])
Refuse 'TASK-005 on a dirty TASK-004 branch stops' { & "$s/implement.ps1" F001 TASK-005 -Implementer fake }
Check 'nothing changed for TASK-005' { ((Get-TestBranch) -eq 'task/F001-TASK-004') -and ((Get-TestStatus $d 'TASK-005') -eq 'todo') -and (@(& git branch --list 'task/F001-TASK-005').Count -eq 0) -and ([string](@(& git rev-parse HEAD)[0]) -eq $headBefore) }

# === 3. check fails when no meaningful check ran =================================================
$d = New-Repo 'check' ''
$s = Join-Path $d 'scripts'
$cfg = Join-Path $d '.ai/config.ps1'
$cfgBase = Read-TestFile $cfg
Write-TestFile "$d/package.json" '{ "name": "demo", "version": "1.0.0" }'
Write-TestFile $cfg ($cfgBase + "`n`$CheckCmds = @('npm run lint --if-present', 'npm run typecheck --if-present', 'npm test --if-present')`n")
Refuse 'package with no npm scripts fails (all --if-present)' { & "$s/check.ps1" }
Check 'message says no real check ran' { (Read-TestFile "$d/.ai/out/check.log") -match 'NO REAL CHECK RAN' }
Write-TestFile $cfg ($cfgBase + "`n`$CheckCmds = @('npm run lint --if-present', 'npm run typecheck --if-present', 'npm test')`n")
Refuse 'missing required npm script fails (template default)' { & "$s/check.ps1" }
Check 'message names the missing script' { (Read-TestFile "$d/.ai/out/check.log") -match "required script 'test' is missing" }
Write-TestFile $cfg ($cfgBase + "`n`$CheckCmds = @()`n")
Refuse 'empty check configuration fails' { & "$s/check.ps1" }
Check 'message says no checks configured' { (Read-TestFile "$d/.ai/out/check.log") -match 'NO CHECKS CONFIGURED' }
Write-TestFile $cfg ($cfgBase + "`n`$CheckCmds = @('git --version', 'git --no-such-option')`n")
Refuse 'failing project command fails' { & "$s/check.ps1" }
Write-TestFile $cfg ($cfgBase + "`n`$CheckCmds = @('git --version')`n")
Step 'project-specific command (pytest-style) passes' { & "$s/check.ps1" }

# === 4. A failed retry reports the current attempt ===============================================
$d = New-Repo 'retry' ''
$s = Join-Path $d 'scripts'
& "$s/new-feature.ps1" F001 demo | Out-Null
Add-Task $d F001 TASK-001 'src/a.txt'
Commit-All 'base'
& git push -q origin main 2>$null
$rep = "$d/work/features/F001-demo/reports"
$env:FAKE_IMPL_FILE = 'src/a.txt'
$env:FAKE_IMPL_MODE = 'ok'
Step 'attempt 1 succeeds' { & "$s/implement.ps1" F001 TASK-001 -Implementer fake }
& "$s/pack-review.ps1" F001 TASK-001 | Out-Null
Set-Review $d F001 TASK-001 CHANGES changes-requested
Commit-All 'attempt 1 + review'
$env:FAKE_IMPL_MODE = 'fail'
Refuse 'failed retry with an old report exits nonzero' { & "$s/implement.ps1" F001 TASK-001 -Implementer fake }
Check 'failed retry is blocked, not implemented' { (Get-TestStatus $d 'TASK-001') -eq 'blocked' }
Check 'old report kept as context, not as evidence' { (-not (Test-Path "$rep/TASK-001.md")) -and (Test-Path "$rep/TASK-001.prev.md") }
Check 'retry package includes the previous report' { (Read-TestFile "$d/.ai/out/F001-TASK-001-task.md") -match "Previous attempt's report" }
$env:FAKE_IMPL_MODE = 'fail-claims-done'
Refuse 'agent that sets implemented but exits nonzero fails' { & "$s/implement.ps1" F001 TASK-001 -Implementer fake }
Check 'status corrected to blocked' { (Get-TestStatus $d 'TASK-001') -eq 'blocked' }
$env:FAKE_IMPL_MODE = 'fail'
Refuse 'wait reports a failed background retry' { & "$s/implement.ps1" F001 TASK-001 -Implementer fake -Background | Out-Null; & "$s/wait.ps1" F001 TASK-001 -Minutes 2 }
& git checkout -q -- . ; & git clean -q -fd -- work src
Refuse 'run-task stops on a failed retry' { & "$s/run-task.ps1" F001 TASK-001 -Implementer fake }
Check 'nothing pushed after the failed retry' { @(& git ls-remote origin refs/heads/task/F001-TASK-001).Count -eq 0 }
$env:FAKE_IMPL_MODE = 'ok'
Step 'next successful attempt is implemented' { & "$s/implement.ps1" F001 TASK-001 -Implementer fake }
$env:FAKE_IMPL_MODE = 'ok'
Step 'wait reports a successful background attempt' { & "$s/implement.ps1" F001 TASK-001 -Implementer fake -Background | Out-Null; & "$s/wait.ps1" F001 TASK-001 -Minutes 2 }

# === 5. Unicode Git paths (default core.quotepath) ===============================================
# Non-ASCII names are built from char codes: this file stays ASCII for Windows PowerShell 5.1.
$d = New-Repo 'unicode' ''
$s = Join-Path $d 'scripts'
& git config core.quotepath true
$slug = [string][char]0x641C + [char]0x5C0B                  # feature folder F001-<search>
$uFile = 'src/' + [char]0x8A08 + [char]0x7B97 + '.txt'      # new file src/<calc>.txt
& "$s/new-feature.ps1" F001 $slug | Out-Null
Add-Task $d F001 TASK-001 $uFile
Remove-Item -LiteralPath (Join-Path $d $uFile)                # the implementer creates it
Commit-All 'base'
& git push -q origin main 2>$null
$env:FAKE_IMPL_MODE = 'ok'
$env:FAKE_IMPL_FILE = $uFile
Step 'implement creates a non-ASCII file' { & "$s/implement.ps1" F001 TASK-001 -Implementer fake }
Step 'pack-review with non-ASCII feature folder and file' { & "$s/pack-review.ps1" F001 TASK-001 }
$bundle = Read-TestFile "$d/.ai/out/F001-TASK-001-review.md"
Check 'review diff shows the new file and its content' { ($bundle -match [regex]::Escape("+++ b/$uFile")) -and ($bundle -match '(?m)^\+change by TASK-001') }
Check 'review lists no quoted path and no false scope warning' { ($bundle -notmatch '\\[0-7]{3}') -and ($bundle -notmatch 'not in task Files') }
Set-Review $d F001 TASK-001 ACCEPT done
$uOrig = Read-TestFile (Join-Path $d $uFile)
Write-TestFile (Join-Path $d $uFile) ($uOrig + "edited after review`n")
Refuse 'non-ASCII: ship refuses after a post-review edit' { & "$s/ship.ps1" F001 TASK-001 }
Check 'non-ASCII: refusal says the code changed' { $lastOut -match 'code changed after the review' }
Write-TestFile (Join-Path $d $uFile) $uOrig
Step 'non-ASCII: ship succeeds after review bookkeeping' { & "$s/ship.ps1" F001 TASK-001 }

# === 6. Dependencies must be merged into the base branch first ====================================
$d = New-Repo 'deps' ''
$s = Join-Path $d 'scripts'
& "$s/new-feature.ps1" F001 demo | Out-Null
Add-Task $d F001 TASK-001 'src/a.txt'
Add-Task $d F001 TASK-002 'src/b.txt'
Add-Task $d F001 TASK-003 'src/c.txt'
$tB = "$d/work/features/F001-demo/tasks/TASK-002.md"
Write-TestFile $tB ((Read-TestFile $tB) -replace '(?m)^depends_on: \[\]', 'depends_on: [TASK-001]')
Commit-All 'base'
& git push -q origin main 2>$null
$env:FAKE_IMPL_MODE = 'ok'
$env:FAKE_IMPL_FILE = 'src/a.txt'
& "$s/implement.ps1" F001 TASK-001 -Implementer fake | Out-Null
& "$s/pack-review.ps1" F001 TASK-001 | Out-Null
Set-Review $d F001 TASK-001 ACCEPT done
Step 'TASK-001 shipped with -NoMerge (PR left open)' { & "$s/ship.ps1" F001 TASK-001 -NoMerge }
$env:FAKE_IMPL_FILE = 'src/b.txt'
Refuse 'dependent TASK-002 waits (implement)' { & "$s/implement.ps1" F001 TASK-002 -Implementer fake }
Check 'message names the unmerged dependency' { $lastOut -match 'waits for TASK-001' }
Check 'nothing changed for TASK-002' { ((Get-TestBranch) -eq 'task/F001-TASK-001') -and ((Get-TestStatus $d 'TASK-002') -eq 'todo') -and (@(& git branch --list 'task/F001-TASK-002').Count -eq 0) -and (@(& git status --porcelain).Count -eq 0) }
Refuse 'dependent TASK-002 waits (run-task)' { & "$s/run-task.ps1" F001 TASK-002 -Implementer fake }
Check 'run-task created and pushed nothing for TASK-002' { (@(& git branch --list 'task/F001-TASK-002').Count -eq 0) -and (@(& git ls-remote origin refs/heads/task/F001-TASK-002).Count -eq 0) -and ((Get-TestStatus $d 'TASK-002') -eq 'todo') }
$env:FAKE_IMPL_FILE = 'src/c.txt'
Step 'independent TASK-003 proceeds' { & "$s/implement.ps1" F001 TASK-003 -Implementer fake }
Check 'TASK-003 on its own branch' { (Get-TestBranch) -eq 'task/F001-TASK-003' }
Commit-All 'TASK-003 wip'
# GitHub squash-merges TASK-001's PR; this repo's local main stays stale
$other = Join-Path $root 'deps-other'
& git clone -q -b main (Join-Path $root 'deps-origin.git') $other 2>$null
Push-Location $other
& git config user.email selftest@example.invalid; & git config user.name selftest
& git merge -q --squash origin/task/F001-TASK-001 | Out-Null
& git commit -q -m 'TASK-001 (#1)'
& git push -q origin main 2>$null
Pop-Location
Check 'local main is stale (no TASK-001 code)' { (@(& git show main:src/a.txt) -join "`n") -notmatch 'change by TASK-001' }
$env:FAKE_IMPL_FILE = 'src/b.txt'
Step 'TASK-002 starts once TASK-001 is squash-merged' { & "$s/implement.ps1" F001 TASK-002 -Implementer fake }
Check 'TASK-002 branch starts from the merged code' { ((Get-TestBranch) -eq 'task/F001-TASK-002') -and ((@(& git show HEAD:src/a.txt) -join "`n") -match 'change by TASK-001') -and ((Get-TestStatus $d 'TASK-002') -eq 'implemented') }

# === 7. npm workspaces: scripts are looked up in the selected package ============================
if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
  Skip-Step 'npm workspace checks' 'npm not installed'
} else {
  $d = New-Repo 'workspace' ''
  $s = Join-Path $d 'scripts'
  $cfg = Join-Path $d '.ai/config.ps1'
  $cfgBase = Read-TestFile $cfg
  $wsDir = Join-Path $d 'packages/fixture-web'
  New-Item -ItemType Directory -Force -Path $wsDir | Out-Null
  Write-TestFile "$d/package.json" '{ "name": "ws-root", "private": true, "workspaces": ["packages/*"] }'
  Write-TestFile "$wsDir/pass.js" "process.exit(0)`n"
  Write-TestFile "$wsDir/fail.js" "process.exit(1)`n"
  function Set-WsTest([string]$js) { Write-TestFile "$wsDir/package.json" ('{ "name": "fixture-web", "version": "1.0.0", "scripts": { "test": "node ' + $js + '" } }') }
  function Set-Checks([string]$list) { Write-TestFile $cfg ($cfgBase + "`n`$CheckCmds = @($list)`n") }
  Set-WsTest 'pass.js'
  Step 'npm workspace test runs directly' { Invoke-Shell 'npm run test --workspace fixture-web' }
  Set-Checks "'npm run test --workspace fixture-web'"
  Step 'check: test script only in the workspace passes' { & "$s/check.ps1" }
  Check 'check really ran it' { (Read-TestFile "$d/.ai/out/check.log") -match 'ALL CHECKS PASSED \(1 ran\)' }
  Set-WsTest 'fail.js'
  Refuse 'check: failing workspace test fails' { & "$s/check.ps1" }
  Check 'failure comes from running the test' { (Read-TestFile "$d/.ai/out/check.log") -match 'FAIL \(exit' }
  Set-WsTest 'pass.js'
  Set-Checks "'npm run lint --workspace fixture-web'"
  Refuse 'check: missing required workspace script fails' { & "$s/check.ps1" }
  Check 'message names the workspace package.json' { (Read-TestFile "$d/.ai/out/check.log") -match "required script 'lint' is missing from packages/fixture-web/package.json" }
  Set-Checks "'npm run lint --workspace fixture-web --if-present', 'npm test -w fixture-web'"
  Step 'check: missing optional workspace script is skipped' { & "$s/check.ps1" }
  Check 'optional script reported as SKIP' { (Read-TestFile "$d/.ai/out/check.log") -match 'SKIP \(optional' }
  Set-Checks "'npm run lint --workspace fixture-web --if-present', 'npm run typecheck -w=fixture-web --if-present'"
  Refuse 'check: every workspace check skipped fails' { & "$s/check.ps1" }
  Check 'message says no real check ran' { (Read-TestFile "$d/.ai/out/check.log") -match 'NO REAL CHECK RAN' }
  Set-Checks "'npm run test --workspace no-such-pkg'"
  Refuse 'check: unknown workspace fails' { & "$s/check.ps1" }
}

# === 8. Ship merges exactly the verified commit ==================================================
$d = New-Repo 'commit' ''
$s = Join-Path $d 'scripts'
& "$s/new-feature.ps1" F001 demo | Out-Null
Add-Task $d F001 TASK-001 'src/a.txt'
Add-Task $d F001 TASK-002 'src/b.txt'
Add-Task $d F001 TASK-003 'src/c.txt'
Commit-All 'base'
& git push -q origin main 2>$null
$env:FAKE_IMPL_MODE = 'ok'
# 8a. the PR head advances after an approved ship -NoMerge: the old approval cannot merge it
$env:FAKE_IMPL_FILE = 'src/a.txt'
& "$s/implement.ps1" F001 TASK-001 -Implementer fake | Out-Null
& "$s/pack-review.ps1" F001 TASK-001 | Out-Null
Set-Review $d F001 TASK-001 ACCEPT done
Step 'ship -NoMerge pushes the verified commit' { & "$s/ship.ps1" F001 TASK-001 -NoMerge }
$shaA = [string](@(& git rev-parse HEAD)[0])
Check 'remote branch is exactly the verified commit' { ([string](@(& git ls-remote origin refs/heads/task/F001-TASK-001)[0]) -split '\s+')[0] -eq $shaA }
$other = Join-Path $root 'commit-other'
& git clone -q -b task/F001-TASK-001 (Join-Path $root 'commit-origin.git') $other 2>$null
Push-Location $other
& git config user.email selftest@example.invalid; & git config user.name selftest
Add-Content -LiteralPath 'src/a.txt' -Value 'pushed by someone else'
& git commit -q -am 'unreviewed change'
& git push -q origin task/F001-TASK-001 2>$null
Pop-Location
if (Test-Path $ghLog) { Remove-Item $ghLog }
Refuse 'ship refuses to merge a PR whose head moved on' { & "$s/ship.ps1" F001 TASK-001 }
Check 'no merge was attempted' { (-not (Test-Path $ghLog)) -or ((Read-TestFile $ghLog) -notmatch 'pr merge') }
# 8b. GitHub-side guard: merge is refused when the PR head is not the verified SHA
$env:FAKE_IMPL_FILE = 'src/b.txt'
Step 'implement TASK-002' { & "$s/implement.ps1" F001 TASK-002 -Implementer fake }
& "$s/pack-review.ps1" F001 TASK-002 | Out-Null
Set-Review $d F001 TASK-002 ACCEPT done
$env:MOCK_GH_PR_HEAD = '0000000000000000000000000000000000000000'
Refuse 'merge refused when the PR head is not the verified commit' { & "$s/ship.ps1" F001 TASK-002 }
Remove-Item Env:MOCK_GH_PR_HEAD
Check 'gh merge got --match-head-commit with the verified SHA' { $sha = [string](@(& git rev-parse HEAD)[0]); (Read-TestFile $ghLog) -match ('pr merge task/F001-TASK-002 .*-match-head-commit ' + $sha) }
# 8c. a formatter commit hook changes staged code: stop before push
$env:FAKE_IMPL_FILE = 'src/c.txt'
Step 'implement TASK-003' { & "$s/implement.ps1" F001 TASK-003 -Implementer fake }
& "$s/pack-review.ps1" F001 TASK-003 | Out-Null
Set-Review $d F001 TASK-003 ACCEPT done
$hook = Join-Path $d '.git/hooks/pre-commit'
Write-TestFile $hook "#!/bin/sh`necho 'formatted by hook' >> src/c.txt`ngit add src/c.txt`necho ran > .git/hook-ran`n"
if (-not $isWin) { & chmod +x $hook }
if (Test-Path $ghLog) { Remove-Item $ghLog }
Refuse 'ship stops when a commit hook changes staged code' { & "$s/ship.ps1" F001 TASK-003 }
Check 'the hook ran' { Test-Path (Join-Path $d '.git/hook-ran') }
Check 'refusal says the commit differs from the review' { $lastOut -match 'differs from the reviewed code' }
Check 'nothing pushed, no PR' { (@(& git ls-remote origin refs/heads/task/F001-TASK-003).Count -eq 0) -and ((-not (Test-Path $ghLog)) -or ((Read-TestFile $ghLog) -notmatch 'pr create')) }
Remove-Item $hook

# === 9. Context budget: pack-task refuses a package that is too big ===============================
$d = New-Repo 'budget' "`$Implementers['tiny'] = @{ Agent = 'script'; Script = '$fake'; Model = ''; Context = 2000 }`n"
$s = Join-Path $d 'scripts'
& "$s/new-feature.ps1" F001 demo | Out-Null
Add-Task $d F001 TASK-001 'src/a.txt'
Commit-All 'base'
& git push -q origin main 2>$null
$env:FAKE_IMPL_FILE = 'src/a.txt'; $env:FAKE_IMPL_MODE = 'ok'
Step 'pack-task within budget' { & "$s/pack-task.ps1" F001 TASK-001 }
Check 'package size is reported in tokens' { (Read-TestFile "$d/.ai/out/F001-TASK-001-task.tokens") -match '^\d+$' }
& git checkout -q -- .
$global:LASTEXITCODE = 0
$packOut = & "$s/pack-task.ps1" F001 TASK-001 -Implementer tiny 2>&1 | Out-String
$packCode = $LASTEXITCODE
Check 'pack-task refuses over budget with exit 4' { $packCode -eq 4 }
Step 'pack-task -Force writes it anyway' { & "$s/pack-task.ps1" F001 TASK-001 -Implementer tiny -Force }
& git checkout -q -- .
$global:LASTEXITCODE = 0
& "$s/implement.ps1" F001 TASK-001 -Implementer tiny *> $null
$implCode = $LASTEXITCODE
Check 'implement exits 4 (too big) and does not run the agent' { ($implCode -eq 4) -and ((Read-TestFile "$d/src/a.txt") -notmatch 'change by') }
& git checkout -q -- .
$global:LASTEXITCODE = 0
& "$s/implement.ps1" F001 TASK-001 -Implementer tiny -Background *> $null
$implCode = $LASTEXITCODE
Check 'implement -Background exits 4 at once' { $implCode -eq 4 }
Check 'too-big is logged' { (Read-TestFile "$d/.ai/metrics/events.jsonl") -match '"event":"too-big"' }

# === 10. Ship refuses a diff outside the task's files ==============================================
$d = New-Repo 'scope' ''
$s = Join-Path $d 'scripts'
& "$s/new-feature.ps1" F001 demo | Out-Null
Add-Task $d F001 TASK-001 'src/a.txt'
Add-Task $d F001 TASK-002 'src/b.txt'
Add-Task $d F001 TASK-003 'src/c.txt'
Add-Task $d F001 TASK-004 'src/d.txt'
New-Item -ItemType Directory -Force -Path "$d/src/shared" | Out-Null
Write-TestFile "$d/src/shared/util.txt" "shared`n"
Write-TestFile "$d/src/other.txt" "other`n"
$t2 = "$d/work/features/F001-demo/tasks/TASK-002.md"
Write-TestFile $t2 ((Read-TestFile $t2).Replace('path/to/shared/**', 'src/shared/**'))
Commit-All 'base'
& git push -q origin main 2>$null
$env:FAKE_IMPL_MODE = 'ok'
function Invoke-ScopeCase([string]$task, [string]$file, [string]$extra) {
  & git switch -q main
  $env:FAKE_IMPL_FILE = $file; $env:FAKE_IMPL_EXTRA = $extra
  & "$s/implement.ps1" F001 $task -Implementer fake | Out-Null
  $env:FAKE_IMPL_EXTRA = ''
  & "$s/pack-review.ps1" F001 $task | Out-Null
  Set-Review $d F001 $task ACCEPT done
}
Invoke-ScopeCase TASK-001 'src/a.txt' 'src/other.txt'
Check 'pack-review warns about the extra file' { (Read-TestFile "$d/.ai/out/F001-TASK-001-review.md") -match 'not in task Files: src/other.txt' }
Refuse 'ship refuses a file outside Files' { & "$s/ship.ps1" F001 TASK-001 -NoMerge }
& git checkout -q -- src ; & git stash -q -u ; & git stash drop -q
Invoke-ScopeCase TASK-002 'src/b.txt' 'src/shared/util.txt'
Refuse 'ship refuses a Forbidden files glob' { & "$s/ship.ps1" F001 TASK-002 -NoMerge }
Check 'pack-review names the forbidden rule' { (Read-TestFile "$d/.ai/out/F001-TASK-002-review.md") -match 'forbidden by the task \(src/shared/\*\*\): src/shared/util.txt' }
& git checkout -q -- src ; & git stash -q -u ; & git stash drop -q
Invoke-ScopeCase TASK-003 'src/c.txt' 'AGENTS.md'
Refuse 'ship refuses a workflow file' { & "$s/ship.ps1" F001 TASK-003 -NoMerge }
& git checkout -q -- . ; & git stash -q -u ; & git stash drop -q
Invoke-ScopeCase TASK-004 'src/d.txt' ''
Step 'ship accepts a diff inside Files' { & "$s/ship.ps1" F001 TASK-004 }

# === 11. Metrics and size levels ===================================================================
$ev = Read-TestFile "$d/.ai/metrics/events.jsonl"
Check 'metrics: implement, pack-review, review and ship are logged' { ($ev -match '"event":"implement"') -and ($ev -match '"event":"pack-review"') -and ($ev -match '"event":"review"') -and ($ev -match '"event":"ship"') }
Step 'metrics summary runs' { & "$s/metrics.ps1" }
Check 'metrics summary lists TASK-004 as shipped' { (& "$s/metrics.ps1" | Out-String) -match 'TASK-004\s+S\s.*yes' }
Step 'metrics -PeakTokens records a peak' { & "$s/metrics.ps1" F001 TASK-004 -PeakTokens 30000 }
Check 'peak shows in the summary' { (& "$s/metrics.ps1" -Feature F001 | Out-String) -match '30k' }

# Synthetic histories: n tasks at a level, first verdicts and peak tokens
function Write-History([string]$dir, [string]$level, [string[]]$verdicts, [int[]]$peaks) {
  $lines = @()
  for ($i = 0; $i -lt $verdicts.Count; $i++) {
    $task = 'TASK-{0:D3}' -f ($i + 1); $ts = (Get-Date).AddMinutes($i).ToUniversalTime().ToString('o')
    $lines += "{`"event`":`"implement`",`"feature`":`"F009`",`"task`":`"$task`",`"level`":`"$level`",`"context`":86016,`"pkg_tokens`":9000,`"peak_tokens`":$($peaks[$i]),`"result`":0,`"seconds`":600,`"ts`":`"$ts`"}"
    $lines += "{`"event`":`"review`",`"feature`":`"F009`",`"task`":`"$task`",`"level`":`"$level`",`"verdict`":`"$($verdicts[$i])`",`"issues`":1,`"reviewed_tree`":`"t$i`",`"ts`":`"$ts`"}"
  }
  New-Item -ItemType Directory -Force -Path "$dir/.ai/metrics" | Out-Null
  Write-TestFile "$dir/.ai/metrics/events.jsonl" (($lines -join "`n") + "`n")
}
$d = New-Repo 'levels' "`$CheckCmds = @('npm test')`n"
$s = Join-Path $d 'scripts'
$ok8 = @('ACCEPT') * 8; $low = @(30000) * 8
Write-History $d 'S' $ok8 $low
Check 'metrics recommends PROMOTE after 8 clean tasks' { (& "$s/metrics.ps1" | Out-String) -match "PROMOTE: set .SizeLevel = 'M'" }
Write-History $d 'S' (@('ACCEPT') * 5) (@(30000) * 5)
Check 'metrics says STAY with too few tasks' { (& "$s/metrics.ps1" | Out-String) -match 'STAY at S: 5 of 8' }
$cfg = Join-Path $d '.ai/config.ps1'
Write-TestFile $cfg ((Read-TestFile $cfg) + "`n`$SizeLevel = 'M'`n")
Write-History $d 'M' @('ACCEPT', 'CHANGES', 'CHANGES', 'ACCEPT', 'CHANGES', 'ACCEPT') (@(30000) * 6)
Check 'metrics says STEP BACK under 70% ACCEPT' { (& "$s/metrics.ps1" | Out-String) -match "STEP BACK: first-pass ACCEPT at M.*Set .SizeLevel = 'S'" }
Write-History $d 'M' (@('ACCEPT') * 6) @(30000, 56000, 30000, 60000, 30000, 30000)
Check 'metrics says STEP BACK over the context budget' { (& "$s/metrics.ps1" | Out-String) -match 'STEP BACK: 2 of the last 6 tasks at M used more than 60%' }
Write-TestFile $cfg ((Read-TestFile $cfg) + "`n`$SizeLevel = 'XL'`n")
Refuse 'unknown size level is refused' { & "$s/metrics.ps1" }

# Task-level size pin changes the limits pack-review warns about
$d = New-Repo 'sizepin' ''
$s = Join-Path $d 'scripts'
& "$s/new-feature.ps1" F001 demo | Out-Null
Add-Task $d F001 TASK-001 'src/a.txt'
Commit-All 'base'
Write-TestFile "$d/src/a.txt" ((1..200 | ForEach-Object { "line $_" }) -join "`n")
& "$s/pack-review.ps1" F001 TASK-001 | Out-Null
Check 'level S warns at 200 lines' { (Read-TestFile "$d/.ai/out/F001-TASK-001-review.md") -match 'lines changed \(limit 150, level S\)' }
$tf = "$d/work/features/F001-demo/tasks/TASK-001.md"
Write-TestFile $tf ([regex]::Replace((Read-TestFile $tf), '(?m)^size:[^\r\n]*', 'size: M'))
& "$s/pack-review.ps1" F001 TASK-001 | Out-Null
Check 'size: M in the task allows 200 lines' { (Read-TestFile "$d/.ai/out/F001-TASK-001-review.md") -notmatch 'lines changed' }

# === summary ===================================================================================
$env:PATH = $origPath
Remove-Item Env:FAKE_IMPL_MODE, Env:FAKE_IMPL_FILE, Env:FAKE_IMPL_EXTRA, Env:MOCK_GH_PR_HEAD -ErrorAction SilentlyContinue
Set-Location $src
$results | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
Write-Host ("PowerShell " + $PSVersionTable.PSVersion.ToString() + " (" + $PSVersionTable.PSEdition + ")")
Remove-Item -Recurse -Force $root -ErrorAction SilentlyContinue
$failedSteps = @($results | Where-Object { $_.Result -eq 'FAIL' })
$skipped = @($results | Where-Object { $_.Result -eq 'SKIP' }).Count
$note = ''; if ($skipped) { $note = ", $skipped skipped" }
if ($failedSteps.Count) { Write-Host "SELFTEST FAILED ($($failedSteps.Count) of $($results.Count) steps$note)"; exit 1 }
Write-Host "SELFTEST PASSED ($($results.Count - $skipped) steps$note)"; exit 0
