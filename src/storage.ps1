$ErrorActionPreference = 'Stop'
$WarningPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

function Test-UsbDisk($disk) {
    return "$($disk.BusType)" -eq 'USB' -and
        -not ($disk.IsBoot -or $disk.IsSystem -or $disk.BootFromDisk -or
              $disk.IsReadOnly -or $disk.IsOffline -or $disk.IsClustered) -and
        $disk.Size -gt 0 -and $disk.Path -and $disk.UniqueId
}

function Get-Target($expected) {
    $matching = @(Get-Disk | Where-Object {
        $_.Path -eq $expected.path -and $_.UniqueId -eq $expected.id -and
        "$($_.SerialNumber)" -eq $expected.serial -and $_.Size -eq $expected.bytes -and
        $_.LogicalSectorSize -eq $expected.sector
    })
    if ($matching.Count -ne 1 -or -not (Test-UsbDisk $matching[0])) {
        throw 'The confirmed USB device is unavailable or has changed.'
    }
    return $matching[0]
}

function Get-Parts($disk) {
    if ("$($disk.PartitionStyle)" -ne 'RAW' -and $disk.NumberOfPartitions -gt 0) {
        Get-Partition -Disk $disk | Sort-Object Offset
    }
}

function Get-PartitionToken($part) {
    return "$($part.PartitionNumber):$($part.Offset):$($part.Size):$($part.Guid):$($part.GptType):$($part.MbrType)"
}

function Get-LayoutToken($disk, $parts) {
    return "$($disk.PartitionStyle):$($disk.Signature):$($disk.Guid):" +
        (($parts | ForEach-Object { Get-PartitionToken $_ }) -join ';')
}

function Test-DataPartition($disk, $part) {
    if ($part.IsBoot -or $part.IsSystem -or $part.IsHidden -or $part.IsOffline -or $part.IsReadOnly) {
        return $false
    }
    if ("$($disk.PartitionStyle)" -eq 'GPT') {
        return "$($part.GptType)".Trim('{}') -eq 'ebd0a0a2-b9e5-4433-87c0-68b6b72699c7'
    }
    return "$($disk.PartitionStyle)" -eq 'MBR' -and
        ([int]$part.MbrType -in @(1, 4, 6, 7, 11, 12, 14))
}

function Get-VolumePath($part) {
    $pattern = '^\\\\\?\\Volume\{[0-9a-f-]{36}\}\\$'
    $volume = @(Get-Volume -Partition $part -ErrorAction SilentlyContinue)
    $paths = @($volume | ForEach-Object { $_.Path }) + @($part.AccessPaths)
    return $paths | Where-Object { $_ -match $pattern } | Select-Object -First 1
}

function Get-ConfirmedPartition($disk, $parts, $expected) {
    $match = @($parts | Where-Object { (Get-PartitionToken $_) -ceq $expected.token })
    if ($match.Count -ne 1 -or -not (Test-DataPartition $disk $match[0])) {
        throw 'The confirmed data partition is unavailable or has changed.'
    }
    return $match[0]
}

function Export-Disk($disk) {
    $parts = @(Get-Parts $disk)
    return [ordered]@{
        path = [string]$disk.Path
        id = [string]$disk.UniqueId
        serial = [string]$disk.SerialNumber
        model = [string]$disk.FriendlyName
        number = [uint32]$disk.Number
        bytes = [uint64]$disk.Size
        sector = [uint32]$disk.LogicalSectorSize
        style = [string]$disk.PartitionStyle
        layout = Get-LayoutToken $disk $parts
        partitions = @($parts | ForEach-Object {
            $part = $_
            $data = Test-DataPartition $disk $part
            $volume = if ($data) { Get-Volume -Partition $part -ErrorAction SilentlyContinue }
            $letter = "$($part.DriveLetter)"
            [ordered]@{
                token = Get-PartitionToken $part
                number = [uint32]$part.PartitionNumber
                offset = [uint64]$part.Offset
                bytes = [uint64]$part.Size
                letter = if ($letter -match '^[A-Z]$') { $letter } else { '' }
                fs = [string]$volume.FileSystem
                label = [string]$volume.FileSystemLabel
                data = $data
            }
        })
    }
}

