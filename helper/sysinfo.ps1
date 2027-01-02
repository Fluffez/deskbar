# Deskbar - System & Media Helper
# Serves ONLY localhost (127.0.0.1:47811):
#   /stats        -> CPU, RAM, GPU, disks, network, ping, processes, LHM sensors
#   /media-state  -> Fast Windows GSMTC media info (?spotify=1|0) + artKey
#   /media-art    -> Album art bytes directly from the exact GSMTC session (?spotify=1|0)
#   /media        -> Native GSMTC prev / playpause / next (?action=...&spotify=1|0)
#   /seek         -> Native GSMTC seek (?sec=...&spotify=1|0)
#   /geo          -> Native Windows Location Service coords
#   /winbg        -> Static Windows desktop wallpaper
#
# Architecture:
#   - Main thread: fast HTTP listener (never blocked by WMI/Ping/LHM even under FurMark)
#   - Background Runspace: collects WMI, disks, network, ping, processes, and LHM sensors

param([switch]$Once, [int]$Interval = 1, [string]$PingHost = '1.1.1.1', [int]$LhmPort = 8085, [int]$Port = 47811)

$ErrorActionPreference = 'SilentlyContinue'
$logFile = Join-Path $PSScriptRoot 'helper.log'
function Write-Log([string]$msg) {
    try {
        if ((Test-Path $logFile) -and (Get-Item $logFile).Length -gt 200KB) { Remove-Item $logFile -Force }
        Add-Content -Path $logFile -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg"
    } catch {}
}

# Single instance guard
$mutex = New-Object System.Threading.Mutex($false, 'Global\VerticalSysClockMonitor')
$owned = $false
try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $Once -and -not $owned) { exit }

# Shared thread-safe state between HTTP main thread and Stats Runspace
$shared = [hashtable]::Synchronized(@{
    StatsJson = '{"ts":0}'
    Ready     = $false
    WakeGen   = 0
})

