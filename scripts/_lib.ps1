# Shared helpers. Dot-sourced by the other scripts. Works on Windows PowerShell 5.1 and PowerShell 7.
$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
# Defaults for settings that older copies of .ai/config.ps1 do not have
$SizeLevels = @(
  @{ Name = 'S'; MaxLines = 150; MaxFiles = 3 }
  @{ Name = 'M'; MaxLines = 250; MaxFiles = 4 }
  @{ Name = 'L'; MaxLines = 400; MaxFiles = 5 }
)
$SizeLevel = ''               # '' = use $MaxLinesPerTask / $MaxFilesPerTask as set in the config
$PackageBudget = 0.3; $ContextBudget = 0.6; $CharsPerToken = 3.2
$MetricsWindow = 10; $PromoteMinTasks = 8; $PromoteAccept = 0.8; $DemoteAccept = 0.7
$AlwaysForbidden = @('.ai/**', 'scripts/**', 'ai.cmd', 'AGENTS.md', 'CLAUDE.md', 'GEMINI.md', 'opencode.json', '.gitignore')
$MetricsFile = '.ai/metrics/events.jsonl'
. (Join-Path $Root '.ai/config.ps1')
$Utf8 = New-Object System.Text.UTF8Encoding $false
try { [Console]::OutputEncoding = $Utf8 } catch { }
$OutDir = '.ai/out'
$Fence = '```'

# $global:AiLastError keeps the message for callers in the same session (e.g. selftest), since stderr
# written with [Console]::Error is not part of PowerShell's streams.
function Fail([string]$msg) { $global:AiLastError = $msg; [Console]::Error.WriteLine("error: $msg"); exit 1 }
function P([string]$rel) { return (Join-Path $Root $rel) }
function Read-Text([string]$rel) { return [IO.File]::ReadAllText((P $rel), $Utf8) }
function Write-Text([string]$rel, [string]$text) { [IO.File]::WriteAllText((P $rel), $text, $Utf8) }
function Test-Rel([string]$rel) { return (Test-Path -LiteralPath (P $rel)) }

# Get-FeatureDir F001 -> work/features/F001-slug
function Get-FeatureDir([string]$id) {
  $d = Get-ChildItem -Directory -Path (P 'work/features') -Filter "$id-*" -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $d) { Fail "feature $id not found under work/features/" }
  return "work/features/$($d.Name)"
}

# Paths listed (in backticks) in the "## Files" section of a task file
function Get-TaskFiles([string]$taskRel) {
  $inFiles = $false
  $files = @()
  foreach ($line in ((Read-Text $taskRel) -split "`r?`n")) {
    if ($line -match '^## Files') { $inFiles = $true; continue }
    if ($line -match '^## ') { $inFiles = $false }
    if ($inFiles) {
      foreach ($m in [regex]::Matches($line, '`([^`]+)`')) {
        $f = $m.Groups[1].Value
        if ($f -notlike 'path/to/*') { $files += $f }
      }
    }
  }
  return $files
}

# Value of a frontmatter key (first match), e.g. Get-Front $file 'status'
function Get-Front([string]$rel, [string]$key) {
  $m = [regex]::Match((Read-Text $rel), "(?m)^$($key): *([A-Za-z-]+)")
  if ($m.Success) { return $m.Groups[1].Value } else { return '' }
}

function Set-TaskStatus([string]$taskRel, [string]$status) {
  $re = New-Object System.Text.RegularExpressions.Regex '(?m)^status: [^\r\n]*'
  Write-Text $taskRel ($re.Replace((Read-Text $taskRel), "status: $status", 1))
}

# Run git, drop stderr, return stdout lines.
# core.quotepath=off: paths come back as real UTF-8 text (e.g. src/<CJK>.txt), not "\350\250..." escapes,
# whatever the user's own Git config says.
function Invoke-Git {
  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Fail 'git not found. Install Git for Windows: winget install --id Git.Git'
  }
  $out = & git -c core.quotepath=off @args 2>$null
  return $out
}

# Paths from a git command, read machine-readably: the command is run with -z (NUL-separated,
# never quoted or escaped), e.g. Get-GitPaths ls-files --others --exclude-standard
function Get-GitPaths {
  $sub = $args[0]; $rest = @($args | Select-Object -Skip 1)
  $raw = @(Invoke-Git $sub -z @rest) -join "`n"
  return @($raw.Split([char]0) | Where-Object { $_ -ne '' })
}

