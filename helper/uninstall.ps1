# Deskbar - Uninstaller (removes helper, startup shortcut & scheduled tasks)

$target = Join-Path $env:LOCALAPPDATA 'VerticalSystemClock'
$startup = [Environment]::GetFolderPath('Startup')

Get-CimInstance Win32_Process -Filter "Name='wscript.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*VerticalSystemClock*start-helper.vbs*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*VerticalSystemClock*sysinfo.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

foreach ($name in @('Deskbar helper.lnk', 'Vertical System Clock helper.lnk')) {
    $lnk = Join-Path $startup $name
    if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue }
}

if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue }
try { $null = & schtasks.exe /Delete /TN 'Deskbar_LibreHardwareMonitor' /F 2>&1 } catch {}
try { $null = & schtasks.exe /Delete /TN 'Deskbar_Helper' /F 2>&1 } catch {}

Write-Host 'Deskbar helper removed.' -ForegroundColor Green