# ---------- Background Stats Collector Runspace ----------
$statsScript = {
    param($shared, [int]$Interval, [string]$PingHost, [int]$LhmPort)
    $ErrorActionPreference = 'SilentlyContinue'

    function Num($s) {
        if ("$s" -match '-?\d+(?:[.,]\d+)?') { return [double]($Matches[0] -replace ',', '.') }
        return $null
    }

    # Static system info (read once in background so HTTP starts INSTANTLY)
    $osInfo  = Get-CimInstance Win32_OperatingSystem
    $osName  = ($osInfo.Caption -replace '^Microsoft\s+', '').Trim()
    $cpuName = ((Get-CimInstance Win32_Processor | Select-Object -First 1).Name -replace '\s+', ' ').Trim()
    $gpuName = (Get-CimInstance Win32_VideoController |
                Where-Object { $_.Name -notmatch 'Basic|Virtual|Remote|Parsec|Meta|Mirror' } |
                Sort-Object @{ Expression = { if ($_.Name -match 'NVIDIA|RTX|GTX|Radeon|AMD|Arc') { 0 } else { 1 } } }, @{ Expression = { -([double]$_.AdapterRAM) } } |
                Select-Object -First 1).Name
    $cores   = [int](Get-CimInstance Win32_Processor | Measure-Object NumberOfLogicalProcessors -Sum).Sum

    $fullName  = (Get-LocalUser -Name $env:USERNAME).FullName
    $firstName = if ($fullName) { ($fullName.Trim() -split '\s+')[0] } else { $env:USERNAME }

    # FAST_FIRST_SNAPSHOT: publish basic CPU/RAM/OS immediately before slow Win32_DiskDrive association query
    try {
        $fNow = Get-Date
        $fCpu = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
        $fRamTot = [double]$osInfo.TotalVisibleMemorySize * 1KB
        $fRamFree = [double]$osInfo.FreePhysicalMemory * 1KB
        $shared.StatsJson = (@{
            ts = [long]([DateTimeOffset]$fNow).ToUnixTimeMilliseconds()
            host = $env:COMPUTERNAME; user = $env:USERNAME; name = $firstName
            os = $osName; cpuName = $cpuName; gpuName = $gpuName; cores = $cores
            cpu = $fCpu; gpu = $null; ramTot = $fRamTot; ramUsed = $fRamTot - $fRamFree
            uptime = [int]($fNow - $osInfo.LastBootUpTime).TotalSeconds
            disks = @(); down = 0; up = 0; ping = $null; pingHost = $PingHost
            topCpu = @(); topRam = @(); hw = $null
        } | ConvertTo-Json -Compress)
    } catch {}
    $driveModel = @{}
    foreach ($dd in Get-CimInstance Win32_DiskDrive) {
        foreach ($part in Get-CimAssociatedInstance -InputObject $dd -ResultClassName Win32_DiskPartition) {
            foreach ($ld in Get-CimAssociatedInstance -InputObject $part -ResultClassName Win32_LogicalDisk) {
                $driveModel[$ld.DeviceID] = "$($dd.Model)".Trim()
            }
        }
    }

    $pinger = New-Object System.Net.NetworkInformation.Ping
    $prevRx = $null; $prevTx = $null; $prevT = $null
    $prevCpu = @{}
    $lastHw = $null
    $lastHwAt = [datetime]::MinValue
    $lastLoopAt = Get-Date
    $lastLhmLaunch = [datetime]::MinValue
    $cachedLhmExe = $null

    function Test-PortFast([int]$p) {
        $c = New-Object System.Net.Sockets.TcpClient
        try { return $c.ConnectAsync('127.0.0.1', $p).Wait(600) -and $c.Connected } catch { return $false } finally { $c.Close() }
    }

    function Find-LhmExeFast {
        if ($script:cachedLhmExe -and (Test-Path -LiteralPath $script:cachedLhmExe)) { return $script:cachedLhmExe }
        $roots = @(
            (Join-Path $env:LOCALAPPDATA 'LibreHardwareMonitor'),
            (Join-Path $env:ProgramFiles 'LibreHardwareMonitor'),
            (Join-Path ${env:ProgramFiles(x86)} 'LibreHardwareMonitor'),
            'C:\LibreHardwareMonitor',
            (Join-Path $env:LOCALAPPDATA 'VerticalSystemClock\lhm')
        )
        foreach ($r in $roots) {
            if (-not $r) { continue }
            $cand = Join-Path $r 'LibreHardwareMonitor.exe'
            if (Test-Path -LiteralPath $cand) { $script:cachedLhmExe = $cand; return $cand }
        }
        $wgRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
        if (Test-Path -LiteralPath $wgRoot) {
            $pkg = Get-ChildItem -LiteralPath $wgRoot -Directory -Filter '*LibreHardwareMonitor*' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($pkg) {
                $cand = Join-Path $pkg.FullName 'LibreHardwareMonitor.exe'
                if (Test-Path -LiteralPath $cand) { $script:cachedLhmExe = $cand; return $cand }
            }
        }
        return $null
    }

    function Ensure-LhmRunning {
        if (Test-PortFast $LhmPort) { return }
        if (((Get-Date) - $script:lastLhmLaunch).TotalSeconds -lt 30) { return }
        $proc = Get-Process -Name 'LibreHardwareMonitor' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($proc) { return }
        $exe = Find-LhmExeFast
        if (-not $exe) { return }
        $script:lastLhmLaunch = Get-Date
        try {
            Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe -Parent) -WindowStyle Minimized -ErrorAction SilentlyContinue
        } catch {}
    }

    function Get-CachedLhm {
        if ($lastHw -and ((Get-Date) - $lastHwAt).TotalSeconds -lt 20) { return $lastHw }
        return $null
    }

    function Read-Lhm {
        if (-not (Test-PortFast $LhmPort)) { return (Get-CachedLhm) }
        try { $root = Invoke-RestMethod "http://127.0.0.1:$LhmPort/data.json" -TimeoutSec 3 } catch { return (Get-CachedLhm) }
        if (-not $root) { return (Get-CachedLhm) }

        $sensors = New-Object System.Collections.Generic.List[object]
        $hwNames = @{}
        function Walk($node) {
            if ($node.ImageURL -match 'hardware|cpu|gpu|hdd|ram|chip' -and $node.id -and $node.Text) {
                $hwNames["$($node.id)"] = "$($node.Text)"
            }
            if ($node.Type -and $node.SensorId) { $sensors.Add($node) }
            if ($node.Children) { foreach ($ch in $node.Children) { Walk $ch } }
        }
        Walk $root

        $cpuRx = '^/(intel|amd)cpu/'
        $gpuRx = '^/gpu-(nvidia|amd|intel)/'

        $val = {
            param($idRx, $type, $textRx)
            $hit = $sensors | Where-Object { $_.SensorId -match $idRx -and $_.Type -eq $type -and $_.Text -match $textRx } | Select-Object -First 1
            if ($hit) { return (Num $hit.Value) }
            return $null
        }
        $find = {
            param($idRx, $type, $textRx)
            $sensors | Where-Object { $_.SensorId -match $idRx -and $_.Type -eq $type -and $_.Text -match $textRx }
        }

        $cpuTemp  = & $val $cpuRx 'Temperature' '^(CPU Package|Core \(Tctl/Tdie\)|Core Average)$'
        if ($null -eq $cpuTemp) { $cpuTemp = & $val $cpuRx 'Temperature' 'Package|Tctl|Tdie|Average' }
        $cpuClocks = & $find $cpuRx 'Clock' '^CPU Core #\d+$' | ForEach-Object { Num $_.Value }
        $cpuClock = if ($cpuClocks) { [math]::Round(($cpuClocks | Measure-Object -Average).Average, 0) } else { $null }

        $coreLoad = @{}; $coreTemp = @{}
        foreach ($s in & $find $cpuRx 'Load' '^CPU Core #\d+') {
            $k = [int]([regex]::Match($s.Text, '#(\d+)').Groups[1].Value)
            if (-not $coreLoad.ContainsKey($k)) { $coreLoad[$k] = New-Object System.Collections.Generic.List[double] }
            [void]$coreLoad[$k].Add((Num $s.Value))
        }
        foreach ($s in & $find $cpuRx 'Temperature' '^CPU Core #\d+$') {
            $coreTemp[[int]([regex]::Match($s.Text, '#(\d+)').Groups[1].Value)] = Num $s.Value
        }
        $coreList = @($coreLoad.Keys | Sort-Object | ForEach-Object {
            @{ n = $_; l = [math]::Round(($coreLoad[$_] | Measure-Object -Average).Average, 1); t = $coreTemp[$_] }
        })

        $fans = @($sensors | Where-Object { $_.Type -eq 'Fan' } | ForEach-Object {
            $isGpu = $_.SensorId -match $gpuRx
            $name = if ($isGpu) { 'GPU' } elseif ($_.Text -match '^Fan #(\d+)$') { $Matches[1] } else { $_.Text }
            @{ n = $name; rpm = Num $_.Value; gpu = $isGpu }
        })

        $dimms = & $find '^/memory/dimm/' 'Temperature' '^DIMM #\d+$' | ForEach-Object { Num $_.Value }

        $diskTemps = @{}
        $storTemps = $sensors | Where-Object {
            $_.Type -eq 'Temperature' -and $_.SensorId -match '^/(nvme|ssd|hdd)/' -and $_.Text -notmatch 'Warning|Critical|Limit|Resolution'
        } | Sort-Object { if ($_.Text -match '^(Composite )?Temperature$') { 0 } else { 1 } }
        foreach ($s in $storTemps) {
            $hwId = ($s.SensorId -split '/')[0..2] -join '/'
            $name = $hwNames[$hwId]
            if ($name -and -not $diskTemps.ContainsKey($name)) { $diskTemps[$name] = Num $s.Value }
        }

        $res = @{
            cpuTemp     = $cpuTemp
            cpuClock    = $cpuClock
            cpuPower    = & $val $cpuRx 'Power' '^(CPU Package|Package)$'
            gpuTemp     = & $val $gpuRx 'Temperature' '^GPU Core$'
            gpuHot      = & $val $gpuRx 'Temperature' '^GPU Hot Spot$'
            gpuClock    = & $val $gpuRx 'Clock' '^GPU Core$'
            gpuMemClock = & $val $gpuRx 'Clock' '^GPU Memory$'
            gpuLoad     = & $val $gpuRx 'Load' '^GPU Core$'
            gpuPower    = & $val $gpuRx 'Power' '^(GPU Package|GPU Power|GPU Board Power)$'
            vramUsed    = & $val $gpuRx 'SmallData' '^GPU Memory Used$'
            vramTot     = & $val $gpuRx 'SmallData' '^GPU Memory Total$'
            ramTemp     = if ($dimms) { [math]::Round(($dimms | Measure-Object -Average).Average, 1) } else { $null }
            cores       = $coreList
            fans        = $fans
            diskTemps   = $diskTemps
        }
        $script:lastHw = $res
        $script:lastHwAt = Get-Date
        return $res
    }

    $runs = 0
    while ($true) {
        $now = Get-Date
        $gap = ($now - $lastLoopAt).TotalSeconds
        $lastLoopAt = $now
        if ($gap -gt 20) {
            # PC just resumed from Sleep / Hibernate: clear stale sensor cache & force wake refresh
            $script:lastHw = $null
            $script:lastHwAt = [datetime]::MinValue
            $script:lastLhmLaunch = [datetime]::MinValue
            $shared.WakeGen = [int]$shared.WakeGen + 1
            Ensure-LhmRunning
        } elseif (($runs % 15) -eq 0) {
            # Periodic watchdog: silently bring LHM back if it crashed or closed
            Ensure-LhmRunning
        }

        $cpu = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
        $os = Get-CimInstance Win32_OperatingSystem
        $ramTot  = [double]$os.TotalVisibleMemorySize * 1KB
        $ramFree = [double]$os.FreePhysicalMemory * 1KB
        $uptime  = [int]($now - $os.LastBootUpTime).TotalSeconds

        $lhm = Read-Lhm
        $lastHw = $script:lastHw
        $lastHwAt = $script:lastHwAt

        $gpu = if ($lhm -and $null -ne $lhm.gpuLoad) { [math]::Round($lhm.gpuLoad, 0) } else { $null }
        if ($null -eq $gpu) {
            $gpuSamples = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine |
                          Where-Object { $_.Name -match 'engtype_3D' }
            if ($gpuSamples) { $gpu = [math]::Min(100, ($gpuSamples | Measure-Object UtilizationPercentage -Sum).Sum) }
        }

        $diskPerf = @{}
        Get-CimInstance Win32_PerfFormattedData_PerfDisk_LogicalDisk |
            Where-Object { $_.Name -match '^[A-Z]:$' } |
            ForEach-Object { $diskPerf[$_.Name] = $_ }
        $disks = @(Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | ForEach-Object {
            $perf = $diskPerf[$_.DeviceID]
            $model = $driveModel[$_.DeviceID]
            $temp = if ($lhm -and $model) { $lhm.diskTemps[$model] } else { $null }
            @{
                n = $_.DeviceID; l = $_.VolumeName; t = [double]$_.Size; f = [double]$_.FreeSpace
                r = if ($perf) { [double]$perf.DiskReadBytesPersec } else { 0 }
                w = if ($perf) { [double]$perf.DiskWriteBytesPersec } else { 0 }
                temp = $temp
            }
        })

        $rx = [double]0; $tx = [double]0
        Get-NetAdapterStatistics | ForEach-Object { $rx += $_.ReceivedBytes; $tx += $_.SentBytes }
        $down = 0; $up = 0
        if ($null -ne $prevT) {
            $dtNet = ($now - $prevT).TotalSeconds
            if ($dtNet -gt 0) {
                $down = [math]::Max(0, ($rx - $prevRx) / $dtNet)
                $up   = [math]::Max(0, ($tx - $prevTx) / $dtNet)
            }
        }
        $prevRx = $rx; $prevTx = $tx

        $ping = $null
        try {
            $pr = $pinger.Send($PingHost, 800)
            if ($pr.Status -eq 'Success') { $ping = [int]$pr.RoundtripTime }
        } catch {}

        $dt = if ($null -ne $prevT) { ($now - $prevT).TotalSeconds } else { 0 }
        $prevT = $now
        $curCpu = @{}; $byName = @{}
        foreach ($p in Get-Process) {
            $name = $p.ProcessName
            if ($name -eq 'Idle' -or $name -eq 'System') { continue }
            if (-not $byName.ContainsKey($name)) { $byName[$name] = @{ n = $name; c = 0.0; m = 0.0 } }
            $byName[$name].m += [double]$p.WorkingSet64
            $t = $p.TotalProcessorTime
            if ($t) {
                $curCpu[$p.Id] = $t.TotalSeconds
                if ($dt -gt 0 -and $prevCpu.ContainsKey($p.Id)) {
                    $byName[$name].c += [math]::Max(0, ($t.TotalSeconds - $prevCpu[$p.Id]) / ($dt * $cores) * 100)
                }
            }
        }
        $prevCpu = $curCpu
        $all = $byName.Values
        $topCpu = @($all | Sort-Object { $_.c } -Descending | Select-Object -First 8 | ForEach-Object { @{ n = $_.n; v = [math]::Round($_.c, 1) } })
        $topRam = @($all | Sort-Object { $_.m } -Descending | Select-Object -First 8 | ForEach-Object { @{ n = $_.n; v = $_.m } })

        $data = @{
            ts       = [long]([DateTimeOffset]$now).ToUnixTimeMilliseconds()
            host     = $env:COMPUTERNAME
            user     = $env:USERNAME
            name     = $firstName
            os       = $osName
            cpuName  = $cpuName
            gpuName  = $gpuName
            cores    = $cores
            cpu      = $cpu
            gpu      = $gpu
            ramTot   = $ramTot
            ramUsed  = $ramTot - $ramFree
            uptime   = $uptime
            disks    = $disks
            down     = $down
            up       = $up
            ping     = $ping
            pingHost = $PingHost
            topCpu   = $topCpu
            topRam   = $topRam
            hw       = $lhm
        }
        $shared.StatsJson = ($data | ConvertTo-Json -Compress -Depth 6)
        $shared.Ready = $true
        $runs++
        Start-Sleep -Seconds $Interval
    }
}