# A literal (no wildcard) pathspec, safe for any file name
function Get-LiteralSpec([string]$path) { return ":(literal)$path" }

New-Item -ItemType Directory -Force -Path (P $OutDir) | Out-Null

# Resolve an implementer profile from $Implementers, with optional overrides.
function Get-Implementer([string]$name, [string]$model, [string]$agent) {
  if (-not $name) { $name = $DefaultImplementer }
  if (-not $Implementers.ContainsKey($name)) {
    Fail ("unknown implementer '$name'. Known: " + (($Implementers.Keys | Sort-Object) -join ', '))
  }
  $p = @{ Name = $name }
  foreach ($k in $Implementers[$name].Keys) { $p[$k] = $Implementers[$name][$k] }
  if ($model) { $p.Model = $model }
  if ($agent) { $p.Agent = $agent }
  return $p
}

function Get-CurrentBranch { return [string](@(Invoke-Git rev-parse --abbrev-ref HEAD)[0]) }
function Get-BaseName { return ($BaseBranch -replace '^origin/', '') }

# Raw frontmatter value (any non-space token), e.g. a hash
function Get-FrontValue([string]$rel, [string]$key) {
  $m = [regex]::Match((Read-Text $rel), "(?m)^$($key): *([^\s#]+)")
  if ($m.Success) { return $m.Groups[1].Value } else { return '' }
}

function Get-TaskBranch([string]$feature, [string]$taskId) { return "task/$feature-$taskId" }

# Task ids in a task file's `depends_on:` (inline [A, B] or a YAML block list)
function Get-TaskDeps([string]$taskRel) {
  $fm = [regex]::Match((Read-Text $taskRel), '(?s)^\uFEFF?---\r?\n(.*?)\r?\n---')
  if (-not $fm.Success) { return @() }
  $deps = @(); $inList = $false
  foreach ($l in ($fm.Groups[1].Value -split "`r?`n")) {
    $m = [regex]::Match($l, '^depends_on:\s*([^#]*)')
    if ($m.Success) {
      $v = $m.Groups[1].Value.Trim()
      if ($v -match '^\[(.*)\]$') { $deps += @($Matches[1] -split ',') }
      elseif ($v) { $deps += $v }
      else { $inList = $true }
      continue
    }
    if ($inList) {
      $m = [regex]::Match($l, '^\s*-\s*([^#]*)')
      if ($m.Success) { $deps += $m.Groups[1].Value } else { $inList = $false }
    }
  }
  return @($deps | ForEach-Object { $_.Trim().Trim('"', "'").Trim() } | Where-Object { $_ })
}

# `status:` of a task file as committed on a ref ('' if the file is not there)
function Get-TaskStatusAt([string]$ref, [string]$taskRel) {
  $text = @(Invoke-Git show "${ref}:$taskRel") -join "`n"
  $m = [regex]::Match($text, '(?m)^status: *([A-Za-z-]+)')
  if ($m.Success) { return $m.Groups[1].Value } else { return '' }
}

# The newest of origin/<base> (fetched first) and local <base>, so a stale local base branch is never
# used as a starting point. Prefers the local name when both point at the same commit.
# Returns '' when neither exists.
function Get-NewestBaseRef {
  $base = Get-BaseName
  $local = ''; $remote = ''
  if (@(Invoke-Git rev-parse --verify --quiet "refs/heads/$base").Count) { $local = $base }
  if (@(Invoke-Git remote) -contains 'origin') {
    Invoke-Git fetch --quiet origin $base | Out-Null
    if (@(Invoke-Git rev-parse --verify --quiet "refs/remotes/origin/$base").Count) { $remote = "origin/$base" }
  }
  if (-not $remote) { return $local }
  if (-not $local) { return $remote }
  $a = [string](@(Invoke-Git rev-parse $local)[0]); $b = [string](@(Invoke-Git rev-parse $remote)[0])
  if ($a -eq $b) { return $local }
  Invoke-Git merge-base --is-ancestor $local $remote | Out-Null
  if ($LASTEXITCODE -eq 0) { return $remote }
  Invoke-Git merge-base --is-ancestor $remote $local | Out-Null
  if ($LASTEXITCODE -ne 0) { Write-Host "WARNING: local $base and origin/$base have diverged; using local $base. Pull to bring them together." }
  return $local
}

