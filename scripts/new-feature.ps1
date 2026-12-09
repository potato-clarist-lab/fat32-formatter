# Usage: .\ai new-feature F001 short-slug
param([string]$Id, [string]$Slug)
. "$PSScriptRoot/_lib.ps1"
if (-not $Id -or -not $Slug) { Fail 'usage: .\ai new-feature <F001> <slug>' }
$dir = "work/features/$Id-$Slug"
if (Test-Rel $dir) { Fail "$dir already exists" }
# .gitkeep: git does not track empty folders, so without it reports/ and reviews/ vanish on a branch switch
foreach ($s in 'tasks', 'reports', 'reviews') {
  New-Item -ItemType Directory -Force -Path (P "$dir/$s") | Out-Null
  Write-Text "$dir/$s/.gitkeep" ''
}
foreach ($n in 'spec.md', 'tasks.md') {
  Write-Text "$dir/$n" ((Read-Text ".ai/templates/$n").Replace('F000', $Id).Replace('<title>', $Slug))
}
Write-Output "created $dir"
exit 0