# Handle -Once CLI mode cleanly
if ($Once) {
    $ps = [powershell]::Create().AddScript($statsScript).AddArgument($shared).AddArgument($Interval).AddArgument($PingHost).AddArgument($LhmPort)
    $ar = $ps.BeginInvoke()
    $deadline = (Get-Date).AddSeconds(15)
    while (-not $shared.Ready -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    Start-Sleep -Milliseconds ($Interval * 1000 + 250)
    $shared.StatsJson
    $ps.Stop()
    $ps.Dispose()
    exit
}

# ---------- Open HTTP Listener FIRST (zero boot delay!) ----------
$enc = New-Object System.Text.UTF8Encoding($false)
$listener = $null
try {
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()
} catch {
    Write-Log "cannot open port $Port : $_"
    exit 1
}
Write-Log "started on 127.0.0.1:$Port (dual-thread)"

# Start background stats Runspace
$rs = [runspacefactory]::CreateRunspace()
$rs.Open()
$statsPs = [powershell]::Create()
$statsPs.Runspace = $rs
[void]$statsPs.AddScript($statsScript).AddArgument($shared).AddArgument($Interval).AddArgument($PingHost).AddArgument($LhmPort)
$null = $statsPs.BeginInvoke()

# ---------- Fast Native WinRT Media + Location Helpers (Main HTTP Thread) ----------
Add-Type -TypeDefinition @"
using System.Runtime.InteropServices;
public static class MediaKey {
    [DllImport("user32.dll")]
    public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, System.UIntPtr dwExtraInfo);
    public static void Tap(byte vk) {
        keybd_event(vk, 0, 0, System.UIntPtr.Zero);
        keybd_event(vk, 0, 2, System.UIntPtr.Zero);
    }
}
"@ -ErrorAction SilentlyContinue

