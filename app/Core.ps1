#requires -version 5.1
<#
=======================================================================
 GameBoost 应用内核 Core.ps1   （只被 GameBoostApp.ps1 点源，不单独运行）
 配置 / 日志 / 图标 / 无焦点浮窗 / 全局热键 / 实时采样
 ffmpeg 探测与下载 / 录屏 / 回放缓冲 / 截图 / 编码器择优
=======================================================================
#>

$Script:AppDir  = Split-Path -Parent $PSCommandPath
if (-not $Script:AppDir) { $Script:AppDir = (Get-Location).Path }
$Script:RootDir = Split-Path -Parent $Script:AppDir
$Script:ToolDir = Join-Path $Script:AppDir 'tools'
$Script:DataDir = if ($env:GB_DATA_DIR) { $env:GB_DATA_DIR } else { Join-Path $env:LOCALAPPDATA 'GameBoost' }
$Script:LogDir  = Join-Path $Script:DataDir 'logs'
$Script:RecDir  = if ($env:GB_REC_DIR) { $env:GB_REC_DIR } else { Join-Path $env:USERPROFILE 'Videos\GameBoost' }
$Script:ReplayDir = Join-Path $Script:DataDir 'replay'
$Script:ConfigFile = Join-Path $Script:DataDir 'app-config.json'
$Script:HotkeyActions = @{}
foreach ($d in @($Script:ToolDir, $Script:DataDir, $Script:LogDir, $Script:RecDir, $Script:ReplayDir)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

# ---------------------------------------------------------------- 日志
function Write-AppLog {
    param([string]$Message, [string]$Level = 'INFO')
    try {
        $line = "{0} [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
        Add-Content -LiteralPath (Join-Path $Script:LogDir 'app.log') -Value $line -Encoding UTF8
        if ($Script:LogBox) { $Script:LogBox.AppendText($line + "`r`n"); $Script:LogBox.ScrollToEnd() }
    } catch {}
}

# ---------------------------------------------------------------- 配置
function Get-DefaultConfig {
    [pscustomobject]@{
        Overlay = [pscustomobject]@{
            Enabled = $true; X = -1; Y = -1; Opacity = 0.88
            ShowPing = $true; ShowGpu = $true; ShowCpu = $true; ShowRam = $true
            ShowRec = $true; ShowGame = $true; ClickThrough = $false
        }
        Recorder = [pscustomobject]@{
            Encoder = 'auto'; Capture = 'auto'
            Fps = 60; Quality = 23; Bitrate = '12M'; Scale = 0
            Audio = $false
            Dir = $Script:RecDir
            Replay = [pscustomobject]@{ Enabled = $false; Seconds = 60 }
        }
        Hotkeys = [pscustomobject]@{
            Enabled = $true; Record = 'F8'; Replay = 'F9'; Overlay = 'F10'; Screenshot = 'F11'; Boost = 'F7'
        }
        Net = [pscustomobject]@{ PingTarget = '223.5.5.5' }
        Ui = [pscustomobject]@{ StartMinimized = $false }
    }
}
function Get-Config {
    $def = Get-DefaultConfig
    if (Test-Path -LiteralPath $Script:ConfigFile) {
        try {
            $raw = Get-Content -LiteralPath $Script:ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $def.PSObject.Properties) {
                if (-not $raw.PSObject.Properties[$p.Name]) {
                    $raw | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force
                } elseif ($p.Value -is [pscustomobject]) {
                    foreach ($q in $p.Value.PSObject.Properties) {
                        if (-not $raw.$($p.Name).PSObject.Properties[$q.Name]) {
                            $raw.$($p.Name) | Add-Member -NotePropertyName $q.Name -NotePropertyValue $q.Value -Force
                        }
                    }
                }
            }
            return $raw
        } catch {}
    }
    return $def
}
function Save-Config {
    param($Config)
    try { $Config | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Script:ConfigFile -Encoding UTF8 } catch {}
}

