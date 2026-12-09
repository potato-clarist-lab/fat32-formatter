$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $PSScriptRoot '../src/storage.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors -join [Environment]::NewLine) }
foreach ($definition in $ast.EndBlock.Statements) {
    if ($definition -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($definition.Extent.Text))
    }
}

$macro = [pscustomobject]@{
    BusType = 'USB'; Path = 'usb#physical'; UniqueId = 'device-123'; SerialNumber = 'serial-9'
    Size = 64GB; LogicalSectorSize = 512; PartitionStyle = 'MBR'; NumberOfPartitions = 2
    Number = 5; Signature = 123456; FriendlyName = 'Mock USB'
}
$a = [pscustomobject]@{ PartitionNumber = 1; Offset = 1MB; Size = 12GB; MbrType = 7; DriveLetter = 'W' }
$b = [pscustomobject]@{ PartitionNumber = 2; Offset = 13GB; Size = 38GB; MbrType = 12; DriveLetter = 'X' }
$script:mockParts = @($a, $b)
$script:writes = [Collections.Generic.List[string]]::new()
$script:styleAfterClear = 'RAW'

function Get-Disk { $macro }
function Get-Partition($Disk) {
    if ($Disk.Path -ne $macro.Path) { throw 'Unexpected disk identity' }
    $script:mockParts
}
function Get-Volume {
    [CmdletBinding()] param($Partition)
    [pscustomobject]@{ FileSystem = 'RAW'; FileSystemLabel = ''; Path = '\\?\Volume{9b534a3a-ebf0-11e9-9c64-806e6f6e6963}\' }
}
function Clear-Disk {
    [CmdletBinding(SupportsShouldProcess)] param($InputObject, [switch]$RemoveData, [switch]$RemoveOEM)
    $script:writes.Add('clear')
    $InputObject.PartitionStyle = $script:styleAfterClear
    $InputObject.NumberOfPartitions = 0
    $script:mockParts = @()
}
function Initialize-Disk {
    [CmdletBinding(SupportsShouldProcess)] param($InputObject, $PartitionStyle)
    $script:writes.Add("init:$PartitionStyle")
    $InputObject.PartitionStyle = $PartitionStyle
}
function Set-Disk {
    [CmdletBinding()] param($InputObject, $PartitionStyle)
    $script:writes.Add("set-style:$PartitionStyle")
    $InputObject.PartitionStyle = $PartitionStyle
}
function New-Partition {
    [CmdletBinding()] param($InputObject, $Alignment, $Size, [switch]$UseMaximumSize, $MbrType)
    $kind = if ($MbrType -eq 'FAT32') { 12 } else { 7 }
    $number = $script:mockParts.Count + 1
    $script:writes.Add("new:${number}:$MbrType")
    $part = [pscustomobject]@{
        PartitionNumber = $number; Offset = $number * 20GB; Size = $Size; MbrType = $kind
        GptType = if ($InputObject.PartitionStyle -eq 'GPT') { '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}' } else { '' }
    }
    $script:mockParts += $part
    $InputObject.NumberOfPartitions = $number
    $part
}
function Add-PartitionAccessPath($InputObject, [switch]$AssignDriveLetter) {}
function Format-Volume {
    [CmdletBinding(SupportsShouldProcess)] param($Partition, $FileSystem, $NewFileSystemLabel)
    $script:writes.Add("format:$($Partition.PartitionNumber):$FileSystem")
    [pscustomobject]@{ FileSystem = $FileSystem }
}
function Set-Partition {
    [CmdletBinding(SupportsShouldProcess)] param($InputObject, $MbrType)
    $script:writes.Add("type:$($InputObject.PartitionNumber):$MbrType")
    $InputObject.MbrType = $MbrType
}

function Assert-Throws($action, $pattern) {
    try { & $action | Out-Null } catch {
        if ($_.Exception.Message -like $pattern) { return }
        throw
    }
    throw "Expected failure: $pattern"
}

$disk = @(Invoke-StorageRequest @{ action = 'list' })[0]
if ($disk.partitions.Count -ne 2 -or $disk.partitions[1].letter -ne 'X') { throw 'Bad inventory' }
$rebuild = @{ action = 'rebuild'; disk = $disk; style = 'MBR'; rows = @(
    @{ bytes = 8GB; fs = 'FAT32' },
    @{ bytes = 4GB; fs = 'NTFS' }
) }
$format = @{ action = 'format'; disk = $disk; partition = $disk.partitions[1]; fs = 'exFAT'; mbr_type = 7 }
$macro.BusType = 'SATA'
Assert-Throws { Invoke-StorageRequest $rebuild } '*device*changed*'
$macro.BusType = 'USB'
$macro.SerialNumber = 'replacement'
Assert-Throws { Invoke-StorageRequest $rebuild } '*device*changed*'
$macro.SerialNumber = 'serial-9'
$a.Size++
Assert-Throws { Invoke-StorageRequest $rebuild } '*table changed*'
$a.Size--
$b | Add-Member -NotePropertyName IsSystem -NotePropertyValue $true
Assert-Throws { Invoke-StorageRequest $rebuild } '*system or boot partition*'
Assert-Throws { Invoke-StorageRequest $format } '*partition*changed*'
$b.IsSystem = $false
if ($script:writes.Count) { throw 'Guarded failures must not write' }

$script:writes.Clear()
$result = Invoke-StorageRequest $format
if (($script:writes -join ',') -ne 'format:2:exFAT,type:2:7' -or $result.partitions[0].token -ne $disk.partitions[0].token) {
    throw 'Existing partition mode touched the wrong target'
}

$script:writes.Clear()
$rebuild.disk = $result
$created = Invoke-StorageRequest $rebuild
if (($script:writes -join ',') -ne 'clear,init:MBR,new:1:FAT32,new:2:IFS' -or $created.partitions.Count -ne 2) {
    throw 'Rebuild did not produce the expected sequence'
}

$script:writes.Clear()
$script:styleAfterClear = 'MBR'
$rebuild.disk = $created
$reused = Invoke-StorageRequest $rebuild
if (($script:writes -join ',') -ne 'clear,new:1:FAT32,new:2:IFS') {
    throw 'Removable MBR disk was initialized again after clearing'
}
$script:writes.Clear()
$rebuild.disk = $reused
$rebuild.style = 'GPT'
$converted = Invoke-StorageRequest $rebuild
if (($script:writes -join ',') -ne 'clear,set-style:GPT,new:1:,new:2:' -or $converted.style -ne 'GPT') {
    throw 'Could not convert the cleared removable disk to GPT'
}
[Console]::WriteLine('Storage contract simulation passed.')
