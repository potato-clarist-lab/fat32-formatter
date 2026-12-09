# Usage: .\ai check
# Runs every command in $CheckCmds (.ai/config.ps1). Exit 0 only if all pass.
# Full output is saved to .ai/out/check.log for pack-review.
. "$PSScriptRoot/_lib.ps1"
$log = New-Object System.Collections.Generic.List[string]
# Warn when a dependency folder exists but git does not ignore it (linters and pack-review would read it)
foreach ($d in '.venv', 'venv', 'node_modules') {
  if ((Test-Rel $d) -and (Get-Command git -ErrorAction SilentlyContinue)) {
    & git check-ignore -q $d 2>$null
    if ($LASTEXITCODE -ne 0) { Write-Host "WARNING: $d/ is not in .gitignore. Add it, or linters may scan it."; $log.Add("WARNING: $d/ not in .gitignore") }
  }
}
# An npm script command: returns @{ Script; Optional; Workspaces; AllWorkspaces } or $null for any other command.
# Understands --workspace/-w <name|path> (repeatable, also --workspace=x) and --workspaces/-ws.
function Get-NpmScript([string]$cmd) {
  $m = [regex]::Match($cmd, '^\s*npm(?:\.cmd)?\s+(?:(?:run|run-script)\s+([^\s]+)|(test|t|start)\b)')
  if (-not $m.Success) { return $null }
  $name = $m.Groups[1].Value
  if (-not $name) { $name = $m.Groups[2].Value }
  if ($name -eq 't') { $name = 'test' }
  $ws = @(); $all = $false; $optional = $false
  $tok = @($cmd.Trim() -split '\s+')
  for ($i = 0; $i -lt $tok.Count; $i++) {
    $a = $tok[$i]
    if ($a -eq '--') { break }   # the rest are arguments for the script itself
    if ($a -eq '--if-present') { $optional = $true }
    elseif ($a -eq '--workspace' -or $a -eq '-w') { if ($i + 1 -lt $tok.Count) { $ws += $tok[$i + 1]; $i++ } }
    elseif ($a -match '^(?:--workspace|-w)=(.+)$') { $ws += $Matches[1] }
    elseif ($a -eq '--workspaces' -or $a -eq '-ws' -or $a -eq '--workspaces=true') { $all = $true }
  }
  return @{ Script = $name; Optional = $optional; Workspaces = $ws; AllWorkspaces = $all }
}

# Script names in one package.json (relative folder, '' = root)
function Get-PackageScripts([string]$folder) {
  $rel = 'package.json'; if ($folder) { $rel = "$folder/package.json" }
  if (-not (Test-Rel $rel)) { return $null }
  try {
    $pkg = (Read-Text $rel) | ConvertFrom-Json
    if ($pkg.scripts) { return @($pkg.scripts.PSObject.Properties | ForEach-Object { $_.Name }) }
  } catch { }
  return @()
}

