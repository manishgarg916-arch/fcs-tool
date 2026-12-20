# Friends Computer Solutions - Safe PowerShell Diagnostic & Booster (PS 5.1+ Compatible)
# Usage (1-line): irm "https://raw.githubusercontent.com/manishgarg916-arch/fcs-tool/main/fcs.ps1?t=$(Get-Random)" | iex
# Optional switches when run locally: .\fcs.ps1 [-SkipBoost] [-DeepRamTrim]
param(
    [switch]$SkipBoost,
    [switch]$DeepRamTrim
)

$ErrorActionPreference = "Continue"
$Company  = "Friends Computer Solutions"
$Tagline  = "Complete IT Hardware Sales, Repair & Certified Refurbishment"
$Address  = "G-5/20, Sector-16, Rohini, Delhi-110089"
$Website  = "fcsolutions.in"
$ToolVer  = "2.0"

# -------------------------
# Helper Functions
# -------------------------
function HtmlEncode {
    param([object]$Value)
    if ($null -eq $Value) { return "" }
    return [System.Net.WebUtility]::HtmlEncode([string]$Value)
}

function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($id)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -le 0) { return "N/A" }
    if ($Bytes -ge 1TB) { return ("{0:N2} TB" -f ($Bytes / 1TB)) }
    if ($Bytes -ge 1GB) { return ("{0:N1} GB" -f ($Bytes / 1GB)) }
    return ("{0:N0} MB" -f ($Bytes / 1MB))
}

function Normalize-Key {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return "" }
    return (($Text.ToUpperInvariant()) -replace '[^A-Z0-9]', '')
}

function Get-SafeSerialForFile {
    param([string]$Serial, [string]$Fallback)
    $clean = ($Serial -replace '[^a-zA-Z0-9]', '')
    $bad = @(
        '', '0', '00000000', 'NONE', 'NA', 'UNKNOWN', 'DEFAULTSTRING',
        'TOBEFILLEDBYOEM', 'SYSTEMSERIALNUMBER', 'CHASSISSERIALNUMBER',
        'INVALID', 'NOTSPECIFIED', 'NOTAPPLICABLE', '123456789'
    )
    if ($bad -contains $clean.ToUpperInvariant() -or $clean.Length -lt 3) {
        $fb = ($Fallback -replace '[^a-zA-Z0-9]', '')
        if ([string]::IsNullOrWhiteSpace($fb)) { return "UNKNOWN" }
        return $fb
    }
    return $clean
}

function Get-SafeDesktopPath {
    try {
        $desk = [Environment]::GetFolderPath('Desktop')
        if (-not [string]::IsNullOrWhiteSpace($desk) -and (Test-Path -LiteralPath $desk)) {
            return $desk
        }
    } catch {}
    $fallback = Join-Path $env:USERPROFILE "Desktop"
    if (-not (Test-Path -LiteralPath $fallback)) {
        try { New-Item -ItemType Directory -Path $fallback -Force | Out-Null } catch {}
    }
    return $fallback
}

function Get-SmartRawUInt32 {
    param([byte[]]$Data, [int]$Offset)
    return [uint64]$Data[$Offset + 5] +
           ([uint64]$Data[$Offset + 6] -shl 8) +
           ([uint64]$Data[$Offset + 7] -shl 16) +
           ([uint64]$Data[$Offset + 8] -shl 24)
}

function Test-SizesClose {
    param([double]$SizeA, [double]$SizeB)
    if ($SizeA -le 0 -or $SizeB -le 0) { return $true }
    $max = [math]::Max($SizeA, $SizeB)
    return ([math]::Abs($SizeA - $SizeB) / $max) -le 0.05
}

function Get-BadgeHtml {
    param([string]$Level, [string]$Text)
    $cls = switch ($Level) {
        "CRIT"  { "badge-crit" }
        "WARN"  { "badge-warn" }
        "GOOD"  { "badge-good" }
        "BASIC" { "badge-basic" }
        default { "badge-muted" }
    }
    return "<span class='badge $cls'>$(HtmlEncode $Text)</span>"
}

function Get-DeviceExclusionReason {
    param([hashtable]$Disk)

    $allBus = @($Disk.BusTypes | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.ToUpperInvariant() } | Select-Object -Unique)
    $iface  = ([string]$Disk.InterfaceType).ToUpperInvariant()
    $mType  = ([string]$Disk.WmiMediaType).ToUpperInvariant()
    $pnp    = ([string]$Disk.PNPDeviceID).ToUpperInvariant()
    $name   = ([string]$Disk.FriendlyName).ToUpperInvariant()

    # Always exclude USB / SD / MMC / Virtual buses
    foreach ($b in $allBus) {
        if ($b -in @('USB', 'SD', 'MMC', 'FILE BACKED VIRTUAL', 'VIRTUAL')) {
            return "External/Virtual bus ($b)"
        }
    }
    if ($iface -eq 'USB') {
        return "USB interface"
    }
    if ($pnp -match '^(USBSTOR\\|USB\\|SD\\|UMB\\|SCSI\\DISK&VEN_MSFT&PROD_VIRTUAL)' -or $pnp -match 'USB_DEVICE|&USB\\') {
        return "Removable/Virtual PNP device"
    }
    if ($mType -match 'REMOVABLE|EXTERNAL HARD DISK') {
        return "Removable/External media"
    }
    if ($name -match '\b(MSFT VIRTUAL|VIRTUAL DISK|VIRTUAL HD|CARD READER|MASS STORAGE|USB FLASH|FLASH DRIVE|PENDRIVE|THUMB DRIVE)\b') {
        return "Virtual/Removable drive name"
    }

    # If bus is strictly Unknown (no known internal bus), double-check name/PNP hints
    $hasInternalBus = $false
    foreach ($b in $allBus) {
        if ($b -in @('NVME', 'SATA', 'SAS', 'RAID', 'ATA', 'IDE', 'ATAPI', 'PCIE', 'FIBRE CHANNEL', 'STORAGE SPACES')) {
            $hasInternalBus = $true
        }
    }
    if (-not $hasInternalBus) {
        if ($name -match 'USB|SDXC|SDHC|MICROSD|SANDISK|TRANSCEND|CRUZER|KINGSTON DATATRAVELER') {
            return "Likely USB/SD removable device (Unknown bus)"
        }
    }

    # Note: Storage Spaces virtualized pool disks without physical backing
    if ($allBus -contains 'SPACES' -and $name -match 'STORAGE SPACE') {
        return "Storage Spaces virtual disk"
    }

    return $null
}

function Get-SafeStartupStatus {
    param([string]$ApprovedPath, [string]$Name)
    try {
        if (-not (Test-Path -LiteralPath $ApprovedPath)) { return "Enabled" }
        $prop = Get-ItemProperty -Path $ApprovedPath -Name $Name -ErrorAction Stop
        $bytes = $prop.$Name
        if ($bytes -is [byte[]] -and $bytes.Length -ge 1) {
            # Windows StartupApproved: even (0x02/0x06) = Enabled, odd (0x03/0x01/0x07) = Disabled
            if (($bytes[0] -band 1) -eq 1) {
                return "Disabled"
            }
        }
    } catch {}
    return "Enabled"
}

function Invoke-SafeTempClean {
    param(
        [string]$Path,
        [datetime]$Cutoff,
        [ref]$CleanedBytes,
        [ref]$RemovedFiles,
        [ref]$SkippedFiles
    )
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) { return }

    try {
        $rootInfo = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($rootInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return }
    } catch { return }

    $dirs = New-Object System.Collections.Generic.Queue[string]
    $visited = New-Object System.Collections.Generic.List[string]
    $dirs.Enqueue($Path)

    while ($dirs.Count -gt 0) {
        $current = $dirs.Dequeue()
        $visited.Add($current)

        $children = @()
        try {
            $children = Get-ChildItem -LiteralPath $current -Force -ErrorAction SilentlyContinue
        } catch { continue }

        foreach ($entry in $children) {
            try {
                if ($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
                if ($entry.PSIsContainer) {
                    $dirs.Enqueue($entry.FullName)
                } else {
                    if ($entry.LastWriteTime -lt $Cutoff) {
                        $len = [int64]$entry.Length
                        try {
                            Remove-Item -LiteralPath $entry.FullName -Force -ErrorAction Stop
                            if (-not [System.IO.File]::Exists($entry.FullName)) {
                                $CleanedBytes.Value += $len
                                $RemovedFiles.Value += 1
                            } else {
                                $SkippedFiles.Value += 1
                            }
                        } catch {
                            $SkippedFiles.Value += 1
                        }
                    }
                }
            } catch {
                $SkippedFiles.Value += 1
            }
        }
    }

    # Remove empty stale subdirectories deepest-first (never touch root temp folder itself)
    for ($i = $visited.Count - 1; $i -ge 1; $i--) {
        $dPath = $visited[$i]
        try {
            $di = New-Object System.IO.DirectoryInfo($dPath)
            if ($di.Exists -and $di.LastWriteTime -lt $Cutoff) {
                $hasEntries = $di.EnumerateFileSystemInfos() | Select-Object -First 1
                if ($null -eq $hasEntries) {
                    Remove-Item -LiteralPath $dPath -Force -ErrorAction SilentlyContinue
                }
            }
        } catch {}
    }
}