# ---------------------------------------------------------------- 权限
function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Start-ElevatedApp {
    $vbs = Join-Path $Script:AppDir '启动GameBoost.vbs'
    if (Test-Path -LiteralPath $vbs) {
        Start-Process -FilePath 'wscript.exe' -ArgumentList ('"{0}"' -f $vbs) -Verb RunAs
    } else {
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        Start-Process -FilePath $ps -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $Script:AppDir 'GameBoostApp.ps1'))
    }
}

# ---------------------------------------------------------------- 原生 API
if (-not ('GBNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class GBNative {
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(IntPtr hProcess);
    [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(int access, bool inherit, int pid);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
    [DllImport("ntdll.dll")] public static extern int NtQueryTimerResolution(out uint min, out uint max, out uint cur);
    [DllImport("ntdll.dll")] public static extern int NtSetTimerResolution(uint desired, bool set, out uint actual);
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
}
'@ -ErrorAction Stop
}

function Set-OverlayStyle {
    param([IntPtr]$Hwnd)
    # WS_EX_NOACTIVATE(0x08000000)：点它不会把游戏切后台；WS_EX_TOOLWINDOW(0x80)：不进 Alt-Tab
    $style = [GBNative]::GetWindowLong($Hwnd, -20)
    [void][GBNative]::SetWindowLong($Hwnd, -20, ($style -bor 0x08000000 -bor 0x00000080))
}
function Set-OverlayClickThrough {
    param([IntPtr]$Hwnd, [bool]$Enable)
    $style = [GBNative]::GetWindowLong($Hwnd, -20)
    if ($Enable) { $new = $style -bor 0x00000020 } else { $new = $style -band (-bnot 0x00000020) }
    [void][GBNative]::SetWindowLong($Hwnd, -20, $new)
}

# ---------------------------------------------------------------- 热键
function ConvertTo-VirtualKey {
    param([string]$Name)
    $n = $Name.Trim().ToUpper()
    if ($n -match '^F(\d{1,2})$') { return 0x70 + ([int]$matches[1] - 1) }
    $map = @{ 'SPACE' = 0x20; 'INS' = 0x2D; 'INSERT' = 0x2D; 'HOME' = 0x24; 'END' = 0x23
              'PGUP' = 0x21; 'PGDN' = 0x22; 'PAUSE' = 0x13; 'SCROLL' = 0x91 }
    if ($map.ContainsKey($n)) { return $map[$n] }
    if ($n.Length -eq 1) { return [int][char]$n }
    return 0
}
function Register-AppHotkey {
    param([IntPtr]$Hwnd, [int]$Id, [string]$KeyName, [scriptblock]$Action)
    $vk = ConvertTo-VirtualKey $KeyName
    if ($vk -eq 0) { return $false }
    $ok = [GBNative]::RegisterHotKey($Hwnd, $Id, 0, [uint32]$vk)
    if ($ok) { $Script:HotkeyActions[$Id] = $Action }
    return $ok
}
function Unregister-AppHotkeys {
    param([IntPtr]$Hwnd)
    foreach ($id in @($Script:HotkeyActions.Keys)) {
        try { [void][GBNative]::UnregisterHotKey($Hwnd, [int]$id) } catch {}
    }
    $Script:HotkeyActions = @{}
}

# ---------------------------------------------------------------- 图标
function Get-AppIconPath {
    $ico = Join-Path $Script:AppDir 'app.ico'
    if (Test-Path -LiteralPath $ico) { return $ico }
    try {
        Add-Type -AssemblyName System.Drawing
        $bmp = New-Object System.Drawing.Bitmap 256, 256
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $rect = New-Object System.Drawing.Rectangle 6, 6, 244, 244
        $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect,
            ([System.Drawing.Color]::FromArgb(255, 12, 22, 36)),
            ([System.Drawing.Color]::FromArgb(255, 34, 211, 196)), 45.0
        $g.FillEllipse($brush, $rect)
        $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 120, 255, 240)), 6
        $g.DrawArc($pen, 44, 44, 168, 168, 40, 300)
        $font = New-Object System.Drawing.Font 'Segoe UI', 92, ([System.Drawing.FontStyle]::Bold), ([System.Drawing.GraphicsUnit]::Pixel)
        $sf = New-Object System.Drawing.StringFormat
        $sf.Alignment = [System.Drawing.StringAlignment]::Center
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
        $g.DrawString('G', $font, [System.Drawing.Brushes]::White, (New-Object System.Drawing.RectangleF 0, 6, 256, 256), $sf)
        $g.Dispose()
        $hicon = $bmp.GetHicon()
        $icon = [System.Drawing.Icon]::FromHandle($hicon)
        $fs = [System.IO.File]::Create($ico)
        $icon.Save($fs)
        $fs.Close()
        $bmp.Dispose()
        return $ico
    } catch { return $null }
}

