# Deskbar - One-Click Setup (fast, error-resilient)
# 1) Unblocks extracted files (handles spaces, Turkish chars, apostrophes)
# 2) Installs & verifies local helper (127.0.0.1:47811) - non-fatal on error
# 3) Auto-installs & configures LibreHardwareMonitor (Port 8085) - no double-UAC hang
# 4) Finds Wallpaper Engine (HKCU + HKLM + libraryfolders.vdf + C..G) and loads Deskbar

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path

# Block running directly from inside WinRAR / 7-Zip / Windows ZIP Explorer temp folder
if ($root -match '\\Rar\$|\\7z[OE]|\\Temp\d+_|\.zip\\|\.rar\\') {
    Write-Host ""
    Write-Host "==============================================================" -ForegroundColor Red
    Write-Host " ERROR: You opened Deskbar from inside a ZIP / RAR archive!" -ForegroundColor Red
    Write-Host ""
    Write-Host " Please EXTRACT all files to a normal folder first" -ForegroundColor Yellow
    Write-Host " (e.g. Desktop\Deskbar), then run SETUP.cmd from there." -ForegroundColor Yellow
    Write-Host "==============================================================" -ForegroundColor Red
    exit 1
}
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

function Test-LocalPort([int]$Port, [int]$TimeoutMs = 200) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect('127.0.0.1', $Port, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne($TimeoutMs, $false) -and $c.Connected) { return $true }
        return $false
    } catch { return $false } finally { $c.Close() }
}

Write-Host ""
Write-Host "=== Deskbar Setup ===" -ForegroundColor Cyan
if ($isAdmin) {
    Write-Host "Running with Administrator privileges." -ForegroundColor DarkGray
} else {
    Write-Host "Running in standard user mode (LHM auto-start task requires Admin)." -ForegroundColor DarkGray
}

# 0. Unblock files downloaded from browser/Discord
try {
    Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue |
        Unblock-File -ErrorAction SilentlyContinue
} catch {}

# Check required files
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
    Write-Host "Extract the ENTIRE ZIP before running SETUP.cmd." -ForegroundColor Yellow
    exit 1
}

# 1. Install helper (isolated)
Write-Host "[1/4] Installing local system helper..." -ForegroundColor Yellow
try {
    $helperInstaller = Join-Path $root 'helper\install.ps1'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $helperInstaller
    $helperOk = $false
    for ($i = 0; $i -lt 12; $i++) {
        if (Test-LocalPort 47811 200) { $helperOk = $true; break }
        Start-Sleep -Milliseconds 300
    }
    if ($helperOk) {
        Write-Host "      OK: Helper live at 127.0.0.1:47811" -ForegroundColor Green
    } else {
        Write-Host "      WARN: Helper did not respond yet. Log: $env:LOCALAPPDATA\VerticalSystemClock\helper.log" -ForegroundColor Yellow
    }
} catch {
    Write-Host "      WARN: Helper step failed: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "            Continuing with Wallpaper Engine setup..." -ForegroundColor Gray
}

# 2. Auto-install & configure LibreHardwareMonitor (fast TCP check, no double-UAC hang!)
Write-Host "[2/4] Setting up LibreHardwareMonitor (Port 8085)..." -ForegroundColor Yellow
$lhmLive = Test-LocalPort 8085 200