# -------------------------
# Start Banner
# -------------------------
$isAdmin = Test-IsAdmin

Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "   $($Company.ToUpper())" -ForegroundColor White
Write-Host "   Diagnostic + SSD-Safe Booster v$ToolVer" -ForegroundColor Gray
Write-Host "=====================================================" -ForegroundColor Cyan
if (-not $isAdmin) {
    Write-Host "[!] NOTE: Running WITHOUT Administrator rights." -ForegroundColor Yellow
    Write-Host "    Deep SMART/Wear, C:\Windows\Temp, HKLM & Services need Admin." -ForegroundColor Yellow
}

# -------------------------
# 1. SYSTEM SPECS & BATTERY
# -------------------------
Write-Host "`n[1/4] Scanning System Specs, Battery & All Internal Storage..." -ForegroundColor Yellow

$cs   = $null; $bios = $null; $os = $null; $bb = $null; $cpus = @(); $gpus = @(); $ramModules = @()
try { $cs   = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop } catch {}
try { $bios = Get-CimInstance Win32_BIOS -ErrorAction Stop } catch {}
try { $os   = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop } catch {}
try { $bb   = Get-CimInstance Win32_BaseBoard -ErrorAction Stop } catch {}
try { $cpus = @(Get-CimInstance Win32_Processor -ErrorAction Stop) } catch {}
try { $gpus = @(Get-CimInstance Win32_VideoController -ErrorAction Stop) } catch {}
try { $ramModules = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop) } catch {}

$cpuName = "N/A"
if ($cpus.Count -gt 0) {
    $c0 = $cpus[0]
    $cores = ($cpus | Measure-Object -Property NumberOfCores -Sum).Sum
    $threads = ($cpus | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
    $cpuName = "$($c0.Name.Trim()) ($cores C / $threads T)"
    if ($cpus.Count -gt 1) { $cpuName = "$($cpus.Count)x $cpuName" }
}

$gpuText = "N/A"
if ($gpus.Count -gt 0) {
    $gpuNames = @($gpus | ForEach-Object { $_.Name } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
    if ($gpuNames.Count -gt 0) { $gpuText = $gpuNames -join " | " }
}

$usableRamGB = 0.0
if ($cs -and $cs.TotalPhysicalMemory) {
    $usableRamGB = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
}
$installedRamBytes = 0
$ramStickParts = @()
foreach ($m in $ramModules) {
    $installedRamBytes += [int64]$m.Capacity
    $capGB = [math]::Round($m.Capacity / 1GB, 0)
    $spd = if ($m.ConfiguredClockSpeed -gt 0) { $m.ConfiguredClockSpeed } elseif ($m.Speed -gt 0) { $m.Speed } else { 0 }
    $memType = switch ([int]$m.SMBIOSMemoryType) {
        20 { "DDR" }
        21 { "DDR2" }
        24 { "DDR3" }
        26 { "DDR4" }
        34 { "DDR5" }
        30 { "LPDDR4" }
        35 { "LPDDR5" }
        default { "" }
    }
    $meta = @()
    if ($memType) { $meta += $memType }
    if ($spd -gt 0) { $meta += "${spd}MHz" }
    if ($meta.Count -gt 0) {
        $ramStickParts += "${capGB}GB ($($meta -join ' '))"
    } else {
        $ramStickParts += "${capGB}GB"
    }
}
$installedRamGB = if ($installedRamBytes -gt 0) { [math]::Round($installedRamBytes / 1GB, 0) } else { [math]::Ceiling($usableRamGB) }
$ramSticksText = if ($ramStickParts.Count -gt 0) { $ramStickParts -join ", " } else { "Details unavailable" }
$ramDisplay = if ($installedRamBytes -gt 0) {
    "$installedRamGB GB Installed ($usableRamGB GB Usable) [$ramSticksText]"
} else {
    "$usableRamGB GB Usable [$ramSticksText]"
}

$uptimeText = "N/A"
if ($os -and $os.LastBootUpTime) {
    $up = (Get-Date) - $os.LastBootUpTime
    $uptimeText = "{0}d {1}h {2}m" -f [math]::Floor($up.TotalDays), $up.Hours, $up.Minutes
}

$powerPlan = "N/A"
try {
    $ppOut = (& powercfg /getactivescheme 2>$null) -join " "
    if ($ppOut -match '\(([^)]+)\)\s*$') { $powerPlan = $Matches[1] }
} catch {}

# Battery Health (InstanceName-matched for multi-battery laptops)
$batteries = @()
try { $batteries = @(Get-CimInstance Win32_Battery -ErrorAction Stop) } catch {}
$batLines = @()
if ($batteries.Count -eq 0) {
    $batText = "Desktop / AC Powered (No battery detected)"
} else {
    $staticList = @(); $fullList = @(); $cycleList = @()
    try { $staticList = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -ErrorAction Stop) } catch {}
    try { $fullList   = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction Stop) } catch {}
    try { $cycleList  = @(Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount -ErrorAction Stop) } catch {}

    for ($bi = 0; $bi -lt $batteries.Count; $bi++) {
        $b = $batteries[$bi]
        $prefix = if ($batteries.Count -gt 1) { "Battery $($bi + 1): " } else { "" }

        $st = $null; $fu = $null; $cy = $null
        if ($fullList.Count -gt $bi)   { $fu = $fullList[$bi] }
        if ($staticList.Count -gt $bi) { $st = $staticList[$bi] }
        if ($fu -and $fu.InstanceName) {
            $matchSt = $staticList | Where-Object { $_.InstanceName -eq $fu.InstanceName } | Select-Object -First 1
            if ($matchSt) { $st = $matchSt }
            $matchCy = $cycleList | Where-Object { $_.InstanceName -eq $fu.InstanceName } | Select-Object -First 1
            if ($matchCy) { $cy = $matchCy }
        } elseif ($cycleList.Count -gt $bi) {
            $cy = $cycleList[$bi]
        }

        $design = if ($st) { [double]$st.DesignedCapacity } else { 0 }
        $full   = if ($fu) { [double]$fu.FullChargedCapacity } else { 0 }
        $cycles = if ($cy -and $cy.CycleCount -gt 0) { ", Cycles: $($cy.CycleCount)" } else { "" }

        if ($design -gt 0 -and $full -gt 0) {
            $pct = [math]::Min(100, [math]::Round(($full / $design) * 100, 1))
            if ($pct -ge 80) { $lbl = "Good" }
            elseif ($pct -ge 60) { $lbl = "Fair (Moderate Wear)" }
            else { $lbl = "Poor (Replace Battery)" }
            $batLines += "${prefix}$pct% - $lbl [$([math]::Round($full,0)) / $([math]::Round($design,0)) mWh$cycles] (Charge: $($b.EstimatedChargeRemaining)%)"
        } else {
            $batLines += "${prefix}Charge: $($b.EstimatedChargeRemaining)% (Wear data unavailable)"
        }
    }
    $batText = $batLines -join " | "
}

# -------------------------
# 2. MULTI-SOURCE INTERNAL STORAGE DIAGNOSTIC
# -------------------------
# Merge Get-PhysicalDisk + Get-Disk + Win32_DiskDrive so NO internal disk is missed
# and NO USB pendrive / SD / card reader / virtual disk slips through.

$physDisks = @()
$osDisks   = @()
$wmiDisks  = @()
try { $physDisks = @(Get-PhysicalDisk -ErrorAction Stop) } catch {}
try { $osDisks   = @(Get-Disk -ErrorAction Stop) } catch {}
try { $wmiDisks  = @(Get-CimInstance Win32_DiskDrive -ErrorAction Stop) } catch {}