# ---------------------------------------------------------------- 采样
function Get-GameProcess {
    $skip = 'explorer', 'dwm', 'svchost', 'System', 'Idle', 'csrss', 'winlogon', 'powershell', 'pwsh',
            'conhost', 'cmd', 'WindowsTerminal', 'SearchHost', 'TextInputHost', 'ShellExperienceHost',
            'StartMenuExperienceHost', 'ApplicationFrameHost', 'GameBoost'
    $list = @(Get-Process -ErrorAction SilentlyContinue |
              Where-Object { $_.MainWindowHandle -ne 0 -and $skip -notcontains $_.ProcessName } |
              Sort-Object -Property @{ Expression = { $_.WorkingSet64 }; Descending = $true })
    if ($list.Count -eq 0) { return $null }
    return $list[0]
}

$Script:StatsTable = $null
$Script:StatsPS = $null
$Script:StatsRunspace = $null

function Start-StatsSampler {
    param([string]$PingTarget = '223.5.5.5')
    if ($Script:StatsPS) { return }
    $table = [hashtable]::Synchronized(@{
        PingMs = $null; PingLoss = 0; Gpu = $null; Cpu = $null; RamFree = $null
        Game = ''; GamePid = 0; GameCpu = $null; TimerMs = $null; Tick = 0
    })
    $Script:StatsTable = $table
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'MTA'
    $rs.ThreadOptions = 'ReuseThread'
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript({
        param($table, $target)
        $ping = New-Object System.Net.NetworkInformation.Ping
        $mn = [uint32]0; $mx = [uint32]0; $cu = [uint32]0
        $prev = @{}
        $skip = 'explorer','dwm','svchost','System','Idle','csrss','winlogon','powershell','pwsh',
                'conhost','cmd','WindowsTerminal','SearchHost','TextInputHost','ShellExperienceHost',
                'StartMenuExperienceHost','ApplicationFrameHost','GameBoost'
        $i = 0
        while ($true) {
            $i++
            $sum = 0; $n = 0
            for ($k = 0; $k -lt 2; $k++) {
                try {
                    $r = $ping.Send($target, 700)
                    if ($r.Status -eq 'Success') { $sum += $r.RoundtripTime; $n++ }
                } catch {}
            }
            if ($n -gt 0) { $table.PingMs = [int][math]::Round($sum / $n); $table.PingLoss = [int]((2 - $n) / 2 * 100) }
            else { $table.PingMs = $null; $table.PingLoss = 100 }
            try {
                [void][GBNative]::NtQueryTimerResolution([ref]$mn, [ref]$mx, [ref]$cu)
                $table.TimerMs = [math]::Round($cu / 10000.0, 3)
            } catch {}
            try {
                $c = Get-Counter '\Processor(_Total)\% Processor Time' -ErrorAction Stop
                $table.Cpu = [int][math]::Round($c.CounterSamples[0].CookedValue)
            } catch {}
            try {
                $c2 = Get-Counter '\Memory\Available MBytes' -ErrorAction Stop
                $table.RamFree = [int]$c2.CounterSamples[0].CookedValue
            } catch {}
            try {
                $p = @(Get-Process -ErrorAction SilentlyContinue |
                       Where-Object { $_.MainWindowHandle -ne 0 -and $skip -notcontains $_.ProcessName } |
                       Sort-Object -Property @{ Expression = { $_.WorkingSet64 }; Descending = $true })[0]
                if ($p) {
                    $table.Game = $p.ProcessName
                    $table.GamePid = $p.Id
                    $t = $p.TotalProcessorTime.TotalMilliseconds
                    $key = "$($p.Id)"
                    if ($prev.ContainsKey($key)) {
                        $dt = $t - $prev[$key]
                        $table.GameCpu = [int][math]::Round(($dt / 1000.0) / [Environment]::ProcessorCount * 100)
                    }
                    $prev[$key] = $t
                }
            } catch {}
            try {
                if ($table.GamePid -and ($i % 2 -eq 1)) {
                    $c3 = Get-Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction Stop
                    $tot = 0.0
                    foreach ($cs in $c3.CounterSamples) {
                        if ($cs.InstanceName -match ("pid_{0}_" -f $table.GamePid) -and $cs.InstanceName -match 'engtype_3d') { $tot += $cs.CookedValue }
                    }
                    $table.Gpu = [int][math]::Round($tot)
                }
            } catch {}
            $table.Tick = $i
            Start-Sleep -Milliseconds 900
        }
    })
    $null = $ps.AddArgument($table)
    $null = $ps.AddArgument($PingTarget)
    $Script:StatsHandle = $ps.BeginInvoke()
    $Script:StatsPS = $ps
    $Script:StatsRunspace = $rs
}
function Stop-StatsSampler {
    if ($Script:StatsPS) {
        try { $Script:StatsPS.Stop() } catch {}
        try { $Script:StatsPS.Dispose() } catch {}
        try { $Script:StatsRunspace.Close() } catch {}
        $Script:StatsPS = $null
    }
}

