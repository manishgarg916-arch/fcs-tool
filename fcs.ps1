# Friends Computer Solutions - Zero-Disruption Diagnostic & Service-Safe Booster (PS 5.1+ Compatible)
# Usage (1-line): irm "https://fcsolutions.in/fcs.ps1?t=$(Get-Random)" | iex
# Optional switches when run locally:
#   .\fcs.ps1 -SkipBoost           (Read-only full diagnostic + service audit)
#   .\fcs.ps1 -RestoreServices     (Admin: Restore Print Spooler, core services & previously disabled work apps)
#   .\fcs.ps1 -CleanOptionalJunk   (Opt-in: Disable strictly optional bloatware startup entries)
#   .\fcs.ps1 -NoOpen              (Do not auto-open the HTML report)
#   .\fcs.ps1 -ReportDir "C:\Path" (Save report to a custom directory)
param(
    [switch]$SkipBoost,
    [switch]$RestoreServices,
    [switch]$CleanOptionalJunk,
    [switch]$NoOpen,
    [string]$ReportDir = ""
)

$ErrorActionPreference = "Continue"
$Company  = "Friends Computer Solutions"
$Tagline  = "Complete IT Hardware Sales, Repair & Certified Refurbishment"
$Address  = "G-5/20, Sector-16, Rohini, Delhi-110089"
$Website  = "fcsolutions.in"
$ToolVer  = "3.0"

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