$script:gsmtcMgr = $null
$script:asTaskGen = $null
$script:cachedArtKey = ''
$script:cachedArtBytes = $null
$script:cachedArtCt = 'image/jpeg'
$script:seenWakeGen = 0

function Init-Gsmtc {
    if ($script:seenWakeGen -ne [int]$shared.WakeGen) {
        $script:seenWakeGen = [int]$shared.WakeGen
        $script:gsmtcMgr = $null
        $script:cachedArtKey = ''
        $script:cachedArtBytes = $null
        Write-Log "wake refresh triggered (gen $($script:seenWakeGen))"
    }
    if ($script:gsmtcMgr) { return }
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType=WindowsRuntime]
        $null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType=WindowsRuntime]
        $null = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType=WindowsRuntime]
        $script:asTaskGen = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
        })[0]
        $op = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()
        $t = $script:asTaskGen.MakeGenericMethod([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]).Invoke($null, @($op))
        $t.Wait(1500) | Out-Null
        $script:gsmtcMgr = $t.Result
    } catch {
        Write-Log "gsmtc init err: $_"
        $script:gsmtcMgr = $null
    }
}
Init-Gsmtc

function Get-TargetMediaSession([string]$mode = 'auto') {
    Init-Gsmtc
    if (-not $script:gsmtcMgr) { return $null }
    try {
        $sessions = @($script:gsmtcMgr.GetSessions())
        if ($sessions.Count -eq 0) { return $null }
        $sp = $sessions | Where-Object { "$($_.SourceAppUserModelId)" -match 'spotify' } | Select-Object -First 1
        $spPlaying = $false
        if ($sp) {
            try { $spPlaying = ($sp.GetPlaybackInfo().PlaybackStatus.ToString() -eq 'Playing') } catch {}
        }
        if ($mode -eq 'spotify') { return $sp }
        if ($mode -eq 'auto') {
            # Priority 1: Spotify whenever it is playing (beats YouTube/browser even if both play)
            if ($spPlaying) { return $sp }
            # Priority 2: Any other actively playing session (YouTube, browser, VLC, etc.)
            foreach ($s in $sessions) {
                try {
                    if ($s.GetPlaybackInfo().PlaybackStatus.ToString() -eq 'Playing') { return $s }
                } catch {}
            }
            # Priority 3: Spotify even if paused, otherwise Windows current session
            if ($sp) { return $sp }
            return $script:gsmtcMgr.GetCurrentSession()
        }
        # mode == 'all': follow whichever app is playing, else current session
        foreach ($s in $sessions) {
            try {
                if ($s.GetPlaybackInfo().PlaybackStatus.ToString() -eq 'Playing') { return $s }
            } catch {}
        }
        return $script:gsmtcMgr.GetCurrentSession()
    } catch {
        return $null
    }
}