# Map DiskNumber -> Volumes (drive letters, free space, health, FS)
$volByDisk = @{}
try {
    $allVols = @(Get-Volume -ErrorAction SilentlyContinue)
    $volByLetter = @{}
    $volByPath = @{}
    foreach ($v in $allVols) {
        if ($v.DriveLetter) { $volByLetter[[string]$v.DriveLetter] = $v }
        if ($v.UniqueId)    { $volByPath[[string]$v.UniqueId] = $v }
    }
    $allParts = @(Get-Partition -ErrorAction SilentlyContinue)
    foreach ($p in $allParts) {
        if ($p.DriveLetter -and $volByLetter.ContainsKey([string]$p.DriveLetter)) {
            $dn = [int]$p.DiskNumber
            if (-not $volByDisk.ContainsKey($dn)) { $volByDisk[$dn] = @() }
            $volByDisk[$dn] += $volByLetter[[string]$p.DriveLetter]
        }
    }
} catch {}

# Build merged disk list
$merged = New-Object System.Collections.Generic.List[hashtable]

function Find-MergedDisk {
    param(
        [System.Collections.Generic.List[hashtable]]$List,
        [Nullable[int]]$DiskNumber,
        [string]$Serial,
        [string]$Model,
        [double]$Size
    )
    $sKey = Normalize-Key $Serial
    $mKey = Normalize-Key $Model
    if ($sKey -match '^(0+|NONE|NA|UNKNOWN|DEFAULT)$' -or $sKey.Length -lt 5) { $sKey = "" }

    foreach ($item in $List) {
        if ($null -ne $DiskNumber -and $null -ne $item.DiskNumber -and $item.DiskNumber -eq $DiskNumber) {
            if (Test-SizesClose -SizeA $item.Size -SizeB $Size) { return $item }
        }
    }
    if ($sKey) {
        foreach ($item in $List) {
            $itemS = Normalize-Key $item.SerialNumber
            if ($itemS -and $itemS -eq $sKey) { return $item }
        }
    }
    if ($mKey -and $Size -gt 0) {
        foreach ($item in $List) {
            $itemM = Normalize-Key $item.FriendlyName
            if ($itemM -and $itemM -eq $mKey -and (Test-SizesClose -SizeA $item.Size -SizeB $Size)) {
                return $item
            }
        }
    }
    return $null
}

# Layer 1: Get-PhysicalDisk
foreach ($pd in $physDisks) {
    $dn = $null
    $parsedNum = 0
    if ($null -ne $pd.DeviceId -and [int]::TryParse([string]$pd.DeviceId, [ref]$parsedNum)) {
        $dn = $parsedNum
    }
    $entry = Find-MergedDisk -List $merged -DiskNumber $dn -Serial $pd.SerialNumber -Model $pd.FriendlyName -Size ([double]$pd.Size)
    if (-not $entry) {
        $entry = @{
            DiskNumber        = $dn
            FriendlyName      = [string]$pd.FriendlyName
            SerialNumber      = ([string]$pd.SerialNumber).Trim()
            Size              = [double]$pd.Size
            BusTypes          = @()
            MediaType         = [string]$pd.MediaType
            SpindleSpeed      = $pd.SpindleSpeed
            InterfaceType     = ""
            WmiMediaType      = ""
            PNPDeviceID       = ""
            HealthStatus      = [string]$pd.HealthStatus
            OperationalStatus = (@($pd.OperationalStatus) -join ", ")
            WmiStatus         = ""
            IsBoot            = $false
            IsSystem          = $false
            PartitionStyle    = ""
            PhysicalDiskObj   = $pd
            DiskObj           = $null
        }
        $merged.Add($entry)
    }
    if ($pd.BusType) { $entry.BusTypes += [string]$pd.BusType }
}

# Layer 2: Get-Disk
foreach ($gd in $osDisks) {
    $dn = [int]$gd.Number
    $entry = Find-MergedDisk -List $merged -DiskNumber $dn -Serial $gd.SerialNumber -Model $gd.FriendlyName -Size ([double]$gd.Size)
    if (-not $entry) {
        $entry = @{
            DiskNumber        = $dn
            FriendlyName      = [string]$gd.FriendlyName
            SerialNumber      = ([string]$gd.SerialNumber).Trim()
            Size              = [double]$gd.Size
            BusTypes          = @()
            MediaType         = "Unspecified"
            SpindleSpeed      = $null
            InterfaceType     = ""
            WmiMediaType      = ""
            PNPDeviceID       = ""
            HealthStatus      = [string]$gd.HealthStatus
            OperationalStatus = (@($gd.OperationalStatus) -join ", ")
            WmiStatus         = ""
            IsBoot            = [bool]$gd.IsBoot
            IsSystem          = [bool]$gd.IsSystem
            PartitionStyle    = [string]$gd.PartitionStyle
            PhysicalDiskObj   = $null
            DiskObj           = $gd
        }
        $merged.Add($entry)
    } else {
        if ($null -eq $entry.DiskNumber) { $entry.DiskNumber = $dn }
        if (-not $entry.FriendlyName -and $gd.FriendlyName) { $entry.FriendlyName = [string]$gd.FriendlyName }
        if (-not $entry.SerialNumber -and $gd.SerialNumber) { $entry.SerialNumber = ([string]$gd.SerialNumber).Trim() }
        if ($entry.Size -le 0 -and $gd.Size -gt 0) { $entry.Size = [double]$gd.Size }
        if (-not $entry.HealthStatus -and $gd.HealthStatus) { $entry.HealthStatus = [string]$gd.HealthStatus }
        $entry.IsBoot = $entry.IsBoot -or [bool]$gd.IsBoot
        $entry.IsSystem = $entry.IsSystem -or [bool]$gd.IsSystem
        $entry.PartitionStyle = [string]$gd.PartitionStyle
        $entry.DiskObj = $gd
    }
    if ($gd.BusType) { $entry.BusTypes += [string]$gd.BusType }
}

# Layer 3: Win32_DiskDrive (catches RAID/Legacy/IDE/missing disks AND exposes USBSTOR PNPDeviceID!)
foreach ($wd in $wmiDisks) {
    $dn = [int]$wd.Index
    $entry = Find-MergedDisk -List $merged -DiskNumber $dn -Serial $wd.SerialNumber -Model $wd.Model -Size ([double]$wd.Size)
    if (-not $entry) {
        $entry = @{
            DiskNumber        = $dn
            FriendlyName      = [string]$wd.Model
            SerialNumber      = ([string]$wd.SerialNumber).Trim()
            Size              = [double]$wd.Size
            BusTypes          = @()
            MediaType         = "Unspecified"
            SpindleSpeed      = $null
            InterfaceType     = [string]$wd.InterfaceType
            WmiMediaType      = [string]$wd.MediaType
            PNPDeviceID       = [string]$wd.PNPDeviceID
            HealthStatus      = if ($wd.Status -eq 'OK') { 'Healthy' } elseif ($wd.Status) { [string]$wd.Status } else { 'Unknown' }
            OperationalStatus = [string]$wd.Status
            WmiStatus         = [string]$wd.Status
            IsBoot            = $false
            IsSystem          = $false
            PartitionStyle    = ""
            PhysicalDiskObj   = $null
            DiskObj           = $null
        }
        $merged.Add($entry)
    } else {
        if ($null -eq $entry.DiskNumber) { $entry.DiskNumber = $dn }
        if (-not $entry.FriendlyName -and $wd.Model) { $entry.FriendlyName = [string]$wd.Model }
        if (-not $entry.SerialNumber -and $wd.SerialNumber) { $entry.SerialNumber = ([string]$wd.SerialNumber).Trim() }
        if ($entry.Size -le 0 -and $wd.Size -gt 0) { $entry.Size = [double]$wd.Size }
        $entry.InterfaceType = [string]$wd.InterfaceType
        $entry.WmiMediaType  = [string]$wd.MediaType
        $entry.PNPDeviceID   = [string]$wd.PNPDeviceID
        $entry.WmiStatus     = [string]$wd.Status
    }
}

