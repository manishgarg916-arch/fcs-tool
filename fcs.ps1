# Friends Computer Solutions - Pure PowerShell 1-Line Diagnostic, Instant Booster & Permanent Booster
# No Python, No ZIP, No Installation required!

$ErrorActionPreference = "SilentlyContinue"
$Company = "Friends Computer Solutions"
$Tagline = "Complete IT Hardware Sales, Repair & Certified Refurbishment"
$Address = "G-5/20, Sector-16, Rohini, Delhi-110089"
$Website = "fcsolutions.in"

Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "   $($Company.ToUpper())" -ForegroundColor White
Write-Host "   Offline Diagnostic + Instant & Permanent Booster" -ForegroundColor Gray
Write-Host "=====================================================" -ForegroundColor Cyan

# ---------------------------------------------------------
# 1. SYSTEM SPECS
# ---------------------------------------------------------
Write-Host "`n[1/4] Scanning System Specs, Storage & Battery..." -ForegroundColor Yellow
$cs = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS$os = Get-CimInstance Win32_OperatingSystem
$cpu = Get-CimInstance Win32_Processor \vert{} Select-Object -First 1$ramGB = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)$ramSticks = (Get-CimInstance Win32_PhysicalMemory | ForEach-Object { "$([math]::Round($_.Capacity/1GB,0))GB ($($_.Speed)MHz)" }) -join ", "

# 2. Internal Storage Health (Excludes USB Pendrives)
$disks = Get-PhysicalDisk | Where-Object { $_.BusType -ne 'USB' }$storageRows = ""
foreach ($d in $disks) {$rel = $d \vert{} Get-StorageReliabilityCounter$wear = if ($null -ne$rel.Wear) { "$(100 -$rel.Wear)%" } else { if ($d.HealthStatus -eq 'Healthy') { "100\% (Good)" } else { $d.HealthStatus } }
    $temp = if ($rel.Temperature) { "$($rel.Temperature) C" } else { "N/A" }
    $sizeGB = [math]::Round($d.Size / 1GB, 1)
    $storageRows += "<tr><td>$($d.FriendlyName)</td><td>$sizeGB GB</td><td>$wear</td><td>$temp</td><td><b>$($d.HealthStatus)</b></td></tr>"
}

# 3. Battery Health (WMI Double-Check)
$bat = Get-CimInstance Win32_Battery \vert{} Select-Object -First 1$batText = "Desktop / AC Powered"
if ($bat) {
    $design = (Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData \vert{} Select-Object -First 1).DesignedCapacity$full = (Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity | Select-Object -First 1).FullChargedCapacity
    if ($design -gt 0 -and$full -gt 0) {
        $pct = [math]::Min(100, [math]::Round(($full / $design) * 100, 1))$lbl = if ($pct -ge 80) { "Good" } elseif ($pct -ge 60) { "Fair (Moderate Wear)" } else { "Poor (Replace Battery)" }
        $batText = "$pct\% -$lbl [$full / $design mWh] (Charge: $($bat.EstimatedChargeRemaining)%)"
    } else {
        $batText = "Charge: $($bat.EstimatedChargeRemaining)% (Wear data unavailable)"
    }
}

# ---------------------------------------------------------
# 2. INSTANT RAM & JUNK BOOSTER (Safe EmptyWorkingSet)
# ---------------------------------------------------------
Write-Host "[2/4] Running Instant RAM & Junk Booster..." -ForegroundColor Yellow
$ramBeforeKB = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class RamBoost {
    [DllImport("psapi.dll")]
    public static extern bool EmptyWorkingSet(IntPtr hProcess);
}
"@ -ErrorAction SilentlyContinue

Get-Process | ForEach-Object {
    try { [RamBoost]::EmptyWorkingSet($_.Handle) | Out-Null } catch {}
}

$cleanedMB = 0
foreach ($tPath in @("$env:TEMP", "C:\Windows\Temp")) {
    if (Test-Path $tPath) {
        $items = Get-ChildItem$tPath -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($item in$items) {
            try {
                $sz = if (!$item.PSIsContainer) {$item.Length } else { 0 }
                Remove-Item $item.FullName -Force -Recurse -ErrorAction SilentlyContinue
                $cleanedMB +=$sz
            } catch {}
        }
    }
}
$cleanedMB = [math]::Round($cleanedMB / 1MB, 1)
ipconfig /flushdns | Out-Null

$ramAfterKB = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory
$freedMB = [math]::Max(0, [math]::Round(($ramAfterKB -$ramBeforeKB) / 1024, 1))
Write-Host "      -> RAM Freed: $freedMB MB \vert{} Junk Cleaned:$cleanedMB MB | DNS Flushed" -ForegroundColor Green

# ---------------------------------------------------------
# 3. PERMANENT BOOSTER (Survives Restart - 100% Safe & Reversible)
# ---------------------------------------------------------
Write-Host "[3/4] Running Permanent Startup & Service Booster..." -ForegroundColor Yellow
$bloat = @("onedrive","teams","skype","spotify","steam","epicgames","discord","utorrent","bittorrent","adobe","ccleaner","cortana","zoom","webex","dropbox","googleupdate","edgeupdate")
$disabledApps = @()$disabledBytes = [byte[]](3,0,0,0,0,0,0,0,0,0,0,0)

foreach ($hive in @("HKCU:", "HKLM:")) {
    $runPath = "$hive\Software\Microsoft\Windows\CurrentVersion\Run"
    $appPath = "$hive\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
    if (Test-Path $runPath) {$props = (Get-ItemProperty $runPath).PSObject.Properties \vert{} Where-Object {$_.Name -notmatch "^PS" }
        foreach ($p in $props) {$check = ($p.Name + " " + $p.Value).ToLower()
            if ($bloat | Where-Object { $check -like "*$_*" }) {
                try {
                    if (!(Test-Path $appPath)) { New-Item -Path$appPath -Force | Out-Null }
                    Set-ItemProperty -Path $appPath -Name $p.Name -Value$disabledBytes -Type Binary -ErrorAction SilentlyContinue
                    if ($disabledApps -notcontains$p.Name) { $disabledApps +=$p.Name }
                } catch {}
            }
        }
    }
}

# Disable Telemetry & SysMain (only if RAM < 8GB) - non-blocking so it never hangs
Start-Process sc.exe -ArgumentList "config DiagTrack start= disabled" -WindowStyle Hidden
Start
