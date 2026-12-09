# Usage: .\ai metrics                         summary per size level + what to do next (promote / stay / step back)
#        .\ai metrics -Feature F010,F011      only these features, with a per-feature table (A/B comparison)
#        .\ai metrics -Last 20                show the last 20 tasks (default 10)
#        .\ai metrics F001 TASK-001 -PeakTokens 48000   record a run's peak context by hand
# Reads $MetricsFile (written by implement, pack-task, pack-review, set-status and ship).
param([string]$Feature, [string]$TaskId, [int]$PeakTokens = 0, [int]$Last = 10)
. "$PSScriptRoot/_lib.ps1"
Assert-SizeLevel

if ($PeakTokens -gt 0) {
  if (-not $Feature -or -not $TaskId) { Fail 'usage: .\ai metrics <F001> <TASK-ID> -PeakTokens <n>' }
  $impl = Get-Implementer '' '' ''
  Add-Metric @{ event = 'context'; feature = $Feature; task = $TaskId; peak_tokens = $PeakTokens; context = [int]$impl.Context }
  Write-Output "recorded peak context $PeakTokens for $Feature $TaskId"
  exit 0
}

$features = @()
if ($Feature) { $features = @($Feature -split '[,; ]+' | Where-Object { $_ }) }
if (-not (Test-Rel $MetricsFile)) { Write-Output "no metrics yet ($MetricsFile). They are written by .\ai implement, pack-review, set-status and ship."; exit 0 }

$events = @()
foreach ($line in ((Read-Text $MetricsFile) -split "`r?`n")) {
  if (-not $line.Trim()) { continue }
  try { $e = $line | ConvertFrom-Json } catch { continue }
  if ($features.Count -and ($features -notcontains $e.feature)) { continue }
  if ($TaskId -and $e.task -ne $TaskId) { continue }
  $events += $e
}
if (-not $events.Count) { Write-Output 'no matching metrics'; exit 0 }

# --- one row per task -------------------------------------------------------------------------
$byTask = [ordered]@{}
foreach ($e in ($events | Sort-Object ts)) {
  $k = "$($e.feature) $($e.task)"
  if (-not $byTask.Contains($k)) {
    $byTask[$k] = [pscustomobject]@{ Feature = $e.feature; Task = $e.task; Level = ''; Runs = 0; Seconds = 0
      Reviews = [ordered]@{}; PkgTokens = 0; Peak = -1; Context = 0; TooBig = 0; Lines = 0; Files = 0; Scope = 0
      Shipped = $false; Last = '' }
  }
  $r = $byTask[$k]; $r.Last = $e.ts
  if ($e.level) { $r.Level = $e.level }
  switch ($e.event) {
    'implement' {
      $r.Runs++; $r.Seconds += [int]$e.seconds
      if ([int]$e.pkg_tokens -gt $r.PkgTokens) { $r.PkgTokens = [int]$e.pkg_tokens }
      if ([int]$e.peak_tokens -gt $r.Peak) { $r.Peak = [int]$e.peak_tokens }
      if ([int]$e.context -gt 0) { $r.Context = [int]$e.context }
    }
    'context' {
      if ([int]$e.peak_tokens -gt $r.Peak) { $r.Peak = [int]$e.peak_tokens }
      if (-not $r.Context) { $r.Context = [int]$e.context }
    }
    'too-big' { $r.TooBig++ }
    'pack-review' { $r.Lines = [int]$e.lines; $r.Files = [int]$e.files; $r.Scope = [int]$e.scope_violations }
    # One verdict per reviewed code state; a later event for the same state replaces the earlier one
    'review' { $r.Reviews[[string]$e.reviewed_tree] = $e }
    'ship' { $r.Shipped = $true }
  }
}
$rows = @()
foreach ($r in $byTask.Values) {
  $verdicts = @($r.Reviews.Values | Sort-Object ts)
  $first = ''; if ($verdicts.Count) { $first = $verdicts[0].verdict }
  $issues = 0
  foreach ($v in $verdicts) { if ($v.verdict -ne 'ACCEPT') { $issues += [int]$v.issues } }
  $share = -1.0
  if ($r.Peak -gt 0 -and $r.Context -gt 0) { $share = $r.Peak / $r.Context }
  $rows += [pscustomobject]@{ Feature = $r.Feature; Task = $r.Task; Level = $r.Level; Runs = $r.Runs
    Rounds = $verdicts.Count; First = $first; Issues = $issues; Minutes = [Math]::Round($r.Seconds / 60.0, 1)
    PkgTokens = $r.PkgTokens; Peak = $r.Peak; PeakShare = $share; Context = $r.Context; TooBig = $r.TooBig
    Lines = $r.Lines; Files = $r.Files; Scope = $r.Scope; Shipped = $r.Shipped; Last = $r.Last }
}