if ($lhmLive) {
    Write-Host "      OK: LibreHardwareMonitor already live on port 8085." -ForegroundColor Green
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
        Write-Host "      Installing LibreHardwareMonitor via winget..." -ForegroundColor Gray
        try {
            $null = & winget install LibreHardwareMonitor.LibreHardwareMonitor --accept-package-agreements --accept-source-agreements --silent 2>&1
            Start-Sleep -Milliseconds 500
            $lhmExe = Find-LhmExe
        } catch {
            Write-Host "      WARN: winget install failed: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    if ($lhmExe) {
        $lhmDir = Split-Path -Parent $lhmExe
        $lhmCfg = Join-Path $lhmDir 'LibreHardwareMonitor.config'

        # Stop running instance briefly so it doesn't overwrite our config on exit
        $runningLhm = Get-Process -Name 'LibreHardwareMonitor' -ErrorAction SilentlyContinue
        if ($runningLhm) {
            try { $runningLhm | Stop-Process -Force -ErrorAction Stop; Start-Sleep -Milliseconds 400 } catch {}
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
            Write-Host "      OK: Configured Remote Web Server (127.0.0.1:8085, minimized)." -ForegroundColor Green
        } catch {
            Write-Host "      WARN: Could not write LHM config (set manually: Options -> Remote Web Server -> 8085 -> Run)." -ForegroundColor Yellow
        }

        # Register logon task & launch LHM cleanly (NO hidden double-UAC -Wait hang!)
        $taskName = 'Deskbar_LibreHardwareMonitor'
        if ($isAdmin) {
            try {
                $null = & schtasks.exe /Create /F /SC ONLOGON /RL HIGHEST /TN $taskName /TR "`"$lhmExe`"" 2>&1
                Start-Process -FilePath $lhmExe -WorkingDirectory $lhmDir -WindowStyle Minimized
                Write-Host "      OK: Registered auto-start task ($taskName) & launched LHM." -ForegroundColor Green
            } catch {
                Write-Host "      WARN: Could not register task: $($_.Exception.Message)" -ForegroundColor Yellow
            }
        } else {
            try {
                Write-Host "      Launching LHM (approve UAC prompt if shown)..." -ForegroundColor Gray
                Start-Process -FilePath $lhmExe -WorkingDirectory $lhmDir -Verb RunAs -ErrorAction Stop
            } catch {
                Write-Host "      WARN: Elevation cancelled. Re-run SETUP.cmd as Admin for auto-start." -ForegroundColor Yellow
            }
        }

        # Fast non-blocking port poll (max ~6 seconds, visible progress!)
        Write-Host -NoNewline "      Waiting for port 8085" -ForegroundColor Gray
        for ($i = 0; $i -lt 15; $i++) {
            if (Test-LocalPort 8085 200) { $lhmLive = $true; break }
            Write-Host -NoNewline "." -ForegroundColor Gray
            Start-Sleep -Milliseconds 400
        }
        Write-Host ""
        if ($lhmLive) {
            Write-Host "      OK: LibreHardwareMonitor live on port 8085!" -ForegroundColor Green
        } else {
            Write-Host "      INFO: LHM is starting in the background (sensors will appear automatically)." -ForegroundColor Yellow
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
            Start-Sleep -Milliseconds 1000
            & $weExe -control openWallpaper -file (($dst -replace '\\', '/') + '/index.html')
            Write-Host "      OK: Loaded Deskbar in Wallpaper Engine!" -ForegroundColor Green
        } else {
            Write-Host ""
            Write-Host "Open Wallpaper Engine -> Installed -> Deskbar -> OK." -ForegroundColor Cyan
        }
    } catch {
        Write-Host "      ERROR: Could not copy wallpaper files: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "      Pick wallpaper\index.html manually inside Wallpaper Engine." -ForegroundColor Yellow
    }
} else {
    Write-Host "      WARN: Wallpaper Engine installation was not found automatically." -ForegroundColor Yellow
    Write-Host "      Open Wallpaper Engine -> Open Wallpaper -> Open from File:" -ForegroundColor Cyan
    Write-Host "      $(Join-Path $root 'wallpaper\index.html')" -ForegroundColor White
}

Write-Host ""
Write-Host "Tip: Set Wallpaper Engine -> Settings -> Performance -> FPS to 60 or 144." -ForegroundColor Gray
Write-Host "     (Keep 'Other application fullscreen' = Pause so games lose ~0 FPS.)" -ForegroundColor Gray
Write-Host ""
Write-Host "Done!" -ForegroundColor Green