# Put the repo on task/<feature>-<task> before anything is written.
# - dependencies first: every `depends_on` task must be `done` in the code this task starts from
#   (the newest base branch for a new branch; the task branch itself if it exists). A dependency
#   whose PR is still open (ship -NoMerge) is not done there, so the task waits. Nothing is changed.
# - already there: nothing more to do
# - new branch: created from the newest base (origin/<base> if local <base> is stale); uncommitted
#   changes come along only when you start on the base branch
# - existing branch: switched to with a clean tree; -MergeBase also merges the newest base into it
# - on any other branch (e.g. another task's open PR): only with a clean tree
function Enter-TaskBranch([string]$feature, [string]$taskId, [switch]$MergeBase) {
  $branch = Get-TaskBranch $feature $taskId
  $current = Get-CurrentBranch
  $base = Get-BaseName
  $dir = Get-FeatureDir $feature
  $taskRel = "$dir/tasks/$taskId.md"
  $startRef = Get-NewestBaseRef
  if (-not $startRef) { $startRef = 'HEAD' }
  $exists = @(Invoke-Git rev-parse --verify --quiet "refs/heads/$branch").Count -gt 0

  $deps = @()
  if (Test-Rel $taskRel) { $deps = @(Get-TaskDeps $taskRel) }
  if ($deps.Count) {
    if ($current -eq $branch) { $checkRef = 'HEAD' }
    elseif ($exists -and -not $MergeBase) { $checkRef = $branch }
    else { $checkRef = $startRef }
    $waiting = @(); $onStart = $true
    foreach ($dep in $deps) {
      $st = Get-TaskStatusAt $checkRef "$dir/tasks/$dep.md"
      if ($st -ne 'done') {
        if (-not $st) { $st = 'not found' }
        $waiting += "$dep ($st)"
        if ((Get-TaskStatusAt $startRef "$dir/tasks/$dep.md") -ne 'done') { $onStart = $false }
      }
    }
    if ($waiting.Count) {
      $where = $checkRef; if ($checkRef -eq 'HEAD') { $where = $current }
      if ($checkRef -ne $startRef -and $onStart) {
        $hint = "They are merged into $startRef, but '$branch' does not have them yet. Merge $startRef into '$branch' (or use .\ai run-task)."
      } else {
        $hint = "Ship each one and merge its PR into $base first; a PR left open (ship -NoMerge) does not count."
      }
      Fail "$taskId waits for $($waiting -join ', '): not done on $where. $hint Nothing was changed."
    }
  }

  if ($current -eq $branch) { return }
  $dirty = @(Invoke-Git status --porcelain).Count -gt 0
  if ($dirty -and ($current -ne $base -or $exists)) {
    Fail "on '$current' with uncommitted changes, but $taskId must run on its own branch '$branch'. Commit or stash first. Nothing was changed."
  }
  if ($exists) {
    & git switch -q $branch
  } else {
    & git switch -q --no-track -c $branch $startRef
  }
  if ((Get-CurrentBranch) -ne $branch) { Fail "could not switch to '$branch'. Nothing was changed." }
  if ($exists) { Write-Host "on branch $branch" } else { Write-Host "on new branch $branch (from $startRef)" }
  if ($exists -and $MergeBase -and $startRef -ne 'HEAD') {
    & git merge -q --no-edit $startRef
    if ($LASTEXITCODE -ne 0) {
      & git merge --abort 2>$null
      Fail "merging $startRef into $branch failed; resolve it by hand first"
    }
  }
}