function Format-Peak($row) {
  if ($row.Peak -le 0) { return '?' }
  return ('{0}k ({1})' -f [Math]::Round($row.Peak / 1000.0, 1), (Format-Pct $row.PeakShare))
}

Write-Output "Last $Last tasks"
$fmt = '{0,-14} {1,-9} {2,-5} {3,4} {4,6} {5,-8} {6,6} {7,7} {8,7} {9,-12} {10,5} {11,4} {12,-4}'
Write-Output ($fmt -f 'FEATURE', 'TASK', 'LEVEL', 'RUNS', 'ROUNDS', 'FIRST', 'ISSUES', 'MIN', 'PKG', 'PEAK', 'LINES', 'FILES', 'SHIP')
foreach ($x in ($rows | Sort-Object Last | Select-Object -Last $Last)) {
  $first = $x.First; if (-not $first) { $first = '-' }
  if ($x.TooBig) { $first = "$first/BIG" }
  $ship = 'no'; if ($x.Shipped) { $ship = 'yes' }
  Write-Output ($fmt -f $x.Feature, $x.Task, $x.Level, $x.Runs, $x.Rounds, $first, $x.Issues, $x.Minutes, $x.PkgTokens, (Format-Peak $x), $x.Lines, $x.Files, $ship)
}

# --- per level ---------------------------------------------------------------------------------
Write-Output ''
Write-Output "Per level (last $MetricsWindow reviewed tasks of each level; context budget $(Format-Pct $ContextBudget), package budget $(Format-Pct $PackageBudget))"
$lfmt = '{0,-6} {1,6} {2,11} {3,9} {4,10} {5,10} {6,8} {7,8}'
Write-Output ($lfmt -f 'LEVEL', 'TASKS', '1ST ACCEPT', 'AVG RUNS', 'AVG ISSUES', 'MAX PEAK', 'OVER CTX', 'TOO BIG')
$stats = @{}
foreach ($g in ($rows | Where-Object { $_.Level } | Group-Object Level | Sort-Object { Get-LevelIndex $_.Name })) {
  $all = @($g.Group | Sort-Object Last)
  $win = @($all | Where-Object { $_.Rounds -gt 0 } | Select-Object -Last $MetricsWindow)
  $n = $win.Count
  $acc = 0.0; $runs = 0.0; $iss = 0.0
  if ($n) {
    $acc = @($win | Where-Object { $_.First -eq 'ACCEPT' }).Count / $n
    $runs = ($win | Measure-Object Runs -Average).Average
    $iss = ($win | Measure-Object Issues -Average).Average
  }
  $known = @($win | Where-Object { $_.PeakShare -ge 0 })
  $maxShare = -1.0; if ($known.Count) { $maxShare = ($known | Measure-Object PeakShare -Maximum).Maximum }
  $over = @($known | Where-Object { $_.PeakShare -gt $ContextBudget }).Count
  $big = (@($all | Select-Object -Last $MetricsWindow) | Measure-Object TooBig -Sum).Sum
  $stats[$g.Name] = @{ N = $n; Accept = $acc; Over = $over; Known = $known.Count; Big = $big }
  $ms = '?'; if ($maxShare -ge 0) { $ms = Format-Pct $maxShare }
  Write-Output ($lfmt -f $g.Name, $n, (Format-Pct $acc), ('{0:N1}' -f $runs), ('{0:N1}' -f $iss), $ms, $over, $big)
}