# WMI SMART lookup tables (Admin required; SATA/IDE/SAS HDD & SSD)
$smartPredictByPnp = @{}
$smartDataByPnp    = @{}
if ($isAdmin) {
    try {
        $pList = @(Get-CimInstance -Namespace root\wmi -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop)
        foreach ($sp in $pList) {
            $k = (([string]$sp.InstanceName).ToUpperInvariant()) -replace '_\d+$', ''
            if ($k) { $smartPredictByPnp[$k] = $sp }
        }
    } catch {}
    try {
        $dList = @(Get-CimInstance -Namespace root\wmi -ClassName MSStorageDriver_FailurePredictData -ErrorAction Stop)
        foreach ($sd in $dList) {
            $k = (([string]$sd.InstanceName).ToUpperInvariant()) -replace '_\d+$', ''
            if ($k) { $smartDataByPnp[$k] = $sd }
        }
    } catch {}
}

# Filter internal vs external/USB/pendrive/virtual
$internalDisks = New-Object System.Collections.Generic.List[hashtable]
$excludedDisks = New-Object System.Collections.Generic.List[string]
$storageWarnings = New-Object System.Collections.Generic.List[string]
$osDiskMediaType = "Unknown"
$hasSSD = $false

foreach ($d in ($merged | Sort-Object { if ($null -ne $_.DiskNumber) { $_.DiskNumber } else { 999 } })) {
    $exReason = Get-DeviceExclusionReason -Disk $d
    # Do not exclude Windows boot/system disk unless explicitly a USB stick without internal bus
    if ($exReason -and ($d.IsBoot -or $d.IsSystem) -and ($d.BusTypes -notcontains 'USB')) {
        $exReason = $null
    }
    if ($exReason) {
        $excludedDisks.Add("$($d.FriendlyName) ($(Format-Size $d.Size) - $exReason)")
    } else {
        $internalDisks.Add($d)
    }
}

# Analyze each internal disk
$storageRows = ""
$diskSummaryList = @()