# npm workspaces declared in the root package.json: list of @{ Name; Path }
$npmWorkspaces = $null
function Get-NpmWorkspaces {
  if ($null -ne $script:npmWorkspaces) { return $script:npmWorkspaces }
  $list = @()
  if (Test-Rel 'package.json') {
    try {
      $pkg = (Read-Text 'package.json') | ConvertFrom-Json
      $pats = $pkg.workspaces
      if ($pats -and $pats.packages) { $pats = $pats.packages }
      foreach ($pat in @($pats)) {
        if (-not $pat) { continue }
        $pat = ([string]$pat).Replace('\', '/') -replace '^\./', '' -replace '/+$', ''
        foreach ($hit in @(Resolve-Path -Path (P $pat) -ErrorAction SilentlyContinue)) {
          $full = $hit.ProviderPath
          if (-not (Test-Path -LiteralPath (Join-Path $full 'package.json'))) { continue }
          $rel = $full.Substring($Root.Length).Replace('\', '/').Trim('/')
          $name = ''
          try { $name = [string]((Get-Content -Raw -LiteralPath (Join-Path $full 'package.json') -Encoding UTF8 | ConvertFrom-Json).name) } catch { }
          $list += @{ Name = $name; Path = $rel }
        }
      }
    } catch { }
  }
  $script:npmWorkspaces = $list
  return $list
}

# Decide what to do with an npm script command before running it:
# @{ Action = 'run' } | @{ Action = 'skip'; Why } | @{ Action = 'fail'; Why }
function Resolve-NpmCheck($npm) {
  $s = $npm.Script
  if (-not (Test-Rel 'package.json')) {
    if ($npm.Optional) { return @{ Action = 'skip'; Why = "optional: package.json not found" } }
    return @{ Action = 'fail'; Why = "required script '$s': package.json not found" }
  }
  $targets = @()   # @{ Label; Folder }
  if ($npm.AllWorkspaces) {
    $wsAll = @(Get-NpmWorkspaces)
    if ($wsAll.Count -eq 0) { return @{ Action = 'fail'; Why = 'npm --workspaces, but package.json declares no workspaces' } }
    foreach ($w in $wsAll) { $targets += @{ Label = "workspace $($w.Path)"; Folder = $w.Path } }
  } elseif ($npm.Workspaces.Count) {
    foreach ($want in $npm.Workspaces) {
      $norm = $want.Replace('\', '/') -replace '^\./', '' -replace '/+$', ''
      $hit = @(Get-NpmWorkspaces | Where-Object { $_.Name -eq $want -or $_.Path -eq $norm }) | Select-Object -First 1
      if (-not $hit) { return @{ Action = 'fail'; Why = "workspace '$want' is not one of the workspaces in package.json" } }
      $targets += @{ Label = "workspace $($hit.Path)"; Folder = $hit.Path }
    }
  } else {
    $targets += @{ Label = 'package.json'; Folder = '' }
  }
  $have = @(); $missing = @()
  foreach ($tg in $targets) {
    if (@(Get-PackageScripts $tg.Folder) -contains $s) { $have += $tg } else { $missing += $tg }
  }
  if ($missing.Count -eq 0) { return @{ Action = 'run' } }
  $where = ($missing | ForEach-Object { if ($_.Folder) { "$($_.Folder)/package.json" } else { 'package.json' } }) -join ', '
  if ($npm.Optional) {
    if ($have.Count) { return @{ Action = 'run' } }
    return @{ Action = 'skip'; Why = "optional: no '$s' script in $where" }
  }
  return @{ Action = 'fail'; Why = "required script '$s' is missing from $where" }
}

$failed = $false
$ran = 0
$cmds = @($CheckCmds | Where-Object { $_ -and ([string]$_).Trim() })
if ($cmds.Count -eq 0) {
  $msg = 'NO CHECKS CONFIGURED: set $CheckCmds in .ai/config.ps1 (e.g. ''pytest -q'' or ''npm test'').'
  Write-Host $msg; $log.Add($msg)
  Write-Text "$OutDir/check.log" (($log -join "`n") + "`n")
  exit 1
}
foreach ($c in $cmds) {
  Write-Host "> $c"; $log.Add("> $c")
  $npm = Get-NpmScript $c
  if ($npm) {
    $plan = Resolve-NpmCheck $npm
    if ($plan.Action -eq 'skip') {
      $m2 = "  SKIP ($($plan.Why))"; Write-Host $m2; $log.Add($m2); continue
    }
    if ($plan.Action -eq 'fail') {
      $m2 = "  FAIL ($($plan.Why))"; Write-Host $m2; $log.Add($m2); $failed = $true; continue
    }
  }
  if ($env:OS -eq 'Windows_NT') { $out = & cmd.exe /d /c "$c 2>&1" } else { $out = & sh -c "$c 2>&1" }
  $code = $LASTEXITCODE
  $ran++
  $lines = @($out | ForEach-Object { [string]$_ })
  foreach ($l in $lines) { $log.Add($l) }
  if ($code -eq 0) {
    Write-Host '  PASS'; $log.Add('  PASS')
  } else {
    Write-Host "  FAIL (exit $code). Last lines:"; $log.Add("  FAIL (exit $code)")
    $lines | Select-Object -Last 40 | ForEach-Object { Write-Host "    $_" }
    $failed = $true
  }
}
if ($failed) {
  $msg = 'CHECKS FAILED, full output in .ai/out/check.log'
} elseif ($ran -eq 0) {
  $failed = $true
  $msg = 'NO REAL CHECK RAN: every command was skipped. Add a test/lint script, or set $CheckCmds for your project (e.g. ''pytest -q'').'
} else {
  $msg = "ALL CHECKS PASSED ($ran ran)"
}
Write-Host $msg; $log.Add($msg)
Write-Text "$OutDir/check.log" (($log -join "`n") + "`n")
if ($failed) { exit 1 } else { exit 0 }
