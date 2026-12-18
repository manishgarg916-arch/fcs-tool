# Friends Computer Solutions - Pure PowerShell 1-Line Diagnostic & Speed Suite
# No Python, No ZIP, No Installation required!

$ErrorActionPreference = "SilentlyContinue"
$Company = "Friends Computer Solutions"
$Tagline = "Complete IT Hardware Sales, Repair & Certified Refurbishment"
$Address = "G-5/20, Sector-16, Rohini, Delhi-110089"
$Website = "fcsolutions.in"

Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "   $($Company.ToUpper())" -ForegroundColor White
Write-Host "   Scanning Hardware, Storage & Battery Health..." -ForegroundColor Yellow
Write-Host "=====================================================" -ForegroundColor Cyan

# 1. System Specs
$cs = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS
$os = Get-CimInstance Win32_OperatingSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$ramGB = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
$ramSticks = (Get-CimInstance Win32_PhysicalMemory | ForEach-Object { "$([math]::Round($_.Capacity/1GB,0))GB ($($_.Speed)MHz)" }) -join ", "

# 2. Internal Storage Health (Excludes USB Pendrives)
$disks = Get-PhysicalDisk | Where-Object { $_.BusType -ne 'USB' }
$storageRows = ""
foreach ($d in $disks) {
    $rel = $d | Get-StorageReliabilityCounter
    $wear = if ($null -ne $rel.Wear) { "$(100 - $rel.Wear)%" } else { if ($d.HealthStatus -eq 'Healthy') { "100% (Good)" } else { $d.HealthStatus } }
    $temp = if ($rel.Temperature) { "$($rel.Temperature) C" } else { "N/A" }
    $sizeGB = [math]::Round($d.Size / 1GB, 1)
    $storageRows += "<tr><td>$($d.FriendlyName)</td><td>$sizeGB GB</td><td>$wear</td><td>$temp</td><td><b>$($d.HealthStatus)</b></td></tr>"
}

# 3. Battery Health (WMI Double-Check)
$bat = Get-CimInstance Win32_Battery | Select-Object -First 1
$batText = "Desktop / AC Powered"
if ($bat) {
    $design = (Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData | Select-Object -First 1).DesignedCapacity
    $full = (Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity | Select-Object -First 1).FullChargedCapacity
    if ($design -gt 0 -and $full -gt 0) {
        $pct = [math]::Min(100, [math]::Round(($full / $design) * 100, 1))
        $lbl = if ($pct -ge 80) { "Good" } elseif ($pct -ge 60) { "Fair (Moderate Wear)" } else { "Poor (Replace Battery)" }
        $batText = "$pct% - $lbl [$full / $design mWh] (Charge: $($bat.EstimatedChargeRemaining)%)"
    } else {
        $batText = "Charge: $($bat.EstimatedChargeRemaining)% (Wear data unavailable)"
    }
}

# 4. Safe Instant RAM & Junk Cleanup
$ramBefore = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory
Get-ChildItem "$env:TEMP", "C:\Windows\Temp" -Recurse -Force -ErrorAction SilentlyContinue | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
ipconfig /flushdns | Out-Null

# 5. Safe Permanent Startup Bloatware Optimizer (Reversible in Task Manager)
$bloat = @("onedrive","teams","skype","spotify","steam","epicgames","discord","utorrent","bittorrent","adobe","ccleaner","cortana","zoom","webex","dropbox")
$disabledBytes = [byte[]](3,0,0,0,0,0,0,0,0,0,0,0)
foreach ($hive in @("HKCU:", "HKLM:")) {
    $runPath = "$hive\Software\Microsoft\Windows\CurrentVersion\Run"
    $appPath = "$hive\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
    if (Test-Path $runPath) {
        $props = (Get-ItemProperty $runPath).PSObject.Properties | Where-Object { $_.Name -notmatch "^PS" }
        foreach ($p in $props) {
            $check = ($p.Name + " " + $p.Value).ToLower()
            if ($bloat | Where-Object { $check -like "*$_*" }) {
                if (!(Test-Path $appPath)) { New-Item -Path $appPath -Force | Out-Null }
                Set-ItemProperty -Path $appPath -Name $p.Name -Value $disabledBytes -Type Binary -ErrorAction SilentlyContinue
            }
        }
    }
}