foreach ($d in $internalDisks) {
    $busList = @($d.BusTypes | Where-Object { $_ -and $_ -ne 'Unknown' } | Select-Object -Unique)
    $busLabel = if ($busList.Count -gt 0) { $busList[0] } elseif ($d.InterfaceType) { $d.InterfaceType } else { "Internal" }

    # Determine SSD vs HDD accurately
    $isNVMe = ($busLabel -match 'NVME') -or ($d.FriendlyName -match '\bNVME\b')
    $isSSD  = $isNVMe -or ($d.MediaType -eq 'SSD') -or ($d.FriendlyName -match '\b(SSD|SOLID STATE)\b')
    $isHDD  = ($d.MediaType -eq 'HDD') -or ($d.SpindleSpeed -gt 0)

    if ($isNVMe) {
        $typeLabel = "NVMe SSD"
        $hasSSD = $true
    } elseif ($isSSD -and -not $isHDD) {
        $typeLabel = "$busLabel SSD"
        $hasSSD = $true
    } elseif ($isHDD) {
        $rpm = if ($d.SpindleSpeed -gt 0) { " $($d.SpindleSpeed)RPM" } else { "" }
        $typeLabel = "$busLabel HDD$rpm"
    } else {
        $typeLabel = "$busLabel Disk"
    }

    if ($d.IsBoot -or $d.IsSystem) {
        $osDiskMediaType = if ($isSSD -or $isNVMe) { "SSD" } elseif ($isHDD) { "HDD" } else { "Unknown" }
    }

    # Reliability Counter (Admin required)
    $rel = $null
    if ($isAdmin) {
        if ($d.PhysicalDiskObj) {
            try { $rel = $d.PhysicalDiskObj | Get-StorageReliabilityCounter -ErrorAction Stop } catch {}
        }
        if (-not $rel -and $d.DiskObj) {
            try { $rel = $d.DiskObj | Get-StorageReliabilityCounter -ErrorAction Stop } catch {}
        }
        if (-not $rel -and $null -ne $d.DiskNumber) {
            try { $rel = Get-StorageReliabilityCounter -PhysicalDisk (Get-PhysicalDisk -DeviceId ([string]$d.DiskNumber) -ErrorAction Stop) -ErrorAction Stop } catch {}
        }
    }

    # SMART matching by PNPDeviceID
    $smartPred = $null
    $smartRaw  = $null
    $pnpKey = (([string]$d.PNPDeviceID).ToUpperInvariant()) -replace '_\d+$', ''
    if ($isAdmin -and $pnpKey) {
        if ($smartPredictByPnp.ContainsKey($pnpKey)) {
            $smartPred = $smartPredictByPnp[$pnpKey]
        } else {
            foreach ($k in $smartPredictByPnp.Keys) {
                if ($k.StartsWith($pnpKey) -or $pnpKey.StartsWith($k)) { $smartPred = $smartPredictByPnp[$k]; break }
            }
        }
        if ($smartDataByPnp.ContainsKey($pnpKey)) {
            $smartRaw = $smartDataByPnp[$pnpKey]
        } else {
            foreach ($k in $smartDataByPnp.Keys) {
                if ($k.StartsWith($pnpKey) -or $pnpKey.StartsWith($k)) { $smartRaw = $smartDataByPnp[$k]; break }
            }
        }
    }

    # Parse SMART raw attributes if available
    $realloc = $null; $pending = $null; $offlineUnc = $null; $repUnc = $null; $crcErr = $null; $spinRetry = $null
    $smartTemp = $null; $smartPOH = $null
    if ($smartRaw -and $smartRaw.VendorSpecific -is [byte[]] -and $smartRaw.VendorSpecific.Length -ge 362) {
        $vs = $smartRaw.VendorSpecific
        for ($i = 0; $i -lt 30; $i++) {
            $off = 2 + ($i * 12)
            if (($off + 11) -ge $vs.Length) { break }
            $attrId = [int]$vs[$off]
            if ($attrId -eq 0) { continue }
            $valRaw = Get-SmartRawUInt32 -Data $vs -Offset $off
            switch ($attrId) {
                5   { $realloc    = $valRaw }
                9   { if ($valRaw -gt 0 -and $valRaw -lt 200000) { $smartPOH = $valRaw } }
                10  { $spinRetry  = $valRaw }
                187 { $repUnc     = $valRaw }
                190 { $t = [int]$vs[$off + 5]; if ($t -ge 5 -and $t -le 100 -and $null -eq $smartTemp) { $smartTemp = $t } }
                194 { $t = [int]$vs[$off + 5]; if ($t -ge 5 -and $t -le 100) { $smartTemp = $t } }
                197 { $pending    = $valRaw }
                198 { $offlineUnc = $valRaw }
                199 { $crcErr     = $valRaw }
            }
        }
    }

    $hasDeepData = ($null -ne $rel) -or ($null -ne $smartPred) -or ($null -ne $smartRaw)

    # Extract metrics cleanly
    $lifePct = $null
    if ($rel -and $null -ne $rel.Wear -and ($isSSD -or $isNVMe -or $rel.Wear -gt 0)) {
        $clampedWear = [math]::Max(0, [math]::Min(100, [int]$rel.Wear))
        $lifePct = 100 - $clampedWear
    }

    $tempC = $null
    if ($rel -and $rel.Temperature -ge 5 -and $rel.Temperature -le 110) {
        $tempC = [int]$rel.Temperature
    } elseif ($null -ne $smartTemp) {
        $tempC = $smartTemp
    }

    $poh = $null
    if ($rel -and $rel.PowerOnHours -gt 0) {
        $poh = [uint64]$rel.PowerOnHours
    } elseif ($null -ne $smartPOH) {
        $poh = $smartPOH
    }

    $readUnc  = if ($rel -and $null -ne $rel.ReadErrorsUncorrected)  { [uint64]$rel.ReadErrorsUncorrected }  else { 0 }
    $writeUnc = if ($rel -and $null -ne $rel.WriteErrorsUncorrected) { [uint64]$rel.WriteErrorsUncorrected } else { 0 }

    # Mapped Volumes, Free Space & Dirty Bit check
    $volTexts = @()
    $dirtyFound = $false
    if ($null -ne $d.DiskNumber -and $volByDisk.ContainsKey($d.DiskNumber)) {
        foreach ($v in ($volByDisk[$d.DiskNumber] | Sort-Object DriveLetter)) {
            $dl = "$($v.DriveLetter):"
            $freePct = if ($v.Size -gt 0) { [math]::Round(($v.SizeRemaining / $v.Size) * 100, 0) } else { 0 }
            $freeTxt = Format-Size $v.SizeRemaining
            $volTexts += "$dl $freeTxt free ($freePct%)"
            if ($v.Size -gt 20GB -and ($freePct -lt 10 -or $v.SizeRemaining -lt 10GB)) {
                $storageWarnings.Add("Low free space on $dl ($freeTxt / $freePct% remaining) - low space slows down SSDs and increases wear.")
            }
            if ($v.HealthStatus -and $v.HealthStatus -ne 'Healthy') {
                $storageWarnings.Add("Volume $dl reports HealthStatus: $($v.HealthStatus) ($($v.OperationalStatus)).")
            }
            if ($isAdmin -and $v.FileSystemType -eq 'NTFS') {
                try {
                    $dirtyOut = (& fsutil dirty query $dl 2>$null) -join " "
                    if ($dirtyOut -match 'is Dirty' -and $dirtyOut -notmatch 'NOT Dirty') {
                        $dirtyFound = $true
                        $storageWarnings.Add("Volume $dl is marked DIRTY (filesystem errors detected - run chkdsk $dl /f).")
                    }
                } catch {}
            }
        }
    }
    $volHtml = if ($volTexts.Count -gt 0) { ($volTexts | ForEach-Object { HtmlEncode $_ }) -join "<br>" } else { "<span class='muted'>No mounted letter</span>" }

    # Build Error Details list
    $errNotes = @()
    if ($smartPred -and $smartPred.PredictFailure) { $errNotes += "SMART PredictFailure!" }
    if ($readUnc -gt 0)  { $errNotes += "ReadUnc: $readUnc" }
    if ($writeUnc -gt 0) { $errNotes += "WriteUnc: $writeUnc" }
    if ($null -ne $realloc -and $realloc -gt 0)       { $errNotes += "Realloc: $realloc" }
    if ($null -ne $pending -and $pending -gt 0)       { $errNotes += "Pending: $pending" }
    if ($null -ne $offlineUnc -and $offlineUnc -gt 0) { $errNotes += "OfflineUnc: $offlineUnc" }
    if ($null -ne $repUnc -and $repUnc -gt 0)         { $errNotes += "ReportedUnc: $repUnc" }
    if ($null -ne $spinRetry -and $spinRetry -gt 0)   { $errNotes += "SpinRetry: $spinRetry" }
    if ($null -ne $crcErr -and $crcErr -gt 0)         { $errNotes += "CRC: $crcErr (check cable)" }
    if ($dirtyFound)                                  { $errNotes += "Dirty Bit Set" }

    # Honest Overall Health Rating (NEVER fake 100% Good!)
    $level = "BASIC"
    $statusLabel = "OK (No SMART)"

    $isCrit = ($smartPred -and $smartPred.PredictFailure) -or
              ($d.HealthStatus -eq 'Unhealthy') -or
              ($d.WmiStatus -eq 'Pred Fail') -or
              ($readUnc -gt 0) -or ($writeUnc -gt 0) -or
              ($null -ne $offlineUnc -and $offlineUnc -gt 0) -or
              ($null -ne $realloc -and $realloc -ge 10) -or
              ($null -ne $pending -and $pending -ge 5) -or
              ($null -ne $lifePct -and $lifePct -le 10) -or
              ($isSSD -and $null -ne $tempC -and $tempC -ge 70) -or
              ($isHDD -and $null -ne $tempC -and $tempC -ge 60)

    $isWarn = ($d.HealthStatus -eq 'Warning') -or
              ($d.WmiStatus -and $d.WmiStatus -notin @('OK', '')) -or
              ($null -ne $realloc -and $realloc -gt 0) -or
              ($null -ne $pending -and $pending -gt 0) -or
              ($null -ne $repUnc -and $repUnc -gt 0) -or
              ($null -ne $spinRetry -and $spinRetry -gt 0) -or
              ($null -ne $crcErr -and $crcErr -gt 0) -or
              ($dirtyFound) -or
              ($null -ne $lifePct -and $lifePct -lt 40) -or
              ($isSSD -and $null -ne $tempC -and $tempC -ge 55) -or
              ($isHDD -and $null -ne $tempC -and $tempC -ge 50)

    if ($isCrit) {
        $level = "CRIT"
        $statusLabel = "CRITICAL"
        $storageWarnings.Add("Disk #$($d.DiskNumber) ($($d.FriendlyName)) reported CRITICAL health issues: $($errNotes -join ', '). Back up data immediately!")
    } elseif ($isWarn) {
        $level = "WARN"
        $statusLabel = "WARNING"
        if ($errNotes.Count -gt 0) {
            $storageWarnings.Add("Disk #$($d.DiskNumber) ($($d.FriendlyName)) warning: $($errNotes -join ', ').")
        }
    } elseif ($hasDeepData) {
        $level = "GOOD"
        $statusLabel = "HEALTHY"
    } elseif (-not $isAdmin) {
        $level = "BASIC"
        $statusLabel = "ADMIN REQ."
    } elseif ($d.HealthStatus -eq 'Healthy') {
        $level = "BASIC"
        $statusLabel = "BASIC OK"
    } else {
        $level = "WARN"
        $statusLabel = if ($d.HealthStatus) { $d.HealthStatus.ToUpperInvariant() } else { "UNKNOWN" }
    }

    # Health / Life column text
    if ($null -ne $lifePct) {
        $healthCol = "$lifePct% life"
    } elseif ($hasDeepData -and $isHDD -and $errNotes.Count -eq 0) {
        $healthCol = "SMART OK"
    } elseif ($hasDeepData -and $errNotes.Count -eq 0) {
        $healthCol = "SMART OK (No wear %)"
    } elseif (-not $isAdmin) {
        $healthCol = "<span class='muted'>N/A (Run as Admin)</span>"
    } else {
        $healthCol = "<span class='muted'>N/A (No SMART)</span>"
    }

    $tempPohParts = @()
    if ($null -ne $tempC) { $tempPohParts += "$tempC &deg;C" } else { $tempPohParts += "Temp N/A" }
    if ($null -ne $poh) {
        $days = [math]::Round($poh / 24, 0)
        $tempPohParts += "$poh hrs (~${days}d)"
    }
    $tempPohHtml = $tempPohParts -join "<br><span class='muted'>"
    if ($tempPohParts.Count -gt 1) { $tempPohHtml += "</span>" }

    $errHtml = if ($errNotes.Count -gt 0) {
        "<span class='err-txt'>$(HtmlEncode ($errNotes -join '; '))</span>"
    } elseif ($hasDeepData) {
        "<span class='ok-txt'>0 errors</span>"
    } else {
        "<span class='muted'>Unchecked</span>"
    }

    $snDisplay = if ($d.SerialNumber) { "<br><span class='muted'>S/N: $(HtmlEncode $d.SerialNumber)</span>" } else { "" }
    $idxTag = if ($null -ne $d.DiskNumber) { "Disk $($d.DiskNumber): " } else { "" }
    $bootTag = if ($d.IsBoot) { " <span class='tag-os'>OS</span>" } else { "" }

    $storageRows += "<tr>" +
        "<td><b>$(HtmlEncode ($idxTag + $d.FriendlyName))</b>$bootTag$snDisplay</td>" +
        "<td>$(HtmlEncode $typeLabel)</td>" +
        "<td>$(HtmlEncode (Format-Size $d.Size))<br><span class='muted'>$volHtml</span></td>" +
        "<td>$healthCol</td>" +
        "<td>$tempPohHtml</td>" +
        "<td>$errHtml</td>" +
        "<td>$(Get-BadgeHtml -Level $level -Text $statusLabel)</td>" +
        "</tr>"

    $diskSummaryList += "Disk $($d.DiskNumber) [$typeLabel] $($d.FriendlyName) ($(Format-Size $d.Size)) => $statusLabel"
}

if (-not $storageRows) {
    $storageRows = "<tr><td colspan='7'>No internal hard disks/SSDs detected.</td></tr>"
}

# SSD TRIM Status (read-only)
$trimStatus = "N/A"
if ($hasSSD) {
    try {
        $trimOut = (& fsutil behavior query DisableDeleteNotify 2>$null) -join " "
        if ($trimOut -match 'NTFS DisableDeleteNotify\s*=\s*0') {
            $trimStatus = "Enabled (Good)"
        } elseif ($trimOut -match 'NTFS DisableDeleteNotify\s*=\s*1') {
            $trimStatus = "DISABLED (Warning)"
            $storageWarnings.Add("SSD TRIM is DISABLED (DisableDeleteNotify = 1). Enable it with: fsutil behavior set DisableDeleteNotify 0")
        }
    } catch {}
}