function Get-SafeReportDirectory {
    param([string]$CustomDir)
    if (-not [string]::IsNullOrWhiteSpace($CustomDir)) {
        try {
            if (-not (Test-Path -LiteralPath $CustomDir)) {
                New-Item -ItemType Directory -Path $CustomDir -Force | Out-Null
            }
            return $CustomDir
        } catch {}
    }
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
            # Windows StartupApproved: even first byte (0x02/0x06) = Enabled, odd (0x03/0x01/0x07) = Disabled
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
    # Hard safety guard: never touch Print Spooler queue or user profile documents
    if ($Path -match '\\windows\\system32\\spool') { return }

    try {
        $rootInfo = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($rootInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return }
    } catch { return }

    $dirs = New-Object System.Collections.Generic.Queue[string]
    $visited = New-Object System.Collections.Generic.List[string]
    $dirs.Enqueue($Path)

    while ($dirs.Count -gt 0) {
        $current = $dirs.Dequeue()
        if ($current -match '\\windows\\system32\\spool') { continue }
        $visited.Add($current)

        $children = @()
        try {
            $children = Get-ChildItem -LiteralPath $current -Force -ErrorAction SilentlyContinue
        } catch { continue }

        foreach ($entry in $children) {
            try {
                if ($entry.FullName -match '\\windows\\system32\\spool') { continue }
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

Write-Host "=========================================================" -ForegroundColor Cyan
Write-Host "   $($Company.ToUpper())" -ForegroundColor White
Write-Host "   Zero-Disruption Diagnostic & Service-Safe Booster v$ToolVer" -ForegroundColor Gray
Write-Host "   (Print Spooler, Core Services & Active Apps Protected)" -ForegroundColor Green
Write-Host "=========================================================" -ForegroundColor Cyan
if (-not $isAdmin) {
    Write-Host "[!] NOTE: Running WITHOUT Administrator rights." -ForegroundColor Yellow
    Write-Host "    Deep SMART/Wear, C:\Windows\Temp & -RestoreServices need Admin." -ForegroundColor Yellow
}

# -------------------------
# 1. SYSTEM SPECS, BATTERY & RESOURCE SNAPSHOT
# -------------------------
Write-Host "`n[1/5] Scanning System Specs, Battery & Internal Storage..." -ForegroundColor Yellow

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
$uptimeDays = 0
$systemAdvisories = New-Object System.Collections.Generic.List[string]
if ($os -and $os.LastBootUpTime) {
    $up = (Get-Date) - $os.LastBootUpTime
    $uptimeDays = [math]::Floor($up.TotalDays)
    $uptimeText = "{0}d {1}h {2}m" -f $uptimeDays, $up.Hours, $up.Minutes
    if ($uptimeDays -ge 7) {
        $systemAdvisories.Add("System uptime is $uptimeDays days. A normal Windows Restart is recommended to clear memory fragmentation and finish pending updates.")
    }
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

# Read-only Top 5 RAM Consumers (never modified or closed)
$topProcsHtml = ""
try {
    $topProcs = @(Get-Process -ErrorAction SilentlyContinue | Sort-Object WorkingSet64 -Descending | Select-Object -First 5)
    foreach ($tp in $topProcs) {
        $memMB = [math]::Round($tp.WorkingSet64 / 1MB, 1)
        $desc = ""
        try { if ($tp.Description) { $desc = $tp.Description } } catch {}
        $topProcsHtml += "<tr><td><b>$(HtmlEncode $tp.ProcessName)</b></td><td>$(HtmlEncode $tp.Id)</td><td>$memMB MB</td><td>$(HtmlEncode $desc)</td></tr>"
    }
} catch {}
if (-not $topProcsHtml) {
    $topProcsHtml = "<tr><td colspan='4' class='muted'>Process snapshot unavailable</td></tr>"
}

# -------------------------
# 2. MULTI-SOURCE INTERNAL STORAGE DIAGNOSTIC
# -------------------------
$physDisks = @()
$osDisks   = @()
$wmiDisks  = @()
try { $physDisks = @(Get-PhysicalDisk -ErrorAction Stop) } catch {}
try { $osDisks   = @(Get-Disk -ErrorAction Stop) } catch {}
try { $wmiDisks  = @(Get-CimInstance Win32_DiskDrive -ErrorAction Stop) } catch {}

$volByDisk = @{}
try {
    $allVols = @(Get-Volume -ErrorAction SilentlyContinue)
    $volByLetter = @{}
    foreach ($v in $allVols) {
        if ($v.DriveLetter) { $volByLetter[[string]$v.DriveLetter] = $v }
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

$internalDisks   = New-Object System.Collections.Generic.List[hashtable]
$excludedDisks   = New-Object System.Collections.Generic.List[string]
$storageWarnings = New-Object System.Collections.Generic.List[string]
$hasSSD = $false

foreach ($d in ($merged | Sort-Object { if ($null -ne $_.DiskNumber) { $_.DiskNumber } else { 999 } })) {
    $exReason = Get-DeviceExclusionReason -Disk $d
    if ($exReason -and ($d.IsBoot -or $d.IsSystem) -and ($d.BusTypes -notcontains 'USB')) {
        $exReason = $null
    }
    if ($exReason) {
        $excludedDisks.Add("$($d.FriendlyName) ($(Format-Size $d.Size) - $exReason)")
    } else {
        $internalDisks.Add($d)
    }
}

$storageRows = ""
$diskSummaryList = @()

foreach ($d in $internalDisks) {
    $busList = @($d.BusTypes | Where-Object { $_ -and $_ -ne 'Unknown' } | Select-Object -Unique)
    $busLabel = if ($busList.Count -gt 0) { $busList[0] } elseif ($d.InterfaceType) { $d.InterfaceType } else { "Internal" }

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

# -------------------------
# 2. ZERO-DISRUPTION SAFE BOOSTER (Zero service/process/UI changes)
# -------------------------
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
    Write-Host "`n[2/5] Running Zero-Disruption Safe Booster (Temp + DNS only)..." -ForegroundColor Yellow

    $osMemBefore = $null
    try { $osMemBefore = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop } catch {}
    $ramBeforeKB = if ($osMemBefore) { [double]$osMemBefore.FreePhysicalMemory } else { 0 }
    $totalRamKB  = if ($osMemBefore) { [double]$osMemBefore.TotalVisibleMemorySize } else { 0 }
    if ($totalRamKB -gt 0) {
        $ramBeforePct = [math]::Round((($totalRamKB - $ramBeforeKB) / $totalRamKB) * 100, 0)
    }

    # Release only PowerShell's own managed garbage - never touch other running apps or working sets
    [System.GC]::Collect()
    $ramActionNote = "Zero-Disruption Mode (All active apps, printer monitors & RAM left untouched)"

    # Clean ONLY stale temp files (> 24 hours old), skipping reparse points & spool directory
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

    # Flush DNS resolver cache cleanly without restarting networking services
    try {
        & ipconfig /flushdns | Out-Null
        if ($LASTEXITCODE -eq 0) { $dnsStatus = "Flushed cleanly" } else { $dnsStatus = "Skipped/Code $LASTEXITCODE" }
    } catch {
        $dnsStatus = "Unavailable"
    }

    $osMemAfter = $null
    try { $osMemAfter = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop } catch {}
    $ramAfterKB = if ($osMemAfter) { [double]$osMemAfter.FreePhysicalMemory } else { $ramBeforeKB }
    if ($totalRamKB -gt 0) {
        $ramAfterPct = [math]::Round((($totalRamKB - $ramAfterKB) / $totalRamKB) * 100, 0)
    }

    Write-Host "      -> RAM: $ramActionNote" -ForegroundColor Green
    Write-Host "      -> Stale Temp Cleaned (>24h): $cleanedMB MB ($removedFiles removed, $skippedFiles locked/skipped)" -ForegroundColor Green
    Write-Host "      -> DNS Cache: $dnsStatus" -ForegroundColor Green
} else {
    Write-Host "`n[2/5] Safe Booster skipped (-SkipBoost)." -ForegroundColor Gray
    try {
        $osMemSnap = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $totalSnapKB = [double]$osMemSnap.TotalVisibleMemorySize
        $freeSnapKB = [double]$osMemSnap.FreePhysicalMemory
        if ($totalSnapKB -gt 0) {
            $ramBeforePct = [math]::Round((($totalSnapKB - $freeSnapKB) / $totalSnapKB) * 100, 0)
            $ramAfterPct = $ramBeforePct
        }
    } catch {}
}

# -------------------------
# 3. ESSENTIAL WINDOWS SERVICES HEALTH AUDIT & OPTIONAL RECOVERY (-RestoreServices)
# -------------------------
Write-Host "`n[3/5] Auditing Essential Windows Services (Print Spooler, Audio, Network, Security)..." -ForegroundColor Yellow

$essentialServices = @(
    @{ Name = "Spooler";           Label = "Print Spooler";             ExpectedStart = "Automatic"; MustRun = $true;  RestoreTarget = "Automatic"; RestoreStart = $true  },
    @{ Name = "AudioSrv";          Label = "Windows Audio";             ExpectedStart = "Automatic"; MustRun = $true;  RestoreTarget = "Automatic"; RestoreStart = $true  },
    @{ Name = "Dhcp";              Label = "DHCP Client";               ExpectedStart = "Automatic"; MustRun = $true;  RestoreTarget = "Automatic"; RestoreStart = $true  },
    @{ Name = "Dnscache";          Label = "DNS Client";                ExpectedStart = "Automatic"; MustRun = $true;  RestoreTarget = "Automatic"; RestoreStart = $false },
    @{ Name = "WlanSvc";           Label = "WLAN AutoConfig (Wi-Fi)";   ExpectedStart = "Auto/Manual"; MustRun = $false; RestoreTarget = "";        RestoreStart = $false },
    @{ Name = "LanmanWorkstation"; Label = "Network File Sharing";      ExpectedStart = "Automatic"; MustRun = $true;  RestoreTarget = "Automatic"; RestoreStart = $false },
    @{ Name = "WinDefend";         Label = "Windows Defender Antivirus";ExpectedStart = "Automatic"; MustRun = $true;  RestoreTarget = "";          RestoreStart = $false },
    @{ Name = "wuauserv";          Label = "Windows Update";            ExpectedStart = "Auto/Manual"; MustRun = $false; RestoreTarget = "Manual";  RestoreStart = $false },
    @{ Name = "WSearch";           Label = "Windows Search";            ExpectedStart = "Auto/Manual"; MustRun = $false; RestoreTarget = "Automatic"; RestoreStart = $false },
    @{ Name = "PlugPlay";          Label = "Plug and Play";             ExpectedStart = "Auto/Manual"; MustRun = $true;  RestoreTarget = "";        RestoreStart = $false },
    @{ Name = "bthserv";           Label = "Bluetooth Support";         ExpectedStart = "Auto/Manual"; MustRun = $false; RestoreTarget = "Manual";  RestoreStart = $false }
)

$serviceWarnings = New-Object System.Collections.Generic.List[string]
$restoredActions = New-Object System.Collections.Generic.List[string]
$serviceRowsHtml = ""
$spoolerHealthy = $true

if ($RestoreServices -and -not $isAdmin) {
    $serviceWarnings.Add("-RestoreServices was requested WITHOUT Administrator rights. Re-run PowerShell as Administrator to restore Print Spooler, services, and HKLM startup apps.")
    Write-Host "      -> [!] -RestoreServices needs Administrator rights." -ForegroundColor Yellow
}

foreach ($es in $essentialServices) {
    $svc = $null
    try { $svc = Get-Service -Name $es.Name -ErrorAction Stop } catch {}

    if (-not $svc) {
        $serviceRowsHtml += "<tr><td><b>$(HtmlEncode $es.Label)</b><br><span class='muted'>$(HtmlEncode $es.Name)</span></td><td>N/A</td><td>Not Installed</td><td>$(Get-BadgeHtml -Level 'MUTED' -Text 'NOT PRESENT')</td><td>-</td></tr>"
        continue
    }

    $noteText = "Protected (No changes)"
    $curStart = [string]$svc.StartType
    $curStatus = [string]$svc.Status

    # Optional Recovery mode (ONLY when -RestoreServices is explicitly passed as Admin)
    if ($RestoreServices -and $isAdmin -and $es.RestoreTarget) {
        $needsEnable = ($curStart -eq 'Disabled')
        $needsStart  = ($es.RestoreStart -and $curStatus -ne 'Running')
        if ($needsEnable -or $needsStart) {
            try {
                if ($needsEnable) {
                    Set-Service -Name $es.Name -StartupType $es.RestoreTarget -ErrorAction Stop
                    $restoredActions.Add("Service $($es.Name) ($($es.Label)) startup set to $($es.RestoreTarget)")
                }
                if ($needsStart) {
                    Start-Service -Name $es.Name -ErrorAction Stop
                    $restoredActions.Add("Service $($es.Name) ($($es.Label)) started")
                }
                Start-Sleep -Milliseconds 350
                $svc = Get-Service -Name $es.Name -ErrorAction Stop
                $curStart = [string]$svc.StartType
                $curStatus = [string]$svc.Status
                $noteText = "Restored successfully"
            } catch {
                $noteText = "Restore failed (check permissions/dependencies)"
                $serviceWarnings.Add("Could not automatically restore $($es.Label) ($($es.Name)): $($_.Exception.Message)")
            }
        }
    }

    $sLevel = "GOOD"
    $sBadge = "HEALTHY"
    if ($curStart -eq 'Disabled') {
        $sLevel = if ($es.Name -eq 'Spooler' -or $es.MustRun) { "CRIT" } else { "WARN" }
        $sBadge = "DISABLED"
        if ($es.Name -eq 'Spooler') {
            $spoolerHealthy = $false
            $serviceWarnings.Add("Print Spooler (Spooler) is DISABLED! Printing will not work. Run PowerShell as Admin with: .\fcs.ps1 -RestoreServices")
        } else {
            $serviceWarnings.Add("$($es.Label) ($($es.Name)) is DISABLED. Run .\fcs.ps1 -RestoreServices as Admin to restore.")
        }
    } elseif ($es.MustRun -and $curStatus -ne 'Running') {
        $sLevel = "WARN"
        $sBadge = $curStatus.ToUpperInvariant()
        if ($es.Name -eq 'Spooler') {
            $spoolerHealthy = $false
            $serviceWarnings.Add("Print Spooler (Spooler) is currently $curStatus. Run PowerShell as Admin with: .\fcs.ps1 -RestoreServices")
        } else {
            $serviceWarnings.Add("$($es.Label) ($($es.Name)) is expected Running but is currently $curStatus.")
        }
    } elseif ($curStatus -ne 'Running') {
        $sLevel = "BASIC"
        $sBadge = "READY ($($curStatus.ToUpperInvariant()))"
    }

    $serviceRowsHtml += "<tr>" +
        "<td><b>$(HtmlEncode $es.Label)</b><br><span class='muted'>$(HtmlEncode $es.Name)</span></td>" +
        "<td>$(HtmlEncode $curStart)</td>" +
        "<td>$(HtmlEncode $curStatus)</td>" +
        "<td>$(Get-BadgeHtml -Level $sLevel -Text $sBadge)</td>" +
        "<td>$(HtmlEncode $noteText)</td>" +
        "</tr>"
}

# If -RestoreServices is passed as Admin, also re-enable SysMain if previously disabled by older v1/v2 script
if ($RestoreServices -and $isAdmin) {
    try {
        $sysMain = Get-Service -Name "SysMain" -ErrorAction Stop
        if ([string]$sysMain.StartType -eq 'Disabled') {
            Set-Service -Name "SysMain" -StartupType Automatic -ErrorAction Stop
            Start-Service -Name "SysMain" -ErrorAction SilentlyContinue
            $restoredActions.Add("Service SysMain startup restored to Automatic")
        }
    } catch {}
}

if ($spoolerHealthy) {
    Write-Host "      -> Print Spooler & Core Services Check Complete (Spooler OK)" -ForegroundColor Green
} else {
    Write-Host "      -> [!] Print Spooler needs attention! Run .\fcs.ps1 -RestoreServices as Admin." -ForegroundColor Red
}

# -------------------------
# 4. SAFE STARTUP PROGRAMS AUDIT (+ Optional -RestoreServices / -CleanOptionalJunk)
# -------------------------
Write-Host "`n[4/5] Auditing Startup Programs (Read-Only by default)..." -ForegroundColor Yellow

# Exhaustive protection list: security, drivers, printers, accounting, office/cloud, dev, remote/VPN, CCTV, biometric & active user apps
$protectPattern = 'defender|security|antivirus|kaspersky|avast|avg|norton|mcafee|bitdefender|eset|malwarebytes|realtek|intel|amd|nvidia|synaptics|elan|igfx|waves|dolby|logitech|spool|print|hp|canon|epson|brother|ricoh|xerox|kyocera|zebra|tsc|tvs|tally|busy|marg|zoho|sap|quickbooks|onedrive|teams|zoom|webex|slack|dropbox|gdrive|outlook|whatsapp|skype|adobe|creative|autodesk|blender|vscode|docker|git|anydesk|teamviewer|rustdesk|forti|cisco|vpn|openvpn|wireguard|hikvision|dahua|cpplus|ivms|smartpss|mantra|morpho|startek|rdservice|googleupdate|edgeupdate|steam|discord|spotify'

# Strictly optional junk only (never touched unless -CleanOptionalJunk is explicitly passed)
$optionalBloatPattern = 'ccleaner|cortana|utorrent|bittorrent|driverbooster|advanced systemcare|webadvisor'

# Patterns for legitimate apps to restore in -RestoreServices mode if previously disabled by older tools
$restoreAppPattern = 'onedrive|teams|zoom|webex|skype|dropbox|adobe|print|spool|hp|canon|epson|brother|ricoh|tally|busy|marg|spotify|discord|steam'

$enabledBytes  = [byte[]](2,0,0,0,0,0,0,0,0,0,0,0)
$disabledBytes = [byte[]](3,0,0,0,0,0,0,0,0,0,0,0)

$runTargets = @(
    @{
        Label   = "HKCU"
        RunPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
        AppPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
        NeedAdm = $false
    },
    @{
        Label   = "HKLM-64"
        RunPath = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run"
        AppPath = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
        NeedAdm = $true
    },
    @{
        Label   = "HKLM-32"
        RunPath = "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"
        AppPath = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32"
        NeedAdm = $true
    }
)

$startupRowsHtml = ""
$startupCount = 0
$protectedCount = 0
$optionalFoundCount = 0
$cleanedOptionalNames = @()

foreach ($t in $runTargets) {
    if (-not (Test-Path -LiteralPath $t.RunPath)) { continue }
    $props = @()
    try {
        $props = (Get-ItemProperty -Path $t.RunPath -ErrorAction Stop).PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }
    } catch { continue }

    foreach ($p in $props) {
        $startupCount++
        $entryName = [string]$p.Name
        $entryVal  = [string]$p.Value
        $checkText = ($entryName + " " + $entryVal).ToLowerInvariant()
        $curState  = Get-SafeStartupStatus -ApprovedPath $t.AppPath -Name $entryName

        $isProtected = ($checkText -match $protectPattern)
        $isOptional  = (-not $isProtected) -and ($checkText -match $optionalBloatPattern)

        $category = "User Application"
        $catLevel = "BASIC"
        $actionTaken = "Preserved (Untouched)"

        if ($isProtected) {
            $category = "Protected (Essential/Work/Driver)"
            $catLevel = "GOOD"
            $protectedCount++
        } elseif ($isOptional) {
            $category = "Optional Bloat"
            $catLevel = "WARN"
            $optionalFoundCount++
        }

        # Optional Recovery: Re-enable previously disabled legitimate work/printer/user apps
        if ($RestoreServices -and $curState -eq "Disabled" -and ($checkText -match $restoreAppPattern)) {
            if ($t.NeedAdm -and -not $isAdmin) {
                $actionTaken = "Skipped restore (Needs Admin)"
            } else {
                try {
                    if (-not (Test-Path -LiteralPath $t.AppPath)) {
                        New-Item -Path $t.AppPath -Force -ErrorAction Stop | Out-Null
                    }
                    Set-ItemProperty -Path $t.AppPath -Name $entryName -Value $enabledBytes -Type Binary -ErrorAction Stop
                    $curState = "Enabled"
                    $actionTaken = "Re-enabled by -RestoreServices"
                    $restoredActions.Add("Startup app '$entryName' ($($t.Label)) re-enabled")
                } catch {
                    $actionTaken = "Restore failed"
                }
            }
        } elseif ($CleanOptionalJunk -and $isOptional -and $curState -eq "Enabled") {
            # Opt-in cleanup ONLY for strictly optional bloat (never protected apps!)
            if ($t.NeedAdm -and -not $isAdmin) {
                $actionTaken = "Skipped (Needs Admin)"
            } else {
                try {
                    if (-not (Test-Path -LiteralPath $t.AppPath)) {
                        New-Item -Path $t.AppPath -Force -ErrorAction Stop | Out-Null
                    }
                    Set-ItemProperty -Path $t.AppPath -Name $entryName -Value $disabledBytes -Type Binary -ErrorAction Stop
                    $curState = "Disabled"
                    $actionTaken = "Disabled (-CleanOptionalJunk)"
                    $cleanedOptionalNames += $entryName
                } catch {
                    $actionTaken = "Failed to modify"
                }
            }
        } elseif ($isOptional -and $curState -eq "Enabled") {
            $actionTaken = "Untouched (Use -CleanOptionalJunk to disable)"
        }

        $stateBadge = if ($curState -eq "Enabled") { Get-BadgeHtml -Level "GOOD" -Text "Enabled" } else { Get-BadgeHtml -Level "MUTED" -Text "Disabled" }
        $shortVal = if ($entryVal.Length -gt 70) { $entryVal.Substring(0, 67) + "..." } else { $entryVal }

        $startupRowsHtml += "<tr>" +
            "<td><b>$(HtmlEncode $entryName)</b><br><span class='muted'>$(HtmlEncode $t.Label)</span></td>" +
            "<td>$(Get-BadgeHtml -Level $catLevel -Text $category)</td>" +
            "<td>$stateBadge</td>" +
            "<td>$(HtmlEncode $actionTaken)<br><span class='muted'>$(HtmlEncode $shortVal)</span></td>" +
            "</tr>"
    }
}

# Also check StartupApproved keys directly during -RestoreServices for disabled work apps not in Run enumeration
if ($RestoreServices) {
    foreach ($t in $runTargets) {
        if ($t.NeedAdm -and -not $isAdmin) { continue }
        if (-not (Test-Path -LiteralPath $t.AppPath)) { continue }
        try {
            $appProps = (Get-ItemProperty -Path $t.AppPath -ErrorAction Stop).PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }
            foreach ($ap in $appProps) {
                $apName = [string]$ap.Name
                $bytes = $ap.Value
                if ($bytes -is [byte[]] -and $bytes.Length -ge 1 -and (($bytes[0] -band 1) -eq 1)) {
                    if ($apName.ToLowerInvariant() -match $restoreAppPattern) {
                        Set-ItemProperty -Path $t.AppPath -Name $apName -Value $enabledBytes -Type Binary -ErrorAction SilentlyContinue
                        $msg = "StartupApproved '$apName' ($($t.Label)) re-enabled"
                        if ($restoredActions -notcontains $msg -and -not ($restoredActions | Where-Object { $_ -like "*'$apName'*" })) {
                            $restoredActions.Add($msg)
                        }
                    }
                }
            }
        } catch {}
    }
}

if (-not $startupRowsHtml) {
    $startupRowsHtml = "<tr><td colspan='4' class='muted'>No registry Run startup items detected.</td></tr>"
}

Write-Host "      -> Startup Entries Audited: $startupCount ($protectedCount Protected, $optionalFoundCount Optional Bloat)" -ForegroundColor Green
if ($CleanOptionalJunk) {
    $cTxt = if ($cleanedOptionalNames.Count -gt 0) { $cleanedOptionalNames -join ", " } else { "None needed" }
    Write-Host "      -> Opt-In Cleanup Disabled: $cTxt" -ForegroundColor Green
} else {
    Write-Host "      -> Zero startup apps or Windows services were disabled." -ForegroundColor Green
}
if ($restoredActions.Count -gt 0) {
    Write-Host "      -> Recovery Restored ($($restoredActions.Count)): $($restoredActions -join '; ')" -ForegroundColor Cyan
}

# -------------------------
# 5. GENERATE CLEAN BRANDED HTML REPORT
# -------------------------
Write-Host "`n[5/5] Generating Report..." -ForegroundColor Yellow

$dateStr = Get-Date -Format "dd-MMM-yyyy hh:mm tt"
$fileStamp = Get-Date -Format "yyyyMMdd_HHmm"
$biosSN = if ($bios -and $bios.SerialNumber) { ([string]$bios.SerialNumber).Trim() } else { "" }
$safeSN = Get-SafeSerialForFile -Serial $biosSN -Fallback $env:COMPUTERNAME
$targetDir = Get-SafeReportDirectory -CustomDir $ReportDir
$reportPath = Join-Path $targetDir "FCS_Report_${safeSN}_${fileStamp}.html"

$allWarnings = @()
foreach ($w in $serviceWarnings) { $allWarnings += $w }
foreach ($w in $storageWarnings) { $allWarnings += $w }
foreach ($w in $systemAdvisories) { $allWarnings += $w }

$warningsHtml = ""
if ($allWarnings.Count -gt 0) {
    $wItems = ($allWarnings | ForEach-Object { "<li>$(HtmlEncode $_)</li>" }) -join ""
    $warningsHtml = "<div class='warn-box'><b>Actionable Advisories &amp; Warnings:</b><ul>$wItems</ul></div>"
}

$restoredHtml = ""
if ($restoredActions.Count -gt 0) {
    $rItems = ($restoredActions | ForEach-Object { "<li>$(HtmlEncode $_)</li>" }) -join ""
    $restoredHtml = "<div class='ok-box'><b>Recovery Actions Applied (-RestoreServices):</b><ul>$rItems</ul></div>"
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
$spoolBadge = if ($spoolerHealthy) { Get-BadgeHtml -Level "GOOD" -Text "Print Spooler OK" } else { Get-BadgeHtml -Level "CRIT" -Text "Print Spooler Issue" }
$optSummary = if ($CleanOptionalJunk) {
    if ($cleanedOptionalNames.Count -gt 0) { "Opt-in disabled: " + ($cleanedOptionalNames -join ", ") } else { "Opt-in enabled; no optional bloat needed disabling." }
} else {
    "Read-only audit ($startupCount entries checked, 0 modified - all active apps preserved)."
}

$html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<title>$(HtmlEncode $Company) - Service-Safe Diagnostic Report v$ToolVer</title>
<style>
  body { font-family: 'Segoe UI', Arial, sans-serif; background: #f1f5f9; color: #0f172a; margin: 0; padding: 18px; }
  .box { max-width: 960px; margin: auto; background: #fff; border-radius: 10px; overflow: hidden; box-shadow: 0 4px 16px rgba(15,23,42,0.12); }
  .hdr { background: #0B1F3A; color: #fff; padding: 20px 26px; }
  .hdr h1 { margin: 0; font-size: 22px; letter-spacing: 0.4px; }
  .hdr p { margin: 4px 0 0; font-size: 12px; color: #cbd5e1; }
  .sec { padding: 18px 26px 24px; }
  h2 { font-size: 14px; color: #0B1F3A; border-bottom: 2px solid #e2e8f0; padding-bottom: 6px; margin: 22px 0 10px; text-transform: uppercase; letter-spacing: 0.4px; }
  h2:first-child { margin-top: 0; }
  table { width: 100%; border-collapse: collapse; margin-bottom: 12px; font-size: 12.5px; }
  th, td { border: 1px solid #cbd5e1; padding: 7px 9px; text-align: left; vertical-align: top; }
  th { background: #e2e8f0; color: #0B1F3A; font-weight: 600; }
  .print-btn { background: #1E90FF; color: #fff; border: none; padding: 9px 16px; border-radius: 6px; cursor: pointer; font-weight: 600; float: right; }
  .badge { display: inline-block; padding: 2px 8px; border-radius: 12px; font-size: 11px; font-weight: 700; white-space: nowrap; }
  .badge-good  { background: #dcfce7; color: #166534; }
  .badge-warn  { background: #fef3c7; color: #92400e; }
  .badge-crit  { background: #fee2e2; color: #991b1b; }
  .badge-basic { background: #e0f2fe; color: #075985; }
  .badge-muted { background: #e2e8f0; color: #334155; }
  .tag-os { background: #0B1F3A; color: #fff; font-size: 10px; padding: 1px 5px; border-radius: 4px; margin-left: 4px; }
  .muted { color: #64748b; font-size: 11.5px; }
  .ok-txt { color: #15803d; font-weight: 600; }
  .err-txt { color: #b91c1c; font-weight: 600; }
  .warn-box { background: #fffbeb; border: 1px solid #f59e0b; border-left: 5px solid #d97706; border-radius: 6px; padding: 10px 14px; margin: 10px 0 14px; font-size: 12.5px; color: #78350f; }
  .warn-box ul, .ok-box ul { margin: 6px 0 0 18px; padding: 0; }
  .ok-box { background: #ecfdf5; border: 1px solid #10b981; border-left: 5px solid #059669; border-radius: 6px; padding: 10px 14px; margin: 10px 0 14px; font-size: 12.5px; color: #065f46; }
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
    <p>Address: $(HtmlEncode $Address) | Tool v$ToolVer (Zero-Disruption &amp; Service-Safe)</p>
  </div>
  <div class="sec">
    <h2>1. System Specifications ($dateStr)</h2>
    <div class="grid-meta">
      <div class="chip">Scan Mode: $adminBadge</div>
      <div class="chip">Services: $spoolBadge</div>
      <div class="chip">Computer: <b>$(HtmlEncode $env:COMPUTERNAME)</b></div>
      <div class="chip">Uptime: <b>$(HtmlEncode $uptimeText)</b></div>
      <div class="chip">Power Plan: <b>$(HtmlEncode $powerPlan)</b></div>
    </div>
    $restoredHtml
    $warningsHtml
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

    <p class="footnote"><b>Top 5 Active Processes by RAM (Read-Only Snapshot - Never Killed):</b></p>
    <table>
      <tr><th>Process</th><th style="width:12%">PID</th><th style="width:16%">Memory</th><th>Description</th></tr>
      $topProcsHtml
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

    <h2>3. Essential Windows Services Health (Print Spooler, Audio, Network &amp; Security)</h2>
    <p class="footnote">Zero services are ever disabled or stopped by this tool. If Print Spooler or any core service shows <b>DISABLED</b>, run PowerShell as Administrator with <b>.\fcs.ps1 -RestoreServices</b>.</p>
    <table>
      <tr>
        <th>Service</th>
        <th style="width:15%">Startup Type</th>
        <th style="width:13%">Status</th>
        <th style="width:16%">Health</th>
        <th>Action / Notes</th>
      </tr>
      $serviceRowsHtml
    </table>

    <h2>4. Zero-Disruption Safe Booster Summary &amp; Startup Programs Audit</h2>
    <table>
      <tr><th style="width:28%">Safety Guarantee</th><td><b>No Windows services disabled, no processes killed, no ClearType/Visual UI overrides.</b></td></tr>
      <tr><th>RAM &amp; Active Apps</th><td>$(HtmlEncode $ramActionNote)<br><span class="muted">Before: $ramBeforePct% used &rarr; After: $ramAfterPct% used | Pagefile: $(HtmlEncode $pagefileText)</span></td></tr>
      <tr><th>Stale Temp Cleaned (&gt;24h)</th><td><b>$cleanedMB MB</b> ($removedFiles files removed, $skippedFiles locked/skipped; System32\spool untouched)</td></tr>
      <tr><th>DNS Cache</th><td>$(HtmlEncode $dnsStatus)</td></tr>
      <tr><th>Startup Audit Mode</th><td>$(HtmlEncode $optSummary)</td></tr>
    </table>

    <table>
      <tr>
        <th>Startup Entry &amp; Scope</th>
        <th style="width:28%">Classification</th>
        <th style="width:12%">State</th>
        <th>Action / Command</th>
      </tr>
      $startupRowsHtml
    </table>

    <h2>5. Interactive Hardware QC Checklist</h2>
    <table>
      <tr><th>Component</th><th style="width:20%">Status</th><th>Remarks</th></tr>
      <tr><td>Display / Dead Pixels</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Keyboard Keys</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Touchpad / Mouse</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Speakers &amp; Audio Jack</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Webcam &amp; Microphone</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>USB Ports &amp; Wi-Fi / BT</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Printer / Print Spooler Test</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Charger &amp; Charging Port</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
      <tr><td>Hinges &amp; Body Condition</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td><td><input type="text" style="width:96%"></td></tr>
    </table>

    <h2>6. Technician Notes</h2>
    <textarea placeholder="Enter repair notes, parts replaced, or customer remarks here..."></textarea>
  </div>
</div>
</body>
</html>
"@

Set-Content -Path $reportPath -Value $html -Encoding UTF8
if (-not $NoOpen) {
    try { Start-Process -FilePath $reportPath } catch {}
}
Write-Host "`nDONE! Report saved to: $reportPath" -ForegroundColor Green