function Get-MediaProps($sess) {
    if (-not $sess) { return $null }
    try {
        $pOp = $sess.TryGetMediaPropertiesAsync()
        $pTask = $script:asTaskGen.MakeGenericMethod([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties]).Invoke($null, @($pOp))
        $pTask.Wait(600) | Out-Null
        return $pTask.Result
    } catch { return $null }
}

function Get-MediaStateJson([string]$mode = 'auto') {
    try {
        $sess = Get-TargetMediaSession $mode
        if (-not $sess) { return '{"ok":true,"active":false}' }
        $app = "$($sess.SourceAppUserModelId)"
        $pb = $sess.GetPlaybackInfo()
        $status = "$($pb.PlaybackStatus)"
        $state = if ($status -eq 'Playing') { 1 } elseif ($status -eq 'Paused') { 2 } else { 0 }
        $tl = $sess.GetTimelineProperties()
        $pos = [math]::Max(0, $tl.Position.TotalSeconds)
        $dur = [math]::Max(0, $tl.EndTime.TotalSeconds)
        if ($state -eq 1 -and $tl.LastUpdatedTime) {
            $elapsed = ([DateTimeOffset]::UtcNow - $tl.LastUpdatedTime).TotalSeconds
            if ($elapsed -gt 0 -and $elapsed -lt 3600) { $pos = [math]::Min($dur, $pos + $elapsed) }
        }
        $props = Get-MediaProps $sess
        $title = ''; $artist = ''; $album = ''; $hasArt = $false
        if ($props) {
            $title = "$($props.Title)"
            $artist = "$($props.Artist)"
            if (-not $artist) { $artist = "$($props.AlbumArtist)" }
            $album = "$($props.AlbumTitle)"
            $hasArt = ($null -ne $props.Thumbnail)
        }
        $artKey = if ($hasArt -and ($title -or $album)) { [Convert]::ToBase64String($enc.GetBytes("$app|$title|$artist|$album")) } else { '' }
        return (@{
            ok      = $true
            active  = $true
            app     = $app
            state   = $state
            title   = $title
            artist  = $artist
            album   = $album
            artKey  = $artKey
            pos     = [math]::Round($pos, 2)
            dur     = [math]::Round($dur, 2)
            canSeek = [bool]$pb.Controls.IsPlaybackPositionEnabled
        } | ConvertTo-Json -Compress)
    } catch {
        return '{"ok":false,"active":false}'
    }
}