# Event Log check for Disk / NVMe / SATA / NTFS errors (Last 7 Days)
$diskEventCount = 0
$diskEventSummary = "None (last 7 days)"
try {
    $cutoffEv = (Get-Date).AddDays(-7)
    $evFilter = @{
        LogName      = 'System'
        ProviderName = @('disk', 'ntfs', 'storahci', 'stornvme', 'iaStorA', 'iaStorAC', 'iaStorV', 'iaStorVD', 'partmgr')
        Id           = @(7, 11, 51, 55, 98, 129, 153, 157)
        StartTime    = $cutoffEv
    }
    $events = @(Get-WinEvent -FilterHashtable $evFilter -MaxEvents 200 -ErrorAction Stop)
    $diskEventCount = $events.Count
    if ($diskEventCount -gt 0) {
        $idLabels = @{
            7   = 'Bad Block'
            11  = 'Controller Err'
            51  = 'Paging Err'
            55  = 'NTFS Corrupt'
            98  = 'Needs Chkdsk'
            129 = 'Device Reset/Timeout'
            153 = 'IO Retry'
            157 = 'Surprise Removed'
        }
        $grouped = $events | Group-Object Id | Sort-Object Count -Descending | ForEach-Object {
            $eid = [int]$_.Name
            $lbl = if ($idLabels.ContainsKey($eid)) { $idLabels[$eid] } else { "Event" }
            "ID $eid $lbl (x$($_.Count))"
        }
        $diskEventSummary = "$diskEventCount error(s): " + ($grouped -join ", ")
        $storageWarnings.Add("Windows System Log shows $diskEventSummary in the last 7 days.")
    }
} catch [System.Exception] {
    # Get-WinEvent throws when 0 matching events exist
    if ($_.Exception.Message -notmatch 'No events were found') {
        $diskEventSummary = "Unavailable"
    }
}

Write-Host "      -> Internal Drives Found: $($internalDisks.Count) | Excluded External/USB/Virtual: $($excludedDisks.Count)" -ForegroundColor Green
foreach ($line in $diskSummaryList) {
    Write-Host "         $line" -ForegroundColor Gray
}
if ($excludedDisks.Count -gt 0) {
    Write-Host "      -> Skipped: $($excludedDisks -join '; ')" -ForegroundColor DarkGray
}
if ($diskEventCount -gt 0) {
    Write-Host "      -> [!] Storage Event Log (7d): $diskEventSummary" -ForegroundColor Red
}

# -------------------------
# 3. SSD-SAFE INSTANT BOOSTER
# -------------------------
$freedMB = 0.0
$ramBeforePct = 0
$ramAfterPct = 0
$ramActionNote = "Skipped (-SkipBoost)"
$cleanedMB = 0.0
$removedFiles = 0
$skippedFiles = 0
$dnsStatus = "Skipped"
$pagefileText = "N/A"

try {
    $pfList = @(Get-CimInstance Win32_PageFileUsage -ErrorAction Stop)
    if ($pfList.Count -gt 0) {
        $pfParts = $pfList | ForEach-Object { "$($_.Name) ($($_.CurrentUsage)/$($_.AllocatedBaseSize) MB)" }
        $pagefileText = $pfParts -join ", "
    }
} catch {}

if (-not $SkipBoost) {
    Write-Host "`n[2/4] Running SSD-Safe Instant Booster..." -ForegroundColor Yellow

    $osMemBefore = $null
    try { $osMemBefore = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop } catch {}
    $ramBeforeKB = if ($osMemBefore) { [double]$osMemBefore.FreePhysicalMemory } else { 0 }
    $totalRamKB  = if ($osMemBefore) { [double]$osMemBefore.TotalVisibleMemorySize } else { 0 }
    if ($totalRamKB -gt 0) {
        $ramBeforePct = [math]::Round((($totalRamKB - $ramBeforeKB) / $totalRamKB) * 100, 0)
    }

    # IMPORTANT FIX:
    # Previous version called EmptyWorkingSet() on EVERY running process, which forced
    # Windows/Defender/browsers out of RAM onto pagefile.sys -> massive page-fault storm,
    # sudden 100% SSD usage spikes, heavy SSD write wear, and stornvme/storahci errors!
    # Now we keep RAM safely in place by default (zero SSD thrashing).
    if ($DeepRamTrim -and $ramBeforePct -ge 85) {
        $protected = @(
            'system', 'idle', 'registry', 'memory compression', 'smss', 'csrss',
            'wininit', 'services', 'lsass', 'svchost', 'winlogon', 'fontdrvhost',
            'dwm', 'explorer', 'sihost', 'ctfmon', 'msmpeng', 'nissrv',
            'securityhealthservice', 'searchindexer', 'powershell', 'pwsh',
            'conhost', 'windowsterminal', 'audiodg', 'wmiprvse', 'taskmgr'
        )
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class FcsSafeTrim {
    [DllImport("psapi.dll")]
    public static extern bool EmptyWorkingSet(IntPtr hProcess);
}
"@ -ErrorAction SilentlyContinue

        $trimmedCount = 0
        foreach ($proc in (Get-Process -ErrorAction SilentlyContinue)) {
            try {
                if ($protected -contains $proc.ProcessName.ToLowerInvariant()) { continue }
                if ($proc.WorkingSet64 -lt 150MB) { continue }
                if ($proc.Handle -ne [IntPtr]::Zero) {
                    if ([FcsSafeTrim]::EmptyWorkingSet($proc.Handle)) { $trimmedCount++ }
                }
            } catch {}
        }
        $ramActionNote = "Optional deep trim ran on $trimmedCount high-mem background app(s) (RAM was ${ramBeforePct}%)"
    } else {
        # Safe internal cleanup only (no forced paging to SSD!)
        [System.GC]::Collect()
        if ($DeepRamTrim -and $ramBeforePct -lt 85) {
            $ramActionNote = "SSD-Safe Mode (RAM at ${ramBeforePct}% - no trim needed)"
        } else {
            $ramActionNote = "SSD-Safe Mode (No forced pagefile flush - prevents 100% SSD spikes)"
        }
    }

    # Clean ONLY stale temp files (> 24 hours old), skipping reparse points, verifying deletion
    $cutoffTemp = (Get-Date).AddHours(-24)
    $cleanedBytes = [int64]0
    $remFiles = 0
    $skpFiles = 0

    $tempTargets = @($env:TEMP)
    if ($isAdmin) { $tempTargets += "C:\Windows\Temp" }

    foreach ($tp in ($tempTargets | Select-Object -Unique)) {
        Invoke-SafeTempClean -Path $tp -Cutoff $cutoffTemp -CleanedBytes ([ref]$cleanedBytes) -RemovedFiles ([ref]$remFiles) -SkippedFiles ([ref]$skpFiles)
    }
    $cleanedMB    = [math]::Round($cleanedBytes / 1MB, 1)
    $removedFiles = $remFiles
    $skippedFiles = $skpFiles

    # Flush DNS cleanly
    try {
        & ipconfig /flushdns | Out-Null
        if ($LASTEXITCODE -eq 0) { $dnsStatus = "Flushed" } else { $dnsStatus = "Failed (code $LASTEXITCODE)" }
    } catch {
        $dnsStatus = "Failed"
    }

    $osMemAfter = $null
    try { $osMemAfter = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop } catch {}
    $ramAfterKB = if ($osMemAfter) { [double]$osMemAfter.FreePhysicalMemory } else { $ramBeforeKB }
    if ($totalRamKB -gt 0) {
        $ramAfterPct = [math]::Round((($totalRamKB - $ramAfterKB) / $totalRamKB) * 100, 0)
    }
    $freedMB = [math]::Max(0, [math]::Round(($ramAfterKB - $ramBeforeKB) / 1024, 1))

    Write-Host "      -> RAM: $ramActionNote" -ForegroundColor Green
    Write-Host "      -> Stale Temp Cleaned (>24h): $cleanedMB MB ($removedFiles files removed, $skippedFiles locked/skipped)" -ForegroundColor Green
    Write-Host "      -> DNS Cache: $dnsStatus" -ForegroundColor Green
} else {
    Write-Host "`n[2/4] Instant Booster skipped (-SkipBoost)." -ForegroundColor Gray
}

# -------------------------
# 4. PERMANENT STARTUP & SERVICE BOOSTER (Safe, Accurate & Verified)
# -------------------------
$newlyDisabled   = @()
$alreadyDisabled = @()
$skippedNoAdmin  = @()
$serviceResults  = @()