# ---------------------------------------------------------------- ffmpeg
function Get-FfmpegPath {
    $bundled = Join-Path $Script:ToolDir 'ffmpeg.exe'
    if (Test-Path -LiteralPath $bundled) { return $bundled }
    $cmd = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in @("$env:LOCALAPPDATA\Microsoft\WinGet\Links\ffmpeg.exe", 'C:\ffmpeg\bin\ffmpeg.exe',
                     "$env:ProgramFiles\ffmpeg\bin\ffmpeg.exe", "$env:ProgramData\chocolatey\bin\ffmpeg.exe")) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}

function Install-Ffmpeg {
    param([scriptblock]$OnProgress)
    $target = Join-Path $Script:ToolDir 'ffmpeg.exe'
    # 国内镜像优先（单文件、20MB/s 级别），失败再退回官网压缩包
    $mirrors = @(
        'https://registry.npmmirror.com/-/binary/ffmpeg-static/b6.0/ffmpeg-win32-x64',
        'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip'
    )
    foreach ($url in $mirrors) {
        try {
            Write-AppLog "下载 ffmpeg: $url"
            $client = New-Object System.Net.WebClient
            $client.Headers.Add('User-Agent', 'GameBoost/1.0')
            try {
                $client.DownloadFileAsync((New-Object Uri $url), $target)
                $t0 = Get-Date
                while ($client.IsBusy) {
                    Start-Sleep -Milliseconds 400
                    if (Test-Path -LiteralPath $target) {
                        $mb = [math]::Round((Get-Item -LiteralPath $target).Length / 1MB, 1)
                        if ($OnProgress) { & $OnProgress $mb }
                    }
                    if (((Get-Date) - $t0).TotalMinutes -gt 15) { throw '下载超时' }
                }
            } finally { $client.Dispose() }
            if (-not (Test-Path -LiteralPath $target) -or (Get-Item -LiteralPath $target).Length -lt 5MB) { throw '文件不完整' }
            $head = [System.IO.File]::ReadAllBytes($target)[0..1] -join ','
            if ($head -eq '77,90') {          # MZ = 直接是可执行文件
                Write-AppLog 'ffmpeg 安装完成（镜像直出 exe）'
                if ($OnProgress) { & $OnProgress -1 }
                return $target
            }
            Write-AppLog '解压 ffmpeg...'
            $tmp = Join-Path $Script:ToolDir 'extract'
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            $zipPath = Join-Path $Script:ToolDir 'ffmpeg.zip'
            Move-Item -LiteralPath $target -Destination $zipPath -Force
            Expand-Archive -LiteralPath $zipPath -DestinationPath $tmp -Force
            $exe = Get-ChildItem -LiteralPath $tmp -Recurse -Filter 'ffmpeg.exe' | Select-Object -First 1
            if (-not $exe) { throw '压缩包里没找到 ffmpeg.exe' }
            Copy-Item -LiteralPath $exe.FullName -Destination $target -Force
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
            Write-AppLog 'ffmpeg 安装完成（zip 解压）'
            if ($OnProgress) { & $OnProgress -1 }
            return $target
        } catch {
            Write-AppLog ("下载失败 {0}: {1}" -f $url, $_.Exception.Message) 'WARN'
            Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
        }
    }
    throw '所有下载源都失败，请检查网络后重试'
}