# Disable Telemetry & SysMain (only if RAM < 8GB) with no hanging
Start-Process sc.exe -ArgumentList "config DiagTrack start= disabled" -WindowStyle Hidden
if ($ramGB -lt 7.8) {
    Start-Process sc.exe -ArgumentList "config SysMain start= disabled" -WindowStyle Hidden
}

# Lightweight Visual FX
Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects" -Name "VisualFXSetting" -Value 2 -Type DWord -ErrorAction SilentlyContinue

# 6. Build Clean Branded HTML Report & Open in Browser (Click Print -> Save as PDF)
$dateStr = Get-Date -Format "dd-MMM-yyyy hh:mm tt"
$reportPath = "$env:USERPROFILE\Desktop\FCS_Report_$($bios.SerialNumber -replace '[^a-zA-Z0-9]','').html"

$html = @"
<!DOCTYPE html>
<html>
<head>
<meta charset="UTF-8">
<title>$Company - Diagnostic Report</title>
<style>
  body { font-family: 'Segoe UI', sans-serif; background: #f1f5f9; color: #0f172a; margin: 0; padding: 20px; }
  .box { max-width: 820px; margin: auto; background: #fff; border-radius: 8px; overflow: hidden; box-shadow: 0 4px 12px rgba(0,0,0,0.1); }
  .hdr { background: #14213d; color: #fff; padding: 20px 25px; }
  .hdr h1 { margin: 0; font-size: 22px; }
  .hdr p { margin: 4px 0 0; font-size: 12px; color: #cbd5e1; }
  .sec { padding: 18px 25px; }
  h2 { font-size: 15px; color: #14213d; border-bottom: 2px solid #e2e8f0; padding-bottom: 5px; margin-top: 0; }
  table { width: 100%; border-collapse: collapse; margin-bottom: 18px; font-size: 13px; }
  th, td { border: 1px solid #cbd5e1; padding: 7px 10px; text-align: left; }
  th { background: #e2e8f0; color: #14213d; }
  .print-btn { background: #0284c7; color: #fff; border: none; padding: 10px 18px; border-radius: 5px; cursor: pointer; font-weight: bold; float: right; }
  @media print { .print-btn { display: none; } body { padding: 0; background: #fff; } .box { box-shadow: none; } }
</style>
</head>
<body>
<div class="box">
  <div class="hdr">
    <button class="print-btn" onclick="window.print()">Print / Save as PDF</button>
    <h1>$($Company.ToUpper())</h1>
    <p>$Tagline | $Website</p>
    <p>Address: $Address</p>
  </div>
  <div class="sec">
    <h2>1. SYSTEM SPECIFICATIONS ($dateStr)</h2>
    <table>
      <tr><th style="width:32%">Device Model</th><td>$($cs.Manufacturer) $($cs.Model)</td></tr>
      <tr><th>Serial Number</th><td>$($bios.SerialNumber)</td></tr>
      <tr><th>Processor (CPU)</th><td>$($cpu.Name)</td></tr>
      <tr><th>Memory (RAM)</th><td>$ramGB GB [$ramSticks]</td></tr>
      <tr><th>Operating System</th><td>$($os.Caption) (Build $($os.BuildNumber))</td></tr>
      <tr><th>Battery Health</th><td>$batText</td></tr>
    </table>
    <h2>2. INTERNAL STORAGE (SSD / HDD) HEALTH</h2>
    <table>
      <tr><th>Drive Model</th><th>Capacity</th><th>Health</th><th>Temp</th><th>Status</th></tr>
      $storageRows
    </table>
    <h2>3. INTERACTIVE HARDWARE QC CHECKLIST</h2>
    <table>
      <tr><th>Component</th><th>Status</th></tr>
      <tr><td>Display / Dead Pixels</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td></tr>
      <tr><td>Keyboard Keys</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td></tr>
      <tr><td>Touchpad / Mouse</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td></tr>
      <tr><td>Speakers &amp; Audio</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td></tr>
      <tr><td>Webcam &amp; Microphone</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td></tr>
      <tr><td>USB Ports &amp; Wi-Fi</td><td><select><option>PASS</option><option>FAIL</option><option>N/A</option></select></td></tr>
    </table>
  </div>
</div>
</body>
</html>
"@

Set-Content -Path $reportPath -Value $html -Encoding UTF8
Start-Process $reportPath
Write-Host "`nDONE! Report opened & PC Speed/Startup optimized." -ForegroundColor Green