if (-not $SkipBoost) {
    Write-Host "`n[3/4] Running Safe Permanent Startup & Service Booster..." -ForegroundColor Yellow

    # Removed googleupdate/edgeupdate (keep browser security updates enabled!)
    $bloat = @(
        "onedrive", "teams", "skype", "spotify", "steam", "epicgames",
        "discord", "utorrent", "bittorrent", "ccleaner", "cortana",
        "zoom", "webex", "dropbox", "adobegc", "adobecc", "creative cloud"
    )
    $protectPattern = 'defender|security|antivirus|kaspersky|avast|avg|norton|mcafee|bitdefender|eset|malwarebytes|realtek|intel|amd|nvidia|synaptics|elan|igfx|waves|dolby'
    $disabledBytes = [byte[]](3,0,0,0,0,0,0,0,0,0,0,0)

    $runTargets = @(
        @{
            Label    = "HKCU"
            RunPath  = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
            AppPath  = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
            NeedAdm  = $false
        },
        @{
            Label    = "HKLM-64"
            RunPath  = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run"
            AppPath  = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
            NeedAdm  = $true
        },
        @{
            Label    = "HKLM-32"
            RunPath  = "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"
            AppPath  = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32"
            NeedAdm  = $true
        }
    )

    foreach ($t in $runTargets) {
        if (-not (Test-Path -LiteralPath $t.RunPath)) { continue }
        $props = @()
        try {
            $props = (Get-ItemProperty -Path $t.RunPath -ErrorAction Stop).PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }
        } catch { continue }

        foreach ($p in $props) {
            $check = ($p.Name + " " + [string]$p.Value).ToLowerInvariant()
            if ($check -match $protectPattern) { continue }
            $isBloat = $false
            foreach ($b in $bloat) {
                if ($check -like "*$b*") { $isBloat = $true; break }
            }
            if (-not $isBloat) { continue }

            $curState = Get-SafeStartupStatus -ApprovedPath $t.AppPath -Name $p.Name
            if ($curState -eq "Disabled") {
                if ($alreadyDisabled -notcontains $p.Name) { $alreadyDisabled += $p.Name }
                continue
            }

            if ($t.NeedAdm -and -not $isAdmin) {
                if ($skippedNoAdmin -notcontains $p.Name) { $skippedNoAdmin += $p.Name }
                continue
            }

            try {
                if (-not (Test-Path -LiteralPath $t.AppPath)) {
                    New-Item -Path $t.AppPath -Force -ErrorAction Stop | Out-Null
                }
                Set-ItemProperty -Path $t.AppPath -Name $p.Name -Value $disabledBytes -Type Binary -ErrorAction Stop
                if ($newlyDisabled -notcontains $p.Name) { $newlyDisabled += $p.Name }
            } catch {
                if ($skippedNoAdmin -notcontains $p.Name) { $skippedNoAdmin += "$($p.Name) (err)" }
            }
        }
    }

    # Services (synchronous & verified!)
    $svcPlan = @(
        @{ Name = "DiagTrack"; Reason = "Telemetry"; Apply = $true }
    )
    if ($installedRamGB -lt 8) {
        $svcPlan += @{ Name = "SysMain"; Reason = "Low RAM (<8GB installed)"; Apply = $true }
    } else {
        $svcPlan += @{ Name = "SysMain"; Reason = "Kept as-is (>=8GB RAM)"; Apply = $false }
    }

    foreach ($sp in $svcPlan) {
        $svc = $null
        try { $svc = Get-Service -Name $sp.Name -ErrorAction Stop } catch {}
        if (-not $svc) {
            $serviceResults += "$($sp.Name): Not installed"
            continue
        }
        if (-not $sp.Apply) {
            $serviceResults += "$($sp.Name): $($svc.StartType) / $($svc.Status) ($($sp.Reason))"
            continue
        }
        if ($svc.StartType -eq 'Disabled' -and $svc.Status -eq 'Stopped') {
            $serviceResults += "$($sp.Name): Already Disabled"
            continue
        }
        if (-not $isAdmin) {
            $serviceResults += "$($sp.Name): Skipped (Requires Admin)"
            continue
        }
        try {
            Set-Service -Name $sp.Name -StartupType Disabled -ErrorAction Stop
            if ($svc.Status -ne 'Stopped') {
                Stop-Service -Name $sp.Name -Force -NoWait -ErrorAction SilentlyContinue
            }
            $serviceResults += "$($sp.Name): Disabled ($($sp.Reason))"
        } catch {
            $serviceResults += "$($sp.Name): Failed to change"
        }
    }

    # Note: VisualFXSetting=2 is intentionally NOT forced anymore because it disables
    # ClearType font smoothing and thumbnail previews on customer PCs.

    $newStr = if ($newlyDisabled.Count -gt 0) { $newlyDisabled -join ", " } else { "None needed" }
    Write-Host "      -> Newly Disabled Startup Apps ($($newlyDisabled.Count)): $newStr" -ForegroundColor Green
    if ($alreadyDisabled.Count -gt 0) {
        Write-Host "      -> Already Disabled ($($alreadyDisabled.Count)): $($alreadyDisabled -join ', ')" -ForegroundColor Gray
    }
    if ($skippedNoAdmin.Count -gt 0) {
        Write-Host "      -> Skipped (Needs Admin): $($skippedNoAdmin -join ', ')" -ForegroundColor Yellow
    }
    Write-Host "      -> Services: $($serviceResults -join ' | ')" -ForegroundColor Green
    Write-Host "      -> Visual Effects & Browser Updaters: Preserved (ClearType/Thumbnails/Security safe)" -ForegroundColor Green
} else {
    Write-Host "`n[3/4] Permanent Booster skipped (-SkipBoost)." -ForegroundColor Gray
}

# -------------------------
# 5. GENERATE CLEAN BRANDED HTML REPORT
# -------------------------
Write-Host "`n[4/4] Generating Report..." -ForegroundColor Yellow

$dateStr = Get-Date -Format "dd-MMM-yyyy hh:mm tt"
$fileStamp = Get-Date -Format "yyyyMMdd_HHmm"
$biosSN = if ($bios -and $bios.SerialNumber) { ([string]$bios.SerialNumber).Trim() } else { "" }
$safeSN = Get-SafeSerialForFile -Serial $biosSN -Fallback $env:COMPUTERNAME
$desktopPath = Get-SafeDesktopPath
$reportPath = Join-Path $desktopPath "FCS_Report_${safeSN}_${fileStamp}.html"

$warningsHtml = ""
if ($storageWarnings.Count -gt 0) {
    $wItems = ($storageWarnings | ForEach-Object { "<li>$(HtmlEncode $_)</li>" }) -join ""
    $warningsHtml = "<div class='warn-box'><b>Storage &amp; System Warnings:</b><ul>$wItems</ul></div>"
}

$excludedHtml = ""
if ($excludedDisks.Count -gt 0) {
    $exTxt = HtmlEncode ($excludedDisks -join " | ")
    $excludedHtml = "<p class='footnote'>Excluded external / removable / virtual devices ($($excludedDisks.Count)): $exTxt</p>"
}

$moboText = "N/A"
if ($bb) { $moboText = ("$($bb.Manufacturer) $($bb.Product)").Trim() }
$biosText = "N/A"
if ($bios) { $biosText = "$($bios.SMBIOSBIOSVersion) ($(if ($bios.ReleaseDate) { $bios.ReleaseDate.ToString('yyyy-MM-dd') } else { 'N/A' }))" }
$modelText = if ($cs) { ("$($cs.Manufacturer) $($cs.Model)").Trim() } else { "N/A" }
$osText = if ($os) { "$($os.Caption) (Build $($os.BuildNumber), $($os.OSArchitecture))" } else { "N/A" }
$snDisplayTop = if ($biosSN) { $biosSN } else { "N/A" }
$adminBadge = if ($isAdmin) { Get-BadgeHtml -Level "GOOD" -Text "ADMINISTRATOR" } else { Get-BadgeHtml -Level "WARN" -Text "STANDARD USER (Limited SMART)" }
$evBadge = if ($diskEventCount -eq 0) { Get-BadgeHtml -Level "GOOD" -Text "0 Errors" } else { Get-BadgeHtml -Level "CRIT" -Text "$diskEventCount Errors" }