function Get-FfmpegInfo {
    $ff = Get-FfmpegPath
    if (-not $ff) { return $null }
    $enc = (& $ff '-hide_banner' '-encoders' 2>&1 | Out-String)
    $fmt = (& $ff '-hide_banner' '-formats' 2>&1 | Out-String)
    $ver = (& $ff '-hide_banner' '-version' 2>&1 | Select-Object -First 1)
    return [pscustomobject]@{
        Path    = $ff
        Version = "$ver"
        Qsv     = ($enc -match 'h264_qsv')
        Nvenc   = ($enc -match 'h264_nvenc')
        Amf     = ($enc -match 'h264_amf')
        X264    = ($enc -match 'libx264')
        Ddagrab = ($fmt -match 'ddagrab')
        Gdigrab = ($fmt -match 'gdigrab')
    }
}
function Get-BestEncoder {
    param($Info, [string]$Prefer = 'auto')
    if (-not $Info) { return $null }
    if ($Prefer -and $Prefer -ne 'auto') {
        switch ($Prefer) {
            'qsv'   { if ($Info.Qsv)   { return 'h264_qsv' } }
            'nvenc' { if ($Info.Nvenc) { return 'h264_nvenc' } }
            'amf'   { if ($Info.Amf)   { return 'h264_amf' } }
            'x264'  { if ($Info.X264)  { return 'libx264' } }
        }
    }
    if ($Info.Qsv) { return 'h264_qsv' }
    if ($Info.Nvenc) { return 'h264_nvenc' }
    if ($Info.Amf) { return 'h264_amf' }
    if ($Info.X264) { return 'libx264' }
    return $null
}
function Get-DshowAudioDevice {
    param($Info)
    if (-not $Info) { return $null }
    try {
        $out = (& $Info.Path '-hide_banner' '-list_devices' 'true' '-f' 'dshow' '-i' 'dummy' 2>&1 | Out-String)
        foreach ($ln in ($out -split "`r?`n")) {
            if ($ln -match '\(audio\)') {
                $m = [regex]::Match($ln, '"(.+?)"')
                if ($m.Success) {
                    $n = $m.Groups[1].Value
                    if ($n -match '混音|Stereo Mix|立体声|Loopback|VB-Audio|VoiceMeeter|virtual-audio') { return $n }
                }
            }
        }
    } catch {}
    return $null
}

# ---------------------------------------------------------------- 录屏
$Script:RecProcess = $null
$Script:RecFile = $null
$Script:RecStart = $null
$Script:ReplayProcess = $null

function ConvertTo-ArgLine {
    param([string[]]$Items)
    $parts = foreach ($a in $Items) {
        if ($null -eq $a) { continue }
        if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
    }
    return ($parts -join ' ')
}