# --- per feature (A/B) -------------------------------------------------------------------------
if ($features.Count) {
  Write-Output ''
  Write-Output 'Per feature (A/B: compare totals, not single tasks)'
  $ffmt = '{0,-14} {1,-7} {2,6} {3,8} {4,5} {5,7} {6,7} {7,9} {8,7} {9,13}'
  Write-Output ($ffmt -f 'FEATURE', 'LEVELS', 'TASKS', 'SHIPPED', 'RUNS', 'ROUNDS', 'ISSUES', 'IMPL MIN', 'LINES', 'MIN/100 LINES')
  foreach ($g in ($rows | Group-Object Feature | Sort-Object Name)) {
    $t = @($g.Group)
    $lv = (@($t | ForEach-Object { $_.Level } | Where-Object { $_ } | Sort-Object -Unique) -join ',')
    $min = ($t | Measure-Object Minutes -Sum).Sum
    $ln = ($t | Measure-Object Lines -Sum).Sum
    $per = '-'; if ($ln -gt 0) { $per = '{0:N1}' -f ($min * 100.0 / $ln) }
    Write-Output ($ffmt -f $g.Name, $lv, $t.Count, @($t | Where-Object { $_.Shipped }).Count, ($t | Measure-Object Runs -Sum).Sum,
      ($t | Measure-Object Rounds -Sum).Sum, ($t | Measure-Object Issues -Sum).Sum, $min, $ln, $per)
  }
}

# --- recommendation for the current level ---------------------------------------------------------
Write-Output ''
if (-not $SizeLevel) { Write-Output 'Set $SizeLevel in .ai/config.ps1 (S, M or L) to get a promote / step-back recommendation.'; exit 0 }
$i = Get-LevelIndex $SizeLevel
$cur = $stats[$SizeLevel]
$lower = ''; if ($i -gt 0) { $lower = @($SizeLevels)[$i - 1].Name }
$higher = ''; if ($i -lt @($SizeLevels).Count - 1) { $higher = @($SizeLevels)[$i + 1].Name }
$hasTests = @($CheckCmds | Where-Object { $_ -match '(?i)test' }).Count -gt 0
$rec = ''
if (-not $cur -or $cur.N -eq 0) {
  $rec = "STAY at ${SizeLevel}: no reviewed tasks at this level yet."
} elseif ($cur.N -ge 5 -and $cur.Accept -lt $DemoteAccept) {
  $rec = "STEP BACK: first-pass ACCEPT at $SizeLevel is $(Format-Pct $cur.Accept) (< $(Format-Pct $DemoteAccept))."
} elseif ($cur.Over -ge 2) {
  $rec = "STEP BACK: $($cur.Over) of the last $($cur.N) tasks at $SizeLevel used more than $(Format-Pct $ContextBudget) of the context."
} elseif ($cur.Big -ge 2) {
  $rec = "STAY at ${SizeLevel}: $($cur.Big) tasks were refused as too big. Ask the Planner for smaller tasks before moving up."
} elseif (-not $higher) {
  $rec = "STAY at ${SizeLevel}: it is the largest level."
} elseif ($cur.N -lt $PromoteMinTasks) {
  $rec = "STAY at ${SizeLevel}: $($cur.N) of $PromoteMinTasks reviewed tasks so far (first-pass ACCEPT $(Format-Pct $cur.Accept))."
} elseif ($cur.Accept -lt $PromoteAccept) {
  $rec = "STAY at ${SizeLevel}: first-pass ACCEPT $(Format-Pct $cur.Accept), needs $(Format-Pct $PromoteAccept) to move up."
} elseif (-not $hasTests) {
  $rec = "STAY at ${SizeLevel}: no test command in `$CheckCmds. Larger tasks need real tests as the gate."
} else {
  $rec = "PROMOTE: set `$SizeLevel = '$higher' in .ai/config.ps1 (first-pass ACCEPT $(Format-Pct $cur.Accept) over $($cur.N) tasks)."
  if ($cur.Known -lt $cur.N) { $rec += " Peak context is unknown for $($cur.N - $cur.Known) of them; check the llama-server log first, or set MetricsUrl." }
}
if ($rec -like 'STEP BACK*') {
  if ($lower) { $rec += " Set `$SizeLevel = '$lower' in .ai/config.ps1." } else { $rec += ' Already at the smallest level: make tasks smaller than the limits, or try another model.' }
}
Write-Output "Current level ${SizeLevel}: $rec"
exit 0