$newAppsHtml = if ($newlyDisabled.Count -gt 0) { HtmlEncode ($newlyDisabled -join ", ") } else { "None needed" }
$alreadyAppsHtml = if ($alreadyDisabled.Count -gt 0) { HtmlEncode ($alreadyDisabled -join ", ") } else { "None" }
$skipAppsHtml = if ($skippedNoAdmin.Count -gt 0) { HtmlEncode ($skippedNoAdmin -join ", ") } else { "None" }
$svcHtml = if ($serviceResults.Count -gt 0) { HtmlEncode ($serviceResults -join " | ") } else { "Skipped" }

$html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<title>$(HtmlEncode $Company) - Diagnostic Report</title>
<style>
  body { font-family: 'Segoe UI', Arial, sans-serif; background: #f1f5f9; color: #0f172a; margin: 0; padding: 18px; }
  .box { max-width: 920px; margin: auto; background: #fff; border-radius: 10px; overflow: hidden; box-shadow: 0 4px 16px rgba(15,23,42,0.12); }
  .hdr { background: #14213d; color: #fff; padding: 20px 26px; }
  .hdr h1 { margin: 0; font-size: 22px; letter-spacing: 0.4px; }
  .hdr p { margin: 4px 0 0; font-size: 12px; color: #cbd5e1; }
  .sec { padding: 18px 26px 24px; }
  h2 { font-size: 14px; color: #14213d; border-bottom: 2px solid #e2e8f0; padding-bottom: 6px; margin: 18px 0 10px; text-transform: uppercase; letter-spacing: 0.4px; }
  h2:first-child { margin-top: 0; }
  table { width: 100%; border-collapse: collapse; margin-bottom: 12px; font-size: 12.5px; }
  th, td { border: 1px solid #cbd5e1; padding: 7px 9px; text-align: left; vertical-align: top; }
  th { background: #e2e8f0; color: #14213d; font-weight: 600; }
  .print-btn { background: #0284c7; color: #fff; border: none; padding: 9px 16px; border-radius: 6px; cursor: pointer; font-weight: 600; float: right; }
  .badge { display: inline-block; padding: 2px 8px; border-radius: 12px; font-size: 11px; font-weight: 700; white-space: nowrap; }
  .badge-good  { background: #dcfce7; color: #166534; }
  .badge-warn  { background: #fef3c7; color: #92400e; }
  .badge-crit  { background: #fee2e2; color: #991b1b; }
  .badge-basic { background: #e0f2fe; color: #075985; }
  .badge-muted { background: #e2e8f0; color: #334155; }
  .tag-os { background: #14213d; color: #fff; font-size: 10px; padding: 1px 5px; border-radius: 4px; margin-left: 4px; }
  .muted { color: #64748b; font-size: 11.5px; }
  .ok-txt { color: #15803d; font-weight: 600; }
  .err-txt { color: #b91c1c; font-weight: 600; }
  .warn-box { background: #fffbeb; border: 1px solid #f59e0b; border-left: 5px solid #d97706; border-radius: 6px; padding: 10px 14px; margin: 10px 0 14px; font-size: 12.5px; color: #78350f; }
  .warn-box ul { margin: 6px 0 0 18px; padding: 0; }
  .footnote { font-size: 11.5px; color: #475569; margin: 4px 0 10px; }
  .grid-meta { display: flex; flex-wrap: wrap; gap: 10px; font-size: 12px; margin-bottom: 10px; }
  .chip { background: #f8fafc; border: 1px solid #cbd5e1; border-radius: 6px; padding: 5px 10px; }
  select, textarea { font-family: inherit; font-size: 12px; padding: 3px 6px; }
  textarea { width: 100%; box-sizing: border-box; min-height: 60px; border: 1px solid #cbd5e1; border-radius: 6px; }
  @media print {
    .print-btn { display: none; }
    body { padding: 0; background: #fff; }
    .box { box-shadow: none; max-width: 100%; }
  }
</style>
</head>
<body>
<div class="box">
  <div class="hdr">
    <button class="print-btn" onclick="window.print()">Print / Save as PDF</button>
    <h1>$(HtmlEncode ($Company.ToUpper()))</h1>
    <p>$(HtmlEncode $Tagline) | $(HtmlEncode $Website)</p>
    <p>Address: $(HtmlEncode $Address) | Report Tool v$ToolVer</p>
  </div>
  <div class="sec">
    <h2>1. System Specifications ($dateStr)</h2>
    <div class="grid-meta">
      <div class="chip">Scan Mode: $adminBadge</div>
      <div class="chip">Computer: <b>$(HtmlEncode $env:COMPUTERNAME)</b></div>
      <div class="chip">Uptime: <b>$(HtmlEncode $uptimeText)</b></div>
      <div class="chip">Power Plan: <b>$(HtmlEncode $powerPlan)</b></div>
    </div>
    <table>
      <tr><th style="width:28%">Device Model</th><td>$(HtmlEncode $modelText)</td></tr>
      <tr><th>Motherboard</th><td>$(HtmlEncode $moboText)</td></tr>
      <tr><th>Serial Number / BIOS</th><td>$(HtmlEncode $snDisplayTop) &nbsp;|&nbsp; BIOS: $(HtmlEncode $biosText)</td></tr>
      <tr><th>Processor (CPU)</th><td>$(HtmlEncode $cpuName)</td></tr>
      <tr><th>Graphics (GPU)</th><td>$(HtmlEncode $gpuText)</td></tr>
      <tr><th>Memory (RAM)</th><td>$(HtmlEncode $ramDisplay)</td></tr>
      <tr><th>Operating System</th><td>$(HtmlEncode $osText)</td></tr>
      <tr><th>Battery Health</th><td>$(HtmlEncode $batText)</td></tr>
    </table>

    <h2>2. Internal Storage (SSD / HDD) Health</h2>
    <div class="grid-meta">
      <div class="chip">Internal Drives Found: <b>$($internalDisks.Count)</b></div>
      <div class="chip">SSD TRIM: <b>$(HtmlEncode $trimStatus)</b></div>
      <div class="chip">Disk Event Log (7d): $evBadge <span class="muted">$(HtmlEncode $diskEventSummary)</span></div>
    </div>
    <table>
      <tr>
        <th>Drive Model &amp; Serial</th>
        <th>Type / Bus</th>
        <th>Capacity &amp; Volumes</th>
        <th>Health / Life</th>
        <th>Temp / POH</th>
        <th>Errors / SMART</th>
        <th>Status</th>
      </tr>
      $storageRows
    </table>
    $excludedHtml
    $warningsHtml

    <h2>3. SSD-Safe Booster Summary</h2>
    <table>
      <tr><th style="width:28%">RAM Optimization</th><td>$(HtmlEncode $ramActionNote)<br><span class="muted">Before: $ramBeforePct% used &rarr; After: $ramAfterPct% used | Pagefile: $(HtmlEncode $pagefileText)</span></td></tr>
      <tr><th>Stale Temp Cleaned (&gt;24h)</th><td><b>$cleanedMB MB</b> ($removedFiles files removed, $skippedFiles locked/skipped)</td></tr>
      <tr><th>DNS Cache</th><td>$(HtmlEncode $dnsStatus)</td></tr>
      <tr><th>Startup Apps Newly Disabled</th><td>$newAppsHtml</td></tr>
      <tr><th>Startup Apps Already Disabled</th><td>$alreadyAppsHtml</td></tr>
      <tr><th>Startup Apps Skipped (Admin)</th><td>$skipAppsHtml</td></tr>
      <tr><th>Services &amp; Visual Settings</th><td>$svcHtml<br><span class="muted">ClearType font smoothing, thumbnails &amp; browser auto-updaters preserved.</span></td></tr>
    </table>

    <h2>4. Interactive Hardware QC Checklist</h2>
    <table>
      <tr><th>Component</th><th style="width:20%">Status</th><th>Remarks</th></tr>
      <tr><td>Display / Dead Pixels</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Keyboard Keys</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Touchpad / Mouse</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Speakers &amp; Audio Jack</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Webcam &amp; Microphone</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>USB Ports &amp; Wi-Fi / BT</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Charger &amp; Charging Port</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Hinges &amp; Body Condition</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
    </table>

    <h2>5. Technician Notes</h2>
    <textarea placeholder="Enter repair notes, parts replaced, or customer remarks here..."></textarea>
  </div>
</div>
</body>
</html>
"@

Set-Content -Path $reportPath -Value $html -Encoding UTF8
try { Start-Process -FilePath $reportPath } catch {}
Write-Host "`nDONE! Report saved to: $reportPath" -ForegroundColor Green