function Build-CapturePlan {
    param($Cfg, $Info, [string]$OutFile, [switch]$Replay, [string]$AudioDevice = '')
    $enc = Get-BestEncoder -Info $Info -Prefer $Cfg.Encoder
    if (-not $enc) { throw '没有可用的 H.264 编码器' }
    $fps = [int]$Cfg.Fps

    $caps = @()
    if ($Cfg.Capture -eq 'auto') { if ($Info.Ddagrab) { $caps = @('ddagrab', 'gdigrab') } else { $caps = @('gdigrab') } }
    else { $caps = @($Cfg.Capture) }
    $encs = @($enc)
    if ($enc -ne 'libx264' -and $Info.X264) { $encs += 'libx264' }

    $useAudio = [bool]$Cfg.Audio -and [bool]$AudioDevice
    $plans = @()
    foreach ($cap in $caps) {
        foreach ($e in $encs) {
            if ($cap -eq 'ddagrab' -and -not $Info.Ddagrab) { continue }
            $inputs = New-Object System.Collections.Generic.List[string]
            $inputs.AddRange([string[]]@('-hide_banner', '-loglevel', 'warning', '-y'))
            if ($cap -eq 'ddagrab') {
                $inputs.AddRange([string[]]@('-f', 'ddagrab', '-framerate', "$fps", '-i', 'output_idx=0'))
            } else {
                $inputs.AddRange([string[]]@('-f', 'gdigrab', '-framerate', "$fps", '-draw_mouse', '1', '-i', 'desktop'))
            }
            if ($useAudio) { $inputs.AddRange([string[]]@('-f', 'dshow', '-i', ('audio=' + $AudioDevice))) }

            $opts = New-Object System.Collections.Generic.List[string]
            if ($cap -eq 'ddagrab') {
                if ($e -eq 'h264_qsv') { $opts.AddRange([string[]]@('-vf', 'hwmap=derive_device=qsv,format=qsv')) }
                else { $opts.AddRange([string[]]@('-vf', 'hwdownload,format=bgra')) }
            } elseif ($Cfg.Scale -and [int]$Cfg.Scale -gt 0) {
                $opts.AddRange([string[]]@('-vf', ("scale={0}:-2" -f [int]$Cfg.Scale)))
            }
            switch ($e) {
                'h264_qsv' {
                    $opts.AddRange([string[]]@('-c:v', 'h264_qsv', '-preset', 'veryfast', '-global_quality', "$($Cfg.Quality)",
                                              '-look_ahead', '0', '-maxrate', "$($Cfg.Bitrate)", '-bufsize', "$($Cfg.Bitrate)"))
                }
                'h264_nvenc' {
                    $opts.AddRange([string[]]@('-c:v', 'h264_nvenc', '-preset', 'p4', '-tune', 'll', '-rc', 'vbr',
                                              '-cq', "$($Cfg.Quality)", '-b:v', "$($Cfg.Bitrate)"))
                }
                'h264_amf' {
                    $opts.AddRange([string[]]@('-c:v', 'h264_amf', '-quality', 'speed', '-rc', 'cqp',
                                              '-qp_i', "$($Cfg.Quality)", '-qp_p', "$($Cfg.Quality)"))
                }
                default {
                    $opts.AddRange([string[]]@('-c:v', 'libx264', '-preset', 'veryfast', '-tune', 'zerolatency',
                                              '-crf', "$($Cfg.Quality)", '-maxrate', "$($Cfg.Bitrate)", '-bufsize', "$($Cfg.Bitrate)"))
                }
            }
            if ($useAudio) { $opts.AddRange([string[]]@('-c:a', 'aac', '-b:a', '128k', '-ac', '2')) }
            else { $opts.Add('-an') }

            if ($Replay) {
                $seg = [math]::Max(10, [int]([int]$Cfg.Replay.Seconds / 4))
                $opts.AddRange([string[]]@('-f', 'segment', '-segment_time', "$seg", '-segment_wrap', '4',
                                          '-reset_timestamps', '1', '-segment_format', 'mp4', $OutFile))
            } else {
                $opts.AddRange([string[]]@('-pix_fmt', 'yuv420p', '-movflags', '+faststart', $OutFile))
            }

            $all = New-Object System.Collections.Generic.List[string]
            $all.AddRange($inputs)
            $all.AddRange($opts)
            $plans += [pscustomobject]@{ Args = $all; Encoder = $e; Capture = $cap; Audio = $useAudio }
        }
    }
    return $plans
}

