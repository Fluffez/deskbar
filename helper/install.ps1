# Deskbar - Helper installer
# Copies helper to %LOCALAPPDATA%\VerticalSystemClock, starts it, and registers Startup shortcut.

$ErrorActionPreference = 'Stop'
$target = Join-Path $env:LOCALAPPDATA 'VerticalSystemClock'
$startup = [Environment]::GetFolderPath('Startup')
$shortcut = Join-Path $startup 'Deskbar helper.lnk'

# Remove legacy shortcut name if present
$oldShortcut = Join-Path $startup 'Vertical System Clock helper.lnk'
if (Test-Path $oldShortcut) { Remove-Item $oldShortcut -Force -ErrorAction SilentlyContinue }

# Stop running copies (launcher first so it doesn't respawn the helper)
Get-CimInstance Win32_Process -Filter "Name='wscript.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*VerticalSystemClock*start-helper.vbs*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*VerticalSystemClock*sysinfo.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

Start-Sleep -Milliseconds 400

New-Item -ItemType Directory -Force -Path $target | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'sysinfo.ps1'), (Join-Path $PSScriptRoot 'start-helper.vbs') -Destination $target -Force
Get-ChildItem $target -File | Unblock-File -ErrorAction SilentlyContinue

$sh = New-Object -ComObject WScript.Shell
$lnk = $sh.CreateShortcut($shortcut)
$lnk.TargetPath = Join-Path $target 'start-helper.vbs'
$lnk.WorkingDirectory = $target
$lnk.Description = 'Deskbar system telemetry helper'
$lnk.Save()

# Register instant logon Scheduled Task (starts immediately at sign-in, no Startup folder delay)
try {
    $vbsPath = Join-Path $target 'start-helper.vbs'
    $null = & schtasks.exe /Create /F /SC ONLOGON /TN 'Deskbar_Helper' /TR "wscript.exe `"$vbsPath`"" 2>&1
} catch {}

Start-Process -FilePath 'wscript.exe' -ArgumentList "`"$(Join-Path $target 'start-helper.vbs')`"" -WorkingDirectory $target

# Wait up to 8s for helper HTTP endpoint to come up
$ok = $false
for ($i = 0; $i -lt 16; $i++) {
    Start-Sleep -Milliseconds 500
    try {
        $null = Invoke-WebRequest 'http://127.0.0.1:47811/stats' -UseBasicParsing -TimeoutSec 2
        $ok = $true
        break
    } catch {}
}

if ($ok) {
    Write-Host ''
    Write-Host 'OK: helper installed and running (127.0.0.1:47811).' -ForegroundColor Green
} else {
    Write-Host ''
    Write-Host 'WARN: helper installed, waiting for first read (check helper.log if it stays offline).' -ForegroundColor Yellow
}
Write-Host "Folder: $target"
Write-Host 'For temps/fans/clocks, install LibreHardwareMonitor (optional).'