function Initialize-Layout($request, $disk, $parts) {
    if ($request.style -notin @('MBR', 'GPT') -or -not $request.rows.Count -or
        ($request.style -eq 'MBR' -and $request.rows.Count -gt 4)) {
        throw 'Invalid partition layout.'
    }
    if (@($parts | Where-Object { $_.IsBoot -or $_.IsSystem }).Count -ne 0) {
        throw 'The disk contains a system or boot partition.'
    }
    if ($parts.Count -gt 0) {
        Clear-Disk -InputObject $disk -RemoveData -RemoveOEM -Confirm:$false
        $disk = Get-Target $request.disk
    }
    if (@(Get-Parts $disk).Count -gt 0) {
        throw 'Windows did not clear all partitions from the confirmed USB.'
    }
    # Some removable disks remain initialized as MBR after Clear-Disk.
    if ("$($disk.PartitionStyle)" -eq 'RAW') {
        Initialize-Disk -InputObject $disk -PartitionStyle $request.style -Confirm:$false
    } elseif ("$($disk.PartitionStyle)" -ne $request.style) {
        Set-Disk -InputObject $disk -PartitionStyle $request.style
    }

    $created = @()
    foreach ($row in $request.rows) {
        $disk = Get-Target $request.disk
        if ("$($disk.PartitionStyle)" -ne $request.style) {
            throw 'The USB partition table changed during rebuilding.'
        }
        $argsForNew = @{ InputObject = $disk; Alignment = 1MB }
        if ($null -eq $row.bytes) {
            $argsForNew.UseMaximumSize = $true
        } else {
            $argsForNew.Size = [uint64]$row.bytes
        }
        if ($request.style -eq 'MBR') {
            $argsForNew.MbrType = if ($row.fs -eq 'FAT32') { 'FAT32' } else { 'IFS' }
        }
        $part = New-Partition @argsForNew
        if ($null -eq $part -or -not (Test-DataPartition $disk $part)) {
            throw 'Windows did not return a usable data partition.'
        }
        $created += Get-PartitionToken $part
        try {
            Add-PartitionAccessPath -InputObject $part -AssignDriveLetter
        } catch {
            # A data partition remains valid if all drive letters are in use.
        }
    }
    $current = Export-Disk (Get-Target $request.disk)
    $actual = @($current.partitions | Where-Object data | ForEach-Object { $_.token })
    if ($actual.Count -ne $created.Count -or ($actual -join ';') -cne ($created -join ';')) {
        throw 'The partition table differs from the confirmed layout.'
    }
    return $current
}

function Invoke-StorageRequest($request) {
    if ($request.action -eq 'list') {
        return @(Get-Disk | Where-Object { Test-UsbDisk $_ } | ForEach-Object { Export-Disk $_ })
    }

    $disk = Get-Target $request.disk
    $parts = @(Get-Parts $disk)
    if ((Get-LayoutToken $disk $parts) -cne $request.disk.layout) {
        throw 'The partition table changed after confirmation. Refresh and select the target again.'
    }

    if ($request.action -eq 'rebuild') {
        return Initialize-Layout $request $disk $parts
    }

    $part = Get-ConfirmedPartition $disk $parts $request.partition
    if ($request.action -eq 'open-fat32') {
        $path = Get-VolumePath $part
        if (-not $path) { throw 'Windows has not assigned a volume path to this partition.' }
        return [ordered]@{ path = $path; number = [uint32]$disk.Number }
    }
    if ($request.action -eq 'format') {
        if ($request.fs -notin @('exFAT', 'NTFS')) { throw 'Invalid Windows filesystem.' }
        $options = @{ Partition = $part; FileSystem = $request.fs; Confirm = $false }
        if ($request.label) { $options.NewFileSystemLabel = [string]$request.label }
        $formatted = Format-Volume @options
        if ("$($formatted.FileSystem)" -ne $request.fs) {
            throw 'Windows did not report the expected filesystem after formatting.'
        }
    } elseif ($request.action -ne 'finish-fat32') {
        throw 'Unknown storage action.'
    }

    if ("$($disk.PartitionStyle)" -eq 'MBR' -and [int]$part.MbrType -ne [int]$request.mbr_type) {
        $disk = Get-Target $request.disk
        $same = @(Get-Parts $disk | Where-Object {
            $_.PartitionNumber -eq $part.PartitionNumber -and $_.Offset -eq $part.Offset -and $_.Size -eq $part.Size
        })
        if ($same.Count -ne 1 -or -not (Test-DataPartition $disk $same[0])) {
            throw 'Cannot update the MBR type because the partition changed.'
        }
        if ([int]$same[0].MbrType -ne [int]$request.mbr_type) {
            Set-Partition -InputObject $same[0] -MbrType ([uint16]$request.mbr_type) -Confirm:$false
        }
    }
    return Export-Disk (Get-Target $request.disk)
}

# One request per input line, answered on one output line. The process stays open between
# requests so Windows PowerShell and the Storage cmdlets load only once; it ends when stdin closes.
$Marker = '@@usb-formatter@@ '
$setupError = $null
try {
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    $env:PSModulePath = Join-Path $PSHOME 'Modules'
    # Load only the Storage cmdlets this script uses; the whole module costs most of the start-up time.
    $storage = Join-Path $PSHOME 'Modules\Storage'
    Update-TypeData -AppendPath (Join-Path $storage 'Storage.types.ps1xml')
    foreach ($nested in 'Disk', 'Partition', 'Volume') {
        Import-Module (Join-Path $storage "$nested.cdxml")
    }
} catch {
    $setupError = $_.Exception.Message
}

while ($null -ne ($line = [Console]::ReadLine())) {
    try {
        if ($setupError) { throw $setupError }
        $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($line))
        $request = ConvertFrom-Json -InputObject $json
        $result = if ($request.action -eq 'list') {
            ,@(Invoke-StorageRequest $request)
        } else {
            Invoke-StorageRequest $request
        }
        $reply = [ordered]@{ ok = $true; result = $result }
    } catch {
        $reply = [ordered]@{ ok = $false; error = $_.Exception.Message }
    }
    [Console]::WriteLine($Marker + (ConvertTo-Json -InputObject $reply -Compress -Depth 9))
}