$script:asStreamMethod = $null
function Get-MediaArtBytes([string]$mode = 'auto') {
    try {
        $sess = Get-TargetMediaSession $mode
        if (-not $sess) { return $null }
        $props = Get-MediaProps $sess
        if (-not $props -or -not $props.Thumbnail) { return $null }
        $key = "$($sess.SourceAppUserModelId)|$($props.Title)|$($props.Artist)|$($props.AlbumTitle)"
        if ($script:cachedArtKey -eq $key -and $script:cachedArtBytes) {
            return @{ bytes = $script:cachedArtBytes; ct = $script:cachedArtCt }
        }
        if (-not $script:asStreamMethod) {
            $script:asStreamMethod = ([System.IO.WindowsRuntimeStreamExtensions].GetMethods() | Where-Object {
                $_.Name -eq 'AsStreamForRead' -and $_.GetParameters().Count -eq 1
            })[0]
        }
        $sOp = $props.Thumbnail.OpenReadAsync()
        $sTask = $script:asTaskGen.MakeGenericMethod([Windows.Storage.Streams.IRandomAccessStreamWithContentType]).Invoke($null, @($sOp))
        $sTask.Wait(800) | Out-Null
        $winStream = $sTask.Result
        if (-not $winStream) { return $null }
        $netStream = $script:asStreamMethod.Invoke($null, @($winStream))
        $ms = New-Object System.IO.MemoryStream
        $netStream.CopyTo($ms)
        $netStream.Dispose()
        $arr = $ms.ToArray()
        $ms.Dispose()
        if ($arr.Length -lt 64 -or $arr.Length -gt 8388608) { return $null }
        $ct = 'image/jpeg'
        if ($arr.Length -gt 8 -and $arr[0] -eq 0x89 -and $arr[1] -eq 0x50) { $ct = 'image/png' }
        elseif ($arr.Length -gt 12 -and $arr[0] -eq 0x52 -and $arr[1] -eq 0x49) { $ct = 'image/webp' }
        $script:cachedArtKey = $key
        $script:cachedArtBytes = $arr
        $script:cachedArtCt = $ct
        return @{ bytes = $arr; ct = $ct }
    } catch {
        return $null
    }
}