# Content hash of what would be shipped: the whole working tree as `git add -A` would stage it
# (tracked, staged, unstaged and new files, minus .gitignore), excluding review bookkeeping:
# the task's review files are dropped and the task file's status line is normalised.
function Get-ReviewFingerprint([string]$dir, [string]$taskId) {
  $idx = P "$OutDir/fingerprint.index"
  $normFile = P "$OutDir/fingerprint.task"
  if (Test-Path -LiteralPath $idx) { Remove-Item -LiteralPath $idx -Force }
  $oldIdx = $env:GIT_INDEX_FILE
  try {
    $env:GIT_INDEX_FILE = $idx
    Invoke-Git read-tree HEAD | Out-Null
    Invoke-Git add -A | Out-Null
    # Paths are read with -z and compared as plain strings, so non-ASCII folder or file names
    # (e.g. F001-<CJK>) match exactly; update-index takes literal paths.
    $prefix = "$dir/reviews/$taskId."
    foreach ($f in @(Get-GitPaths ls-files -- (Get-LiteralSpec "$dir/reviews"))) {
      if ($f.StartsWith($prefix, [StringComparison]::Ordinal)) { Invoke-Git update-index --force-remove -- $f | Out-Null }
    }
    $task = "$dir/tasks/$taskId.md"
    if (Test-Rel $task) {
      $norm = [regex]::Replace((Read-Text $task), '(?m)^status:[^\r\n]*', 'status: <any>')
      [IO.File]::WriteAllText($normFile, $norm, $Utf8)
      $blob = [string](@(Invoke-Git hash-object -w --path $task $normFile)[0])
      Invoke-Git update-index --add --cacheinfo "100644,$blob,$task" | Out-Null
    }
    $tree = [string](@(Invoke-Git write-tree)[0])
  } finally {
    if ($oldIdx) { $env:GIT_INDEX_FILE = $oldIdx } else { Remove-Item Env:GIT_INDEX_FILE -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $idx -Force -ErrorAction SilentlyContinue
  }
  if (-not $tree) { Fail 'could not compute the review fingerprint (git write-tree failed)' }
  return $tree
}

# --- task size levels -------------------------------------------------------------------------
function Get-SizeLevel([string]$name) {
  foreach ($l in $SizeLevels) { if ($l.Name -eq $name) { return $l } }
  return $null
}
function Get-LevelIndex([string]$name) {
  for ($i = 0; $i -lt @($SizeLevels).Count; $i++) { if (@($SizeLevels)[$i].Name -eq $name) { return $i } }
  return -1
}
# (exit here would only leave this dot-sourced file, so a bad name is reported by Get-TaskLevel)
$SizeLevelError = ''
if ($SizeLevel) {
  $lv = Get-SizeLevel $SizeLevel
  if ($lv) { $MaxLinesPerTask = $lv.MaxLines; $MaxFilesPerTask = $lv.MaxFiles }
  else { $SizeLevelError = "`$SizeLevel '$SizeLevel' in .ai/config.ps1 is not in `$SizeLevels (" + ((@($SizeLevels) | ForEach-Object { $_.Name }) -join ', ') + ')' }
}
function Assert-SizeLevel { if ($SizeLevelError) { Fail $SizeLevelError } }
function Format-Pct([double]$x) { return ([string][Math]::Round($x * 100) + '%') }
# Level of one task: its own `size:` frontmatter, else $SizeLevel. Returns @{ Name; MaxLines; MaxFiles }.
function Get-TaskLevel([string]$taskRel) {
  Assert-SizeLevel
  $n = Get-Front $taskRel 'size'
  if ($n) {
    $lv = Get-SizeLevel $n
    if (-not $lv) { Fail "$taskRel has size: $n, which is not in `$SizeLevels" }
    return $lv
  }
  $name = $SizeLevel; if (-not $name) { $name = 'custom' }
  return @{ Name = $name; MaxLines = $MaxLinesPerTask; MaxFiles = $MaxFilesPerTask }
}

# --- context estimate ---------------------------------------------------------------------------
# Rough token count: ASCII at $CharsPerToken chars per token, every other character as 1 token
# (CJK text is about one token per character). Errs on the high side for code.
function Measure-Tokens([string]$text) {
  if (-not $text) { return 0 }
  $wide = [regex]::Matches($text, '[^\x00-\x7F]').Count
  return [int][Math]::Ceiling(($text.Length - $wide) / $CharsPerToken) + $wide
}

# --- diff base and changed files -----------------------------------------------------------------
# Newest merge-base of HEAD with origin/<base> and local <base>, so a stale local main does not
# make already-merged files look like task changes. Returns @{ Sha; Label }.
function Get-DiffBase {
  $baseName = Get-BaseName
  $candidates = @()
  if (@(Invoke-Git remote) -contains 'origin') {
    Invoke-Git fetch --quiet origin $baseName | Out-Null
    $candidates += "origin/$baseName"
  }
  $candidates += $baseName
  $base = ''; $baseRef = ''
  foreach ($ref in $candidates) {
    $mb = @(Invoke-Git merge-base HEAD $ref)[0]
    if (-not $mb) { continue }
    if (-not $base) { $base = $mb; $baseRef = $ref; continue }
    Invoke-Git merge-base --is-ancestor $base $mb | Out-Null
    if ($LASTEXITCODE -eq 0) { $base = $mb; $baseRef = $ref }
  }
  if (-not $base) { $base = 'HEAD'; $baseRef = 'HEAD' }
  return @{ Sha = $base; Label = "$baseRef ($($base.Substring(0, [Math]::Min(7, $base.Length))))" }
}
$UntrackedSkip = '^(\.venv|venv|node_modules|__pycache__)/'
# Paths are read with -z (Get-GitPaths), so non-ASCII names work with default Git settings.
function Get-UntrackedFiles { return @(@(Get-GitPaths ls-files --others --exclude-standard) | Where-Object { $_ -notmatch $UntrackedSkip }) }
# Every path that differs from $base: committed, staged, unstaged and new files
function Get-ChangedFiles([string]$base) {
  return @(@(@(Get-GitPaths diff --name-only --no-renames $base) + (Get-UntrackedFiles)) | Where-Object { $_ } | Sort-Object -Unique)
}

# --- allowed / forbidden files -------------------------------------------------------------------
# Paths or globs (in backticks) in the "## Forbidden files" section of a task file
function Get-TaskForbidden([string]$taskRel) {
  $in = $false; $out = @()
  foreach ($line in ((Read-Text $taskRel) -split "`r?`n")) {
    if ($line -match '^## Forbidden') { $in = $true; continue }
    if ($line -match '^## ') { $in = $false }
    if ($in) { foreach ($m in [regex]::Matches($line, '`([^`]+)`')) { if ($m.Groups[1].Value -notlike 'path/to/*') { $out += $m.Groups[1].Value } } }
  }
  return $out
}
# Glob match on repo-relative paths with forward slashes; ** and * both match across folders
function Test-PathGlob([string]$path, [string]$glob) {
  $g = ($glob -replace '\\', '/') -replace '\*\*', '*'
  return (($path -replace '\\', '/') -like $g)
}
# Scope problems for a list of changed files. Bookkeeping in the task's own feature folder is allowed.
# Returns strings; empty = inside scope.
function Get-ScopeViolations([string]$dir, [string]$taskRel, [string[]]$changed) {
  $allowed = @(Get-TaskFiles $taskRel | ForEach-Object { $_ -replace '\\', '/' })
  $forbidden = @(Get-TaskForbidden $taskRel)
  $out = @()
  foreach ($f in $changed) {
    $f = $f -replace '\\', '/'
    if ($f.StartsWith("$dir/", [StringComparison]::Ordinal)) { continue }
    $hit = @($forbidden | Where-Object { Test-PathGlob $f $_ })
    if ($hit.Count) { $out += "forbidden by the task ($($hit[0])): $f"; continue }
    if ($allowed -notcontains $f) {
      $always = @($AlwaysForbidden | Where-Object { Test-PathGlob $f $_ })
      if ($always.Count) { $out += "workflow file, never part of a task unless listed in Files ($($always[0])): $f" }
      else { $out += "changed file not in task Files: $f" }
    }
  }
  return $out
}

# --- metrics --------------------------------------------------------------------------------------
# One JSON object per line in $MetricsFile (git-ignored, survives branch switches). Read by `.\ai metrics`.
function Add-Metric([hashtable]$data) {
  $data.ts = (Get-Date).ToUniversalTime().ToString('o')
  $path = P $MetricsFile
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
  $json = (New-Object PSObject -Property $data) | ConvertTo-Json -Compress -Depth 4
  [IO.File]::AppendAllText($path, $json + "`n", $Utf8)
}
# Numbered issues in a review file's "## Issues" section (what the reviewer asked to change)
function Get-ReviewIssueCount([string]$rel) {
  $in = $false; $n = 0
  foreach ($line in ((Read-Text $rel) -split "`r?`n")) {
    if ($line -match '^## Issues') { $in = $true; continue }
    if ($line -match '^## ') { $in = $false }
    if ($in -and $line -match '^\s*\d+\.\s+\S') { $n++ }
  }
  return $n
}
# [GUESS] llama-server --metrics exposes llamacpp:n_tokens_max (largest context seen since start). Returns -1 if unknown.
function Get-ServerPeakTokens([string]$url) {
  if (-not $url) { return -1 }
  try {
    $txt = [string](Invoke-WebRequest -Uri $url -TimeoutSec 5 -UseBasicParsing).Content
    $m = [regex]::Match($txt, '(?m)^llamacpp:n_tokens_max\s+([0-9.eE+]+)')
    if ($m.Success) { return [int][double]$m.Groups[1].Value }
  } catch { }
  return -1
}
