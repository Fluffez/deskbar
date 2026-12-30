# Deskbar - One-Click Setup (error-resilient)
# 1) Unblocks extracted files (handles spaces, Turkish chars, apostrophes)
# 2) Installs & verifies local helper (127.0.0.1:47811) - non-fatal on error
# 3) Auto-installs & configures LibreHardwareMonitor (Port 8085) - non-fatal on error
# 4) Finds Wallpaper Engine (HKCU + HKLM + libraryfolders.vdf + C..G) and loads Deskbar

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path

Write-Host ""
Write-Host "=== Deskbar Setup ===" -ForegroundColor Cyan

# 0. Unblock files downloaded from browser/Discord (prevents ExecutionPolicy/SmartScreen blocks)
try {
    Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
        Unblock-File -ErrorAction SilentlyContinue
} catch {}

# Check required files before doing anything
$required = @(
    'helper\install.ps1',
    'helper\sysinfo.ps1',
    'helper\start-helper.vbs',
    'wallpaper\index.html',
    'wallpaper\project.json',
    'wallpaper\theme.css',
    'wallpaper\theme.js'
)
$missing = $required | Where-Object { -not (Test-Path -LiteralPath (Join-Path $root $_)) }
if ($missing) {
    Write-Host "ERROR: Missing files in extracted folder:" -ForegroundColor Red
    $missing | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    Write-Host "Make sure you extracted the ENTIRE ZIP before running SETUP.cmd." -ForegroundColor Yellow
    exit 1
}

# 1. Install helper (isolated try/catch so a helper failure never stops wallpaper install)
Write-Host "[1/4] Installing local system helper..." -ForegroundColor Yellow
try {
    $helperInstaller = Join-Path $root 'helper\install.ps1'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $helperInstaller
    $helperOk = $false
    try {
        $null = Invoke-RestMethod -Uri 'http://127.0.0.1:47811/stats' -TimeoutSec 4 -ErrorAction Stop
        $helperOk = $true
    } catch {}
    if ($helperOk) {
        Write-Host "      OK: Helper verified at http://127.0.0.1:47811/stats" -ForegroundColor Green
    } else {
        Write-Host "      WARN: Helper did not respond yet. Log: $env:LOCALAPPDATA\VerticalSystemClock\helper.log" -ForegroundColor Yellow
    }
} catch {
    Write-Host "      WARN: Helper step had an error: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "            Continuing with Wallpaper Engine setup..." -ForegroundColor Gray
}

# 2. Auto-install & configure LibreHardwareMonitor (optional, non-fatal)
Write-Host "[2/4] Setting up LibreHardwareMonitor (Port 8085)..." -ForegroundColor Yellow
$lhmLive = $false
try {
    $null = Invoke-RestMethod -Uri 'http://127.0.0.1:8085/data.json' -TimeoutSec 2 -ErrorAction Stop
    $lhmLive = $true
} catch {}