function Invoke-MediaSeek([double]$seconds, [string]$mode = 'auto') {
    try {
        $sess = Get-TargetMediaSession $mode
        if (-not $sess) { return $false }
        $tl = $sess.GetTimelineProperties()
        $maxSec = [math]::Max(0, $tl.EndTime.TotalSeconds)
        $clamped = [math]::Max(0, [math]::Min($maxSec, $seconds))
        $ticks = [long]([math]::Round($clamped * 10000000))
        $op2 = $sess.TryChangePlaybackPositionAsync($ticks)
        $t2 = $script:asTaskGen.MakeGenericMethod([bool]).Invoke($null, @($op2))
        $t2.Wait(800) | Out-Null
        return [bool]$t2.Result
    } catch {
        $script:gsmtcMgr = $null
        return $false
    }
}

function Invoke-MediaAction([string]$action, [string]$mode = 'auto') {
    try {
        $sess = Get-TargetMediaSession $mode
        if ($sess) {
            $op = switch ($action) {
                'prev'      { $sess.TrySkipPreviousAsync() }
                'playpause' { $sess.TryTogglePlayPauseAsync() }
                'next'      { $sess.TrySkipNextAsync() }
            }
            if ($op) {
                $tk = $script:asTaskGen.MakeGenericMethod([bool]).Invoke($null, @($op))
                $tk.Wait(800) | Out-Null
                return [bool]$tk.Result
            }
        }
    } catch {}
    if ($mode -ne 'spotify') {
        $vk = switch ($action) { 'prev' { 0xB1 } 'playpause' { 0xB3 } 'next' { 0xB0 } }
        [MediaKey]::Tap([byte]$vk)
        return $true
    }
    return $false
}