function Start-CaptureProcess {
    param($Plan, $Info)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Info.Path
    $psi.Arguments = ConvertTo-ArgLine $Plan.Args
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    return [System.Diagnostics.Process]::Start($psi)
}

function Start-Recording {
    param($Cfg, $Info)
    if ($Script:RecProcess) { return $false }
    $dir = $Cfg.Dir
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $file = Join-Path $dir ("GameBoost_{0}.mp4" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $audio = ''
    if ($Cfg.Audio) { $audio = Get-DshowAudioDevice -Info $Info }
    $plans = Build-CapturePlan -Cfg $Cfg -Info $Info -OutFile $file -AudioDevice $audio
    foreach ($plan in $plans) {
        Write-AppLog ("尝试录制: capture={0} encoder={1}" -f $plan.Capture, $plan.Encoder)
        $p = Start-CaptureProcess -Plan $plan -Info $Info
        Start-Sleep -Milliseconds 1500
        if ($p.HasExited) {
            $err = ''
            try { $err = $p.StandardError.ReadToEnd() } catch {}
            Write-AppLog ("失败: " + (($err -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' | ')) 'WARN'
            try { $p.Dispose() } catch {}
            continue
        }
        $Script:RecProcess = $p
        $Script:RecFile = $file
        $Script:RecStart = Get-Date
        Write-AppLog ("录制中: {0} [{1}/{2}]" -f $file, $plan.Capture, $plan.Encoder)
        return $true
    }
    Write-AppLog '所有录制方案都失败（检查 ffmpeg 是否可用）' 'ERROR'
    return $false
}

function Stop-Recording {
    if (-not $Script:RecProcess) { return $null }
    $p = $Script:RecProcess
    $file = $Script:RecFile
    try {
        if (-not $p.HasExited) {
            try { $p.StandardInput.WriteLine('q'); $p.StandardInput.Flush() } catch {}
            if (-not $p.WaitForExit(4000)) { Stop-Process -Id $p.Id -ErrorAction SilentlyContinue }
        }
    } catch {}
    try { $p.Dispose() } catch {}
    $Script:RecProcess = $null
    Write-AppLog "录制结束: $file"
    return $file
}

function Start-ReplayBuffer {
    param($Cfg, $Info)
    if ($Script:ReplayProcess) { return $false }
    Get-ChildItem -LiteralPath $Script:ReplayDir -Filter 'seg*.mp4' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    $out = Join-Path $Script:ReplayDir 'seg%03d.mp4'
    $audio = ''
    if ($Cfg.Audio) { $audio = Get-DshowAudioDevice -Info $Info }
    $plans = Build-CapturePlan -Cfg $Cfg -Info $Info -OutFile $out -Replay -AudioDevice $audio
    foreach ($plan in $plans) {
        $p = Start-CaptureProcess -Plan $plan -Info $Info
        Start-Sleep -Milliseconds 1500
        if ($p.HasExited) { try { $p.Dispose() } catch {}; continue }
        $Script:ReplayProcess = $p
        Write-AppLog ("回放缓冲运行中（{0} 秒窗口）: {1}/{2}" -f $Cfg.Replay.Seconds, $plan.Capture, $plan.Encoder)
        return $true
    }
    return $false
}
function Stop-ReplayBuffer {
    if (-not $Script:ReplayProcess) { return }
    try {
        if (-not $Script:ReplayProcess.HasExited) {
            try { $Script:ReplayProcess.StandardInput.WriteLine('q'); $Script:ReplayProcess.StandardInput.Flush() } catch {}
            if (-not $Script:ReplayProcess.WaitForExit(4000)) { Stop-Process -Id $Script:ReplayProcess.Id -ErrorAction SilentlyContinue }
        }
    } catch {}
    $Script:ReplayProcess = $null
}

function Save-ReplayBuffer {
    # 只取已经封口的段（最近 3 秒内写过的段可能还在写）
    $files = @(Get-ChildItem -LiteralPath $Script:ReplayDir -Filter 'seg*.mp4' -ErrorAction SilentlyContinue |
               Where-Object { $_.Length -gt 20000 -and ((Get-Date) - $_.LastWriteTime).TotalSeconds -gt 3 } |
               Sort-Object Name)
    if ($files.Count -eq 0) { return $null }
    $out = Join-Path $Script:RecDir ("Replay_{0}.mp4" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $list = Join-Path $Script:ReplayDir 'list.txt'
    $lines = @()
    foreach ($f in $files) { $lines += ("file '" + ($f.FullName -replace '\\', '/') + "'") }
    [System.IO.File]::WriteAllLines($list, [string[]]$lines, (New-Object System.Text.UTF8Encoding($false)))
    $ff = Get-FfmpegPath
    & $ff '-hide_banner' '-loglevel' 'error' '-y' '-f' 'concat' '-safe' '0' '-i' $list '-c' 'copy' $out 2>&1 | Out-Null
    Remove-Item -LiteralPath $list -Force -ErrorAction SilentlyContinue
    if ((Test-Path -LiteralPath $out) -and (Get-Item -LiteralPath $out).Length -gt 10000) { return $out }
    return $null
}

function Save-Screenshot {
    $ff = Get-FfmpegPath
    if (-not $ff) { return $null }
    $out = Join-Path $Script:RecDir ("Shot_{0}.png" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    & $ff '-hide_banner' '-loglevel' 'error' '-y' '-f' 'gdigrab' '-i' 'desktop' '-frames:v' '1' $out 2>&1 | Out-Null
    if (Test-Path -LiteralPath $out) { return $out }
    return $null
}

# ---------------------------------------------------------------- 系统动作
function Invoke-MemoryTrim {
    $freed = 0.0; $n = 0
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        try {
            if ($p.WorkingSet64 -lt 40MB) { continue }
            $h = [GBNative]::OpenProcess(0x0500, $false, $p.Id)
            if ($h -ne [IntPtr]::Zero) {
                $ws = $p.WorkingSet64
                if ([GBNative]::EmptyWorkingSet($h)) {
                    $n++
                    try { $p.Refresh(); $freed += [math]::Max(0, ($ws - $p.WorkingSet64)) / 1MB } catch {}
                }
                [void][GBNative]::CloseHandle($h)
            }
        } catch {}
    }
    return [pscustomobject]@{ Trimmed = $n; FreedMb = [math]::Round($freed) }
}
function Set-GamePriority {
    param([System.Diagnostics.Process]$Process, [switch]$Affinity)
    if (-not $Process) { return $false }
    try { $Process.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::High } catch { return $false }
    if ($Affinity) {
        try {
            $cores = [Environment]::ProcessorCount
            $val = 0L
            for ($i = 0; $i -lt $cores; $i += 2) { $val = $val -bor ([int64]1 -shl $i) }
            if ($val -ne 0) { $Process.ProcessorAffinity = [IntPtr]$val }
        } catch {}
    }
    return $true
}
function Set-TimerPrecision {
    param([bool]$Enable = $true, [double]$Ms = 0.5)
    try {
        $actual = [uint32]0
        $rc = [GBNative]::NtSetTimerResolution([uint32]($Ms * 10000), $Enable, [ref]$actual)
        return ($rc -eq 0)
    } catch { return $false }
}