if ($lhmLive) {
    Write-Host "      OK: LibreHardwareMonitor already running on port 8085." -ForegroundColor Green
} else {
    function Find-LhmExe {
        $direct = @(
            "$env:ProgramFiles\LibreHardwareMonitor\LibreHardwareMonitor.exe",
            "${env:ProgramFiles(x86)}\LibreHardwareMonitor\LibreHardwareMonitor.exe",
            "$env:LOCALAPPDATA\Programs\LibreHardwareMonitor\LibreHardwareMonitor.exe"
        )
        foreach ($p in $direct) {
            if ($p -and (Test-Path -LiteralPath $p)) { return $p }
        }
        $wgRoot = "$env:LOCALAPPDATA\Microsoft\WinGet\Packages"
        if (Test-Path -LiteralPath $wgRoot) {
            $hit = Get-ChildItem -LiteralPath $wgRoot -Directory -Filter '*LibreHardwareMonitor*' -ErrorAction SilentlyContinue |
                ForEach-Object { Join-Path $_.FullName 'LibreHardwareMonitor.exe' } |
                Where-Object { Test-Path -LiteralPath $_ } |
                Select-Object -First 1
            if ($hit) { return $hit }
        }
        return $null
    }

    $lhmExe = Find-LhmExe
    if (-not $lhmExe -and (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Host "      Installing via winget (please wait)..." -ForegroundColor Gray
        try {
            $null = & winget install LibreHardwareMonitor.LibreHardwareMonitor --accept-package-agreements --accept-source-agreements --silent 2>&1
            Start-Sleep -Milliseconds 800
            $lhmExe = Find-LhmExe
        } catch {
            Write-Host "      WARN: winget install failed: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    if ($lhmExe) {
        $lhmDir = Split-Path -Parent $lhmExe
        $lhmCfg = Join-Path $lhmDir 'LibreHardwareMonitor.config'

        $runningLhm = Get-Process -Name 'LibreHardwareMonitor' -ErrorAction SilentlyContinue
        if ($runningLhm) {
            try { $runningLhm | Stop-Process -Force -ErrorAction Stop; Start-Sleep -Milliseconds 600 } catch {}
        }

        try {
            if (Test-Path -LiteralPath $lhmCfg) {
                [xml]$xml = Get-Content -LiteralPath $lhmCfg -Raw -ErrorAction Stop
            } else {
                [xml]$xml = '<?xml version="1.0" encoding="utf-8"?><configuration><appSettings /></configuration>'
            }
            $appSettings = $xml.configuration.appSettings
            if (-not $appSettings) {
                $appSettings = $xml.CreateElement('appSettings')
                $xml.configuration.AppendChild($appSettings) | Out-Null
            }
            $desired = @{
                'runWebServerMenuItem' = 'true'
                'listenerPort'         = '8085'
                'listenerIp'           = '127.0.0.1'
                'startMinMenuItem'     = 'true'
                'minTrayMenuItem'      = 'true'
                'startupMenuItem'      = 'true'
            }
            foreach ($k in $desired.Keys) {
                $node = $appSettings.SelectSingleNode("add[@key='$k']")
                if ($node) {
                    $node.SetAttribute('value', $desired[$k])
                } else {
                    $add = $xml.CreateElement('add')
                    $add.SetAttribute('key', $k)
                    $add.SetAttribute('value', $desired[$k])
                    $appSettings.AppendChild($add) | Out-Null
                }
            }
            $xml.Save($lhmCfg)
            Write-Host "      OK: Configured Remote Web Server (127.0.0.1:8085, start minimized)." -ForegroundColor Green
        } catch {
            Write-Host "      WARN: Could not write LHM config (set manually: Options -> Remote Web Server -> 8085 -> Run)." -ForegroundColor Yellow
        }

        # Register a real Windows Scheduled Task so LHM auto-starts elevated at every logon (no manual toggle needed)
        # Uses a single UAC prompt that both registers the task AND starts LHM immediately.
        try {
            $taskName = 'Deskbar_LibreHardwareMonitor'
            $escExe = $lhmExe -replace "'", "''"
            $elevCmd = "schtasks.exe /Create /F /SC ONLOGON /RL HIGHEST /TN '$taskName' /TR '\`"$escExe\`"' | Out-Null; Start-Process -FilePath '$escExe' -WorkingDirectory '$(($lhmDir -replace "'", "''"))'"
            Write-Host "      Registering auto-start task & launching LHM (approve UAC prompt)..." -ForegroundColor Gray
            $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command `"$elevCmd`"" -Verb RunAs -PassThru -Wait -ErrorAction Stop
            for ($i = 0; $i -lt 12; $i++) {
                Start-Sleep -Milliseconds 700
                try {
                    $null = Invoke-RestMethod -Uri 'http://127.0.0.1:8085/data.json' -TimeoutSec 2 -ErrorAction Stop
                    $lhmLive = $true
                    break
                } catch {}
            }
            if ($lhmLive) {
                Write-Host "      OK: LibreHardwareMonitor live on port 8085 & auto-starts at every login!" -ForegroundColor Green
            } else {
                Write-Host "      INFO: Task registered and LHM launched. Check Options -> Remote Web Server -> Run if sensors stay empty." -ForegroundColor Yellow
            }
        } catch {
            Write-Host "      WARN: UAC prompt cancelled or failed. You can start LibreHardwareMonitor as Admin later." -ForegroundColor Yellow
        }
    } else {
        Write-Host "      SKIP: winget unavailable or LHM install skipped (optional for temps/fans)." -ForegroundColor Yellow
    }
}

# 3. Detect Wallpaper Engine via HKCU + HKLM + libraryfolders.vdf + common drives
Write-Host "[3/4] Detecting Wallpaper Engine..." -ForegroundColor Yellow
$steamRoots = @()
foreach ($rk in @(
    @{ Path = 'HKCU:\Software\Valve\Steam'; Name = 'SteamPath' },
    @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam'; Name = 'InstallPath' },
    @{ Path = 'HKLM:\SOFTWARE\Valve\Steam'; Name = 'InstallPath' }
)) {
    try {
        $val = (Get-ItemProperty -Path $rk.Path -Name $rk.Name -ErrorAction SilentlyContinue).($rk.Name)
        if ($val) { $steamRoots += ($val -replace '/', '\') }
    } catch {}
}
$steamRoots += @(
    'C:\Program Files (x86)\Steam',
    'C:\Program Files\Steam',
    'D:\Steam', 'D:\SteamLibrary',
    'E:\Steam', 'E:\SteamLibrary',
    'F:\Steam', 'F:\SteamLibrary',
    'G:\Steam', 'G:\SteamLibrary'
)

$candidates = @()
foreach ($sr in ($steamRoots | Select-Object -Unique)) {
    if (-not $sr -or -not (Test-Path -LiteralPath $sr)) { continue }
    $candidates += Join-Path $sr 'steamapps\common\wallpaper_engine'
    $vdf = Join-Path $sr 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $vdf) {
        $matches = Select-String -LiteralPath $vdf -Pattern '"path"\s+"([^"]+)"' -AllMatches -ErrorAction SilentlyContinue
        foreach ($m in $matches.Matches) {
            $lib = $m.Groups[1].Value -replace '\\\\', '\'
            $candidates += Join-Path $lib 'steamapps\common\wallpaper_engine'
        }
    }
}

$weRoot = $candidates | Select-Object -Unique |
    Where-Object { (Test-Path -LiteralPath (Join-Path $_ 'wallpaper64.exe')) -or (Test-Path -LiteralPath (Join-Path $_ 'wallpaper32.exe')) } |
    Select-Object -First 1

# 4. Copy & reload wallpaper
Write-Host "[4/4] Installing Deskbar wallpaper..." -ForegroundColor Yellow
if ($weRoot) {
    try {
        $dst = Join-Path $weRoot 'projects\myprojects\deskbar'
        New-Item -ItemType Directory -Force -Path $dst | Out-Null
        Copy-Item -Path (Join-Path $root 'wallpaper\*') -Destination $dst -Recurse -Force -ErrorAction Stop
        Write-Host "      OK: Installed to $dst" -ForegroundColor Green

        $weExe = Join-Path $weRoot 'wallpaper64.exe'
        if (-not (Test-Path -LiteralPath $weExe)) { $weExe = Join-Path $weRoot 'wallpaper32.exe' }

        if (Get-Process -Name 'wallpaper64','wallpaper32' -ErrorAction SilentlyContinue) {
            Get-Process -Name 'webwallpaper64','webwallpaper32' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 1200
            & $weExe -control openWallpaper -file (($dst -replace '\\', '/') + '/index.html')
            Write-Host "      OK: Loaded Deskbar in Wallpaper Engine!" -ForegroundColor Green
        } else {
            Write-Host ""
            Write-Host "Open Wallpaper Engine -> Installed -> Deskbar -> OK." -ForegroundColor Cyan
        }
    } catch {
        Write-Host "      ERROR: Could not copy wallpaper files: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "      Try running SETUP.cmd as Administrator or pick wallpaper\index.html manually in Wallpaper Engine." -ForegroundColor Yellow
    }
} else {
    Write-Host "      WARN: Wallpaper Engine installation was not found automatically." -ForegroundColor Yellow
    Write-Host "      Open Wallpaper Engine -> Open Wallpaper -> Open from File:" -ForegroundColor Cyan
    Write-Host "      $(Join-Path $root 'wallpaper\index.html')" -ForegroundColor White
}

Write-Host ""
Write-Host "Tip: For smooth animations, set Wallpaper Engine -> Settings -> Performance -> FPS to 60 or 144." -ForegroundColor Gray
Write-Host "     (Keep 'Other application fullscreen' = Pause so games lose ~0 FPS.)" -ForegroundColor Gray
Write-Host ""
Write-Host "Done!" -ForegroundColor Green