$script:winGeo = $null
function Get-WinGeo {
    if ($script:winGeo) { return $script:winGeo }
    try {
        Add-Type -AssemblyName System.Device -ErrorAction SilentlyContinue
        $w = New-Object System.Device.Location.GeoCoordinateWatcher([System.Device.Location.GeoPositionAccuracy]::Default)
        $w.TryStart($false, [TimeSpan]::FromSeconds(2)) | Out-Null
        $deadline = (Get-Date).AddMilliseconds(1800)
        while ($w.Position.Location.IsUnknown -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
        $c = $w.Position.Location
        $w.Stop()
        if (-not $c.IsUnknown) {
            $lat = [math]::Round($c.Latitude, 4).ToString([System.Globalization.CultureInfo]::InvariantCulture)
            $lon = [math]::Round($c.Longitude, 4).ToString([System.Globalization.CultureInfo]::InvariantCulture)
            $script:winGeo = "{`"ok`":true,`"lat`":$lat,`"lon`":$lon}"
            return $script:winGeo
        }
    } catch {}
    return '{"ok":false}'
}

function Send-Response($client) {
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 500
        $buf = New-Object byte[] 4096
        $req = ''
        try { $n = $stream.Read($buf, 0, $buf.Length); $req = [Text.Encoding]::ASCII.GetString($buf, 0, $n) } catch {}
        $cors = "Access-Control-Allow-Origin: *`r`nAccess-Control-Allow-Private-Network: true`r`nAccess-Control-Allow-Methods: GET, OPTIONS`r`nAccess-Control-Allow-Headers: *`r`n"

        if ($req.StartsWith('OPTIONS')) {
            $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 204 No Content`r`n$cors" + "Content-Length: 0`r`nConnection: close`r`n`r`n")
        } elseif ($req -match '^GET /media-state(?:\?([^ ]*))?\b') {
            $q = "$($Matches[1])"
            $m = if ($q -match 'mode=(auto|spotify|all)') { $Matches[1] } elseif ($q -match 'spotify=0') { 'all' } elseif ($q -match 'spotify=1') { 'spotify' } else { 'auto' }
            $payload = $enc.GetBytes((Get-MediaStateJson $m))
            $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8`r`nCache-Control: no-store`r`n$cors" + "Content-Length: $($payload.Length)`r`nConnection: close`r`n`r`n") + $payload
        } elseif ($req -match '^GET /media-art\b') {
            $m = if ($req -match 'mode=(auto|spotify|all)') { $Matches[1] } elseif ($req -match 'spotify=0') { 'all' } elseif ($req -match 'spotify=1') { 'spotify' } else { 'auto' }
            $art = Get-MediaArtBytes $m
            if ($art) {
                $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: $($art.ct)`r`nCache-Control: max-age=120`r`n$cors" + "Content-Length: $($art.bytes.Length)`r`nConnection: close`r`n`r`n") + $art.bytes
            } else {
                $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 404 Not Found`r`n$cors" + "Content-Length: 0`r`nConnection: close`r`n`r`n")
            }
        } elseif ($req -match '^GET /media\?action=(prev|playpause|next)(?:&([^ ]*))?\b') {
            $act = $Matches[1]
            $q = "$($Matches[2])"
            $m = if ($q -match 'mode=(auto|spotify|all)') { $Matches[1] } elseif ($q -match 'spotify=0') { 'all' } elseif ($q -match 'spotify=1') { 'spotify' } else { 'auto' }
            $ok = Invoke-MediaAction $act $m
            $payload = $enc.GetBytes($(if ($ok) { '{"ok":true}' } else { '{"ok":false}' }))
            $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8`r`nCache-Control: no-store`r`n$cors" + "Content-Length: $($payload.Length)`r`nConnection: close`r`n`r`n") + $payload
        } elseif ($req -match '^GET /seek\?sec=([0-9]+(?:\.[0-9]+)?)(?:&([^ ]*))?\b') {
            $secStr = $Matches[1]
            $q = "$($Matches[2])"
            $m = if ($q -match 'mode=(auto|spotify|all)') { $Matches[1] } elseif ($q -match 'spotify=0') { 'all' } elseif ($q -match 'spotify=1') { 'spotify' } else { 'auto' }
            $sec = [double]::Parse($secStr, [System.Globalization.CultureInfo]::InvariantCulture)
            $ok = Invoke-MediaSeek $sec $m
            $payload = $enc.GetBytes($(if ($ok) { '{"ok":true}' } else { '{"ok":false}' }))
            $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8`r`nCache-Control: no-store`r`n$cors" + "Content-Length: $($payload.Length)`r`nConnection: close`r`n`r`n") + $payload
        } elseif ($req -match '^GET /winbg\b') {
            $wpPath = $null
            $tw = Join-Path $env:APPDATA 'Microsoft\Windows\Themes\TranscodedWallpaper'
            if (Test-Path -LiteralPath $tw) { $wpPath = $tw }
            else {
                $regWp = (Get-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name 'WallPaper' -ErrorAction SilentlyContinue).WallPaper
                if ($regWp -and (Test-Path -LiteralPath $regWp)) { $wpPath = $regWp }
            }
            if ($wpPath) {
                $imgBytes = [System.IO.File]::ReadAllBytes($wpPath)
                $ct = 'image/jpeg'
                if ($imgBytes.Length -gt 8 -and $imgBytes[0] -eq 0x89 -and $imgBytes[1] -eq 0x50) { $ct = 'image/png' }
                elseif ($imgBytes.Length -gt 12 -and $imgBytes[0] -eq 0x52 -and $imgBytes[1] -eq 0x49) { $ct = 'image/webp' }
                elseif ($imgBytes.Length -gt 2 -and $imgBytes[0] -eq 0x42 -and $imgBytes[1] -eq 0x4D) { $ct = 'image/bmp' }
                $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: $ct`r`nCache-Control: max-age=300`r`n$cors" + "Content-Length: $($imgBytes.Length)`r`nConnection: close`r`n`r`n") + $imgBytes
            } else {
                $payload = $enc.GetBytes('{"ok":false}')
                $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 404 Not Found`r`nContent-Type: application/json`r`n$cors" + "Content-Length: $($payload.Length)`r`nConnection: close`r`n`r`n") + $payload
            }
        } elseif ($req -match '^GET /geo\b') {
            $payload = $enc.GetBytes((Get-WinGeo))
            $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8`r`nCache-Control: no-store`r`n$cors" + "Content-Length: $($payload.Length)`r`nConnection: close`r`n`r`n") + $payload
        } else {
            $payload = $enc.GetBytes($shared.StatsJson)
            $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8`r`nCache-Control: no-store`r`n$cors" + "Content-Length: $($payload.Length)`r`nConnection: close`r`n`r`n") + $payload
        }

        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
    } catch {} finally { $client.Close() }
}

# Tight 5ms non-blocking HTTP loop (instant media/seek/stats response!)
while ($true) {
    while ($listener.Pending()) { Send-Response $listener.AcceptTcpClient() }
    Start-Sleep -Milliseconds 5
}
