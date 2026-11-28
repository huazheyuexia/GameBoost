#requires -version 5.1
<#
=======================================================================
 帧数优化模块  FpsBoost.ps1   （GameBoost 的游戏性能内核）
 ---------------------------------------------------------------------
 关注点：FPS 上限、1% Low（卡顿）、帧时间抖动、显存/内存压力、驱动与调度
 功能：profile 硬件与潜力体检 / diagnose 瓶颈诊断 / apply 一键帧数优化
       timer 0.5ms 定时器守护 / gamecfg 单游戏图形配置 / cleanmem 内存整理
       startup 启动项精简 / services 服务精简 / restore 全回滚 / selftest 自检
 用法：powershell -NoProfile -ExecutionPolicy Bypass -File FpsBoost.ps1
=======================================================================
#>
[CmdletBinding()]
param(
    [ValidateSet('menu', 'profile', 'diagnose', 'apply', 'restore', 'timer', 'gamecfg',
                 'cleanmem', 'startup', 'services', 'driver', 'selftest')]
    [string]$Action = 'menu',
    [string]$Exe = '',
    [string]$Proc = '',
    [int]$Seconds = 6,
    [switch]$Silent,
    [switch]$Vbs,
    [switch]$Tick,
    [switch]$MinCpu,
    [switch]$NoPause
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$Script:Root = $PSScriptRoot
if (-not $Script:Root) { $Script:Root = Split-Path -Parent $MyInvocation.MyCommand.Definition }
if (-not $Script:Root) { $Script:Root = (Get-Location).Path }
$Script:DataDir = Join-Path $env:LOCALAPPDATA 'GameBoost\fps'
$Script:BackRoot = Join-Path $Script:DataDir 'backup'
$Script:StateFile = Join-Path $Script:DataDir 'state.json'
foreach ($d in @($Script:DataDir, $Script:BackRoot)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

# ---------------------------------------------------------------- 输出
function Write-Title {
    param([string]$Text)
    Write-Host ''
    Write-Host ('  ' + ('-' * 58)) -ForegroundColor DarkCyan
    Write-Host ("   $Text") -ForegroundColor Cyan
    Write-Host ('  ' + ('-' * 58)) -ForegroundColor DarkCyan
}
function Write-Ok   { param([string]$T) Write-Host "   [√] $T" -ForegroundColor Green }
function Write-Bad  { param([string]$T) Write-Host "   [×] $T" -ForegroundColor Red }
function Write-Warn { param([string]$T) Write-Host "   [!] $T" -ForegroundColor Yellow }
function Write-Info { param([string]$T) Write-Host "   ·   $T" -ForegroundColor Gray }
function Write-Raw  { param([string]$T) Write-Host "       $T" -ForegroundColor DarkGray }
function Pad-Disp {
    param([string]$S, [int]$Width = 12)
    if ($null -eq $S) { $S = '' }
    $len = 0
    foreach ($ch in $S.ToCharArray()) { if ([int][char]$ch -gt 0x2E80) { $len += 2 } else { $len++ } }
    if ($len -ge $Width) { return $S }
    return $S + (' ' * ($Width - $len))
}
function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Invoke-Elevate {
    param([string]$Arguments = '')
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $exe)) { $exe = 'powershell.exe' }
    try {
        Start-Process -FilePath $exe -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -NoExit -File "{0}" {1}' -f $PSCommandPath, $Arguments) -Verb RunAs | Out-Null
        return $true
    } catch { Write-Bad '提权被取消'; return $false }
}

# ---------------------------------------------------------------- 状态/备份
function Get-State {
    if (Test-Path -LiteralPath $Script:StateFile) {
        try { return (Get-Content -LiteralPath $Script:StateFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
    }
    return $null
}
function Save-State { param($S) try { $S | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Script:StateFile -Encoding UTF8 } catch {} }
function Get-BackupDir {
    if (-not $Script:RunBackup) {
        $Script:RunBackup = Join-Path $Script:BackRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
        if (-not (Test-Path -LiteralPath $Script:RunBackup)) { New-Item -ItemType Directory -Path $Script:RunBackup -Force | Out-Null }
    }
    return $Script:RunBackup
}
function Backup-RegKey {
    param([string]$KeyPath, [string]$Tag)
    $dir = Get-BackupDir
    $file = Join-Path $dir ("reg_{0}_{1}.reg" -f $Tag, (Get-Date -Format 'HHmmss'))
    & reg.exe export "$KeyPath" "$file" /y 2>$null | Out-Null
}
function Set-Reg {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord', [switch]$Backup, [string]$Tag = 'k')
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    if ($Backup) { Backup-RegKey -KeyPath $Path -Tag $Tag }
    try { New-ItemProperty -Path $Path -Name $Name -PropertyType $Type -Value $Value -Force -ErrorAction Stop | Out-Null; return $true }
    catch { return $false }
}
function Get-Reg {
    param([string]$Path, [string]$Name)
    try { return (Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop).$Name } catch { return $null }
}

# ---------------------------------------------------------------- 硬件信息
function Get-Hardware {
    $h = [pscustomobject]@{
        CpuName = ''; Cores = 0; Threads = 0; CpuMhz = 0
        GpuName = ''; GpuDriver = ''; GpuDriverDate = $null; GpuIsIntegrated = $false
        RamTotalGb = 0; RamModules = @(); RamSpeed = 0; DualChannel = $false
        Model = ''; OsBuild = ''; RefreshHz = 0; MaxRefreshHz = 0
        PageFileMb = 0; FreeRamMb = 0
    }
    try {
        $c = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $h.CpuName = ($c.Name -replace '\s+', ' ').Trim()
        $h.Cores = [int]$c.NumberOfCores
        $h.Threads = [int]$c.NumberOfLogicalProcessors
        $h.CpuMhz = [int]$c.MaxClockSpeed
    } catch {}
    try {
        $gpus = @(Get-CimInstance Win32_VideoController -ErrorAction Stop)
        $main = $gpus | Where-Object { $_.Name -notmatch 'Basic|Remote|Virtual|Meta|Parsec|ToDesk' } | Select-Object -First 1
        if (-not $main) { $main = $gpus | Select-Object -First 1 }
        if ($main) {
            $h.GpuName = $main.Name
            $h.GpuDriver = $main.DriverVersion
            try { $h.GpuDriverDate = [datetime]$main.DriverDate } catch {}
            $h.GpuIsIntegrated = ($main.Name -match 'Intel|AMD Radeon\(TM\) Graphics|Radeon Vega|UHD|Iris|Vega \d')
            $h.RefreshHz = [int]$main.CurrentRefreshRate
            $h.MaxRefreshHz = [int]$main.MaxRefreshRate
        }
    } catch {}
    try {
        $mods = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop)
        $h.RamModules = @($mods | ForEach-Object {
            [pscustomobject]@{
                Slot = "$($_.DeviceLocator)"
                Gb   = [math]::Round($_.Capacity / 1GB, 0)
                Mhz  = [int]$_.Speed
                Vendor = "$($_.Manufacturer)".Trim()
            }
        })
        $h.RamTotalGb = [math]::Round((($mods | Measure-Object -Property Capacity -Sum).Sum / 1GB), 1)
        if ($mods.Count -gt 0) { $h.RamSpeed = [int]$mods[0].Speed }
        $chanKeys = @($mods | ForEach-Object {
            $m2 = [regex]::Match("$($_.DeviceLocator)", 'Controller(\d+)-Channel([A-Z])')
            if ($m2.Success) { "$($m2.Groups[1].Value)$($m2.Groups[2].Value)" } else { "$($_.DeviceLocator)" }
        } | Select-Object -Unique)
        $h.DualChannel = ($mods.Count -ge 2) -and ($chanKeys.Count -ge 2)
    } catch {}
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        $h.Model = ("$($cs.Manufacturer) $($cs.Model)").Trim()
    } catch {}
    try { $h.OsBuild = (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).BuildNumber } catch {}
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $h.FreeRamMb = [int][math]::Round($os.FreePhysicalMemory / 1KB, 0)
        $pf = @(Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue)
        if ($pf.Count -gt 0) { $h.PageFileMb = [int](($pf | Measure-Object -Property AllocatedBaseSize -Sum).Sum) }
    } catch {}
    return $h
}

# ---------------------------------------------------------------- 设置状态
function Get-FpsSettings {
    $s = [pscustomobject]@{
        Hags = $null; PowerThrottleOff = $null; VbsStatus = $null; HvciEnabled = $null
        VbsServices = @()
        GameMode = $null; GameDvr = $null; Win11Opt = $null; Vrr = $null
        Transparency = $null; PowerScheme = ''; MinCpuAc = $null; MaxCpuAc = $null
        TimerMs = 15.625; DynamicTick = $null
    }
    $s.Hags             = Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode'
    $s.PowerThrottleOff = Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' 'PowerThrottlingOff'
    $s.HvciEnabled      = Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled'
    $s.GameMode         = Get-Reg 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled'
    $s.GameDvr          = Get-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled'
    $s.Win11Opt         = Get-Reg 'HKCU:\Software\Microsoft\DirectX\GraphicsSettings' 'SwapEffectUpgradeEnable'
    $s.Vrr              = Get-Reg 'HKCU:\Software\Microsoft\DirectX\GraphicsSettings' 'VRROptimizeEnable'
    $s.Transparency     = Get-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency'
    try {
        $dg = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
        $s.VbsStatus = [int]$dg.VirtualizationBasedSecurityStatus
        $s.VbsServices = @($dg.SecurityServicesRunning | Where-Object { $_ -ne $null -and [int]$_ -ne 0 } | ForEach-Object { [int]$_ })
    } catch {}
    try {
        $out = & powercfg.exe /getactivescheme 2>&1 | Out-String
        $m = [regex]::Match($out, '\((.+?)\)')
        if ($m.Success) { $s.PowerScheme = $m.Groups[1].Value } else { $s.PowerScheme = '未知' }
        $q = & powercfg.exe /query SCHEME_CURRENT SUB_PROCESSOR 2>&1 | Out-String
        # 与语言无关：按设置 GUID 定位，然后在片段里取最后两个 0x 值（AC / DC）
        function Get-PowerIndex {
            param([string]$Text, [string]$Guid)
            $i = $Text.IndexOf($Guid)
            if ($i -lt 0) { return $null }
            $rest = $Text.Substring($i)
            $tail = $rest.Substring($Guid.Length)
            $ng = [regex]::Match($tail, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
            if ($ng.Success) { $rest = $rest.Substring(0, $Guid.Length + $ng.Index) }
            $all = [regex]::Matches($rest, '0x([0-9A-Fa-f]+)')
            if ($all.Count -lt 2) { return $null }
            return [Convert]::ToInt32($all[$all.Count - 2].Groups[1].Value, 16)
        }
        $s.MinCpuAc = Get-PowerIndex -Text $q -Guid '893dee8e-2bef-41e0-89c6-b55d0929964c'
        $s.MaxCpuAc = Get-PowerIndex -Text $q -Guid 'bc5038f7-23e0-4960-96da-33abaf5935ec'
    } catch {}
    try {
        [void](Get-TimerResolution)
        $s.TimerMs = $Script:TimerCurMs
    } catch {}
    try {
        $b = & bcdedit.exe /enum '{current}' 2>&1 | Out-String
        $s.DynamicTick = if ($b -match 'disabledynamictick\s+Yes') { $true } else { $false }
    } catch {}
    return $s
}

# ---------------------------------------------------------------- 定时器精度
function Get-TimerResolution {
    if (-not ('FpsNative' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class FpsNative {
    [DllImport("ntdll.dll")] public static extern int NtQueryTimerResolution(out uint min, out uint max, out uint cur);
    [DllImport("ntdll.dll")] public static extern int NtSetTimerResolution(uint desired, bool set, out uint actual);
    [DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(IntPtr hProcess);
    [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(int access, bool inherit, int pid);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
}
'@ -ErrorAction Stop
    }
    $mn = [uint32]0; $mx = [uint32]0; $cur = [uint32]0
    [void][FpsNative]::NtQueryTimerResolution([ref]$mn, [ref]$mx, [ref]$cur)
    $Script:TimerMinMs = [math]::Round($mn / 10000.0, 4)
    $Script:TimerMaxMs = [math]::Round($mx / 10000.0, 4)
    $Script:TimerCurMs = [math]::Round($cur / 10000.0, 4)
    return $Script:TimerCurMs
}
function Set-TimerResolution {
    param([double]$Ms = 0.5, [bool]$Enable = $true)
    if (-not ('FpsNative' -as [type])) { [void](Get-TimerResolution) }
    $want = [uint32]($Ms * 10000)
    $actual = [uint32]0
    $rc = [FpsNative]::NtSetTimerResolution($want, $Enable, [ref]$actual)
    return ($rc -eq 0)
}
function Start-TimerGuard {
    param([string]$Target = '', [int]$HoldSeconds = 0)
    Write-Title '定时器精度（帧时间抖动）'
    [void](Get-TimerResolution)
    Write-Info ("当前精度: {0} ms   （可调到 {1} ms，越小 Sleep/等待越准）" -f $Script:TimerCurMs, $Script:TimerMaxMs)
    if (-not (Set-TimerResolution -Ms 0.5 -Enable $true)) { Write-Bad '设置失败（系统可能拒绝，需管理员）'; return }
    [void](Get-TimerResolution)
    Write-Ok ("已提升到 {0} ms" -f $Script:TimerCurMs)
    Write-Info '原理：游戏里大量 Sleep(1ms)/等待都受系统时钟粒度影响，15.6ms 粒度会造成帧时间忽快忽慢。'
    try {
        if ($Target) {
            $p = Get-Process -Name $Target -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $p) { Write-Warn "没找到进程 $Target，保持 10 秒后还原"; Start-Sleep -Seconds 10; return }
            Write-Info ("守护进程: {0} (PID {1})，游戏退出后自动还原（Ctrl+C 也可）" -f $p.ProcessName, $p.Id)
            while (-not $p.HasExited) { Start-Sleep -Seconds 2; $p.Refresh() }
            Write-Ok '游戏已退出'
        } else {
            Write-Info ("保持 {0} 秒后自动还原（期间启动游戏即可吃到效果）" -f $(if ($HoldSeconds -gt 0) { $HoldSeconds } else { 300 }))
            $total = if ($HoldSeconds -gt 0) { $HoldSeconds } else { 300 }
            for ($i = 0; $i -lt $total; $i++) {
                Start-Sleep -Seconds 1
                if (($i % 30) -eq 29) { Write-Host ("      还剩 {0} 秒..." -f ($total - $i - 1)) -ForegroundColor DarkGray }
            }
        }
    } finally {
        [void](Set-TimerResolution -Ms 0.5 -Enable $false)
        [void](Get-TimerResolution)
        Write-Info ("定时器已还原到 {0} ms" -f $Script:TimerCurMs)
    }
}

# ---------------------------------------------------------------- 使用率采样
function Measure-GpuUsage {
    param([int]$ProcId, [int]$Samples = 8, [int]$IntervalMs = 500)
    $vals = New-Object System.Collections.Generic.List[double]
    for ($i = 0; $i -lt $Samples; $i++) {
        try {
            $c = Get-Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction Stop
            $sum = 0.0
            foreach ($cs in $c.CounterSamples) {
                if ($cs.InstanceName -match ("pid_{0}_" -f $ProcId) -and $cs.InstanceName -match 'engtype_3d') {
                    $sum += [double]$cs.CookedValue
                }
            }
            $vals.Add($sum)
        } catch { }
        if ($i -lt ($Samples - 1)) { Start-Sleep -Milliseconds $IntervalMs }
    }
    if ($vals.Count -eq 0) { return $null }
    return [pscustomobject]@{
        Avg = [math]::Round((($vals | Measure-Object -Average).Average), 1)
        Max = [math]::Round((($vals | Measure-Object -Maximum).Maximum), 1)
        N   = $vals.Count
    }
}
function Measure-SystemCpu {
    param([int]$Samples = 6, [int]$IntervalMs = 400)
    $vals = New-Object System.Collections.Generic.List[double]
    for ($i = 0; $i -lt $Samples; $i++) {
        try {
            $c = Get-Counter '\Processor(_Total)\% Processor Time' -ErrorAction Stop
            $vals.Add([double]$c.CounterSamples[0].CookedValue)
        } catch {}
        if ($i -lt ($Samples - 1)) { Start-Sleep -Milliseconds $IntervalMs }
    }
    if ($vals.Count -eq 0) { return $null }
    return [math]::Round((($vals | Measure-Object -Average).Average), 1)
}
function Get-MemStatus {
    $free = $null; $total = $null
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $free = [math]::Round($os.FreePhysicalMemory / 1KB, 0)
        $total = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    } catch {}
    $commit = $null
    try {
        $c = Get-Counter '\Memory\% Committed Bytes In Use' -ErrorAction Stop
        $commit = [math]::Round($c.CounterSamples[0].CookedValue, 1)
    } catch {}
    return [pscustomobject]@{ FreeMb = $free; TotalGb = $total; CommitPct = $commit }
}

# ---------------------------------------------------------------- 体检
function Show-Profile {
    Write-Title '硬件与帧数潜力体检'
    $h = Get-Hardware
    $s = Get-FpsSettings

    Write-Host ''
    Write-Host '   硬件' -ForegroundColor Cyan
    Write-Info ("CPU      : {0}" -f $h.CpuName)
    Write-Info ("           {0} 核 {1} 线程 @ {2} MHz" -f $h.Cores, $h.Threads, $h.CpuMhz)
    Write-Info ("GPU      : {0}  ({1})" -f $h.GpuName, $(if ($h.GpuIsIntegrated) { '核显/集成显卡' } else { '独立显卡' }))
    $drvAge = ''
    if ($h.GpuDriverDate) {
        $days = [int]((Get-Date) - $h.GpuDriverDate).TotalDays
        $drvAge = "（驱动 {0:yyyy-MM-dd}，已 {1} 天）" -f $h.GpuDriverDate, $days
    }
    Write-Info ("           驱动 {0} {1}" -f $h.GpuDriver, $drvAge)
    Write-Info ("内存     : {0} GB {1} {2} MHz{3}" -f $h.RamTotalGb,
        $(if ($h.DualChannel) { '双通道' } else { '单通道' }), $h.RamSpeed,
        $(if ($h.RamModules.Count) { "  槽位: " + (($h.RamModules | ForEach-Object { "$($_.Slot)=$($_.Gb)G" }) -join ' | ') } else { '' }))
    Write-Info ("整机     : {0}   OS build {1}" -f $h.Model, $h.OsBuild)
    Write-Info ("显示     : {0} Hz（面板最大 {1} Hz）" -f $h.RefreshHz, $h.MaxRefreshHz)
    Write-Info ("内存可用 : {0} MB / 虚拟内存 {1} MB" -f $h.FreeRamMb, $h.PageFileMb)

    Write-Host ''
    Write-Host '   帧数相关设置' -ForegroundColor Cyan
    function Row { param([string]$Label, [string]$Value, [bool]$Good, [string]$Why = '')
        $mark = if ($Good) { '√' } else { '!' }
        $color = if ($Good) { 'Green' } else { 'Yellow' }
        Write-Host ("   {0} {1}{2}{3}" -f $mark, (Pad-Disp $Label 34), (Pad-Disp $Value 22), $Why) -ForegroundColor $color
    }
    $vbsActive = ($s.VbsServices.Count -gt 0) -or ($s.HvciEnabled -eq 1)
    Row '硬件加速 GPU 计划(HAGS)' $(if ($s.Hags -eq 2) { '已开启' } elseif ($s.Hags -eq 1) { '已关闭' } else { '未设置(默认)' }) ($s.Hags -eq 2) '降低渲染排队延迟'
    Row '电源节流(Power Throttling)' $(if ($s.PowerThrottleOff -eq 1) { '已关闭' } elseif ($null -eq $s.PowerThrottleOff) { '默认开启' } else { '开启' }) ($s.PowerThrottleOff -eq 1) '关闭后进程不会被限频'
    Row '内存完整性(HVCI)' $(if ($s.HvciEnabled -eq 1) { '开启' } elseif ($s.HvciEnabled -eq 0) { '关闭' } else { '默认' }) ($s.HvciEnabled -ne 1) '开启会吃掉 5~10% CPU'
    Row 'VBS 虚拟化安全' $(if ($s.VbsStatus -eq 2 -and $vbsActive) { '运行中+安全服务' } elseif ($s.VbsStatus -eq 2) { '运行中(无服务)' } elseif ($s.VbsStatus -eq 0) { '关闭' } else { "状态$($s.VbsStatus)" }) (-not $vbsActive) $(if ($vbsActive) { '游戏机建议关' } else { '影响很小' })
    Row 'Windows 游戏模式' $(if ($s.GameMode -eq 1) { '开' } else { '未确认' }) ($s.GameMode -eq 1) ''
    Row 'GameDVR 后台录制' $(if ($s.GameDvr -eq 0) { '已关闭' } else { '开启' }) ($s.GameDvr -eq 0) '录制会抢 GPU/编码器'
    Row 'Win11 窗口游戏优化' $(if ($s.Win11Opt -eq 1) { '已开' } else { '未设置' }) ($s.Win11Opt -eq 1) '窗口化也能走独立翻转'
    Row '可变刷新率优化(VRR)' $(if ($s.Vrr -eq 1) { '已开' } else { '未设置' }) ($s.Vrr -eq 1) ''
    Row '窗口透明特效' $(if ($s.Transparency -eq 0) { '已关' } else { '开启' }) ($s.Transparency -eq 0) '核显上白送几帧'
    Row '电源方案' $s.PowerScheme ($s.PowerScheme -match '高性能|卓越') ''
    Row '最小处理器状态(AC)' $(if ($null -ne $s.MinCpuAc) { "$($s.MinCpuAc)%" } else { '?' }) ($s.MinCpuAc -ge 99) '提高可减少频率抖动(注意散热)'
    Row '系统定时器精度' "$($s.TimerMs) ms" ($s.TimerMs -le 1) '越小帧时间越稳'
    Row '内核动态节拍' $(if ($s.DynamicTick) { '已关闭' } else { '默认开启' }) ([bool]$s.DynamicTick) 'disabledynamictick'

    # -------- 潜力建议（按收益排序）
    Write-Host ''
    Write-Host '   针对这台机器的 FPS 建议（按收益排序）' -ForegroundColor Cyan
    $tips = @()
    if ($h.GpuDriverDate -and ((Get-Date) - $h.GpuDriverDate).TotalDays -gt 540) {
        $tips += ("显卡驱动太旧（{0:yyyy-MM}，已 {1} 天）：{2}。核显的驱动对帧数影响极大，先去官网更新到最新版，这一步往往比所有系统优化加起来都值。" -f $h.GpuDriverDate, [int]((Get-Date) - $h.GpuDriverDate).TotalDays, $h.GpuName)
    }
    if ($h.GpuIsIntegrated) {
        $tips += '当前是核显：显存和内存共用，帧数上限主要由内存带宽决定。游戏内把分辨率降到 1080p 以下或开渲染缩放 70~80%、关抗锯齿/阴影/后期，收益远大于系统调优。'
    }
    if ($h.RamTotalGb -le 8.5) {
        $tips += ("只有 {0} GB 内存且要和核显共享：进游戏前关掉浏览器/微信/QQ/网盘，把虚拟内存设为固定 8192~12288 MB（避免游戏中临时扩页导致卡顿）。" -f $h.RamTotalGb)
    }
    if ($h.MaxRefreshHz -and $h.MaxRefreshHz -le 61) {
        $tips += '屏幕是 60Hz：把游戏内帧率锁到 60 并开垂直同步/帧生成，比"跑 80 帧但撕裂"体验更好，也能降低核显负载。'
    }
    if ($h.Cores -le 4) {
        $tips += ("CPU 只有 {0} 核 {1} 线程：游戏内关掉后台程序、把物理核独占给游戏（本工具 4 号菜单），并优先降画质而不是降分辨率来减 CPU 绘制调用。" -f $h.Cores, $h.Threads)
    }
    if ($s.VbsStatus -eq 2 -or $s.HvciEnabled -eq 1) {
        if ($vbsActive) {
            $tips += '内存完整性/VBS 有安全服务在跑：2 核 CPU 上关掉能拿到 5~10% 帧数（本工具 3 号菜单可关，需重启；关掉后部分依赖它的反作弊游戏会提示，可随时还原）。'
        } else {
            $tips += 'VBS 处于运行状态但没有加载安全服务（HVCI/凭证保护都关着），对帧数影响很小，可以不动。'
        }
    }
    if ($null -eq $s.Hags) { $tips += '硬件加速 GPU 计划未开启：3 号菜单可开（需重启），核显上通常能降 1~3ms 渲染延迟。' }
    if ($null -eq $s.PowerThrottleOff) { $tips += 'Power Throttling 还开着：进程会被系统按"省电"降频，3 号菜单可关。' }
    if ($s.TimerMs -gt 1) { $tips += ("系统定时器精度是 {0} ms：用 4 号菜单的守护模式提到 0.5ms，能明显改善 1% Low 抖动。" -f $s.TimerMs) }
    if ($h.FreeRamMb -lt 1500) { $tips += ("当前可用内存只有 {0} MB：先用 6 号菜单整理内存再进游戏。" -f $h.FreeRamMb) }
    if ($tips.Count -eq 0) { $tips += '设置层面已经没有明显短板，剩下的靠 3 号菜单套用优化 + 游戏内画质取舍。' }
    $i = 0
    foreach ($t in $tips) { $i++; Write-Host ("   {0}. {1}" -f $i, $t) -ForegroundColor Gray }
    return [pscustomobject]@{ Hardware = $h; Settings = $s; Tips = $tips }
}

# ---------------------------------------------------------------- 瓶颈诊断
function Get-GameProcessChoice {
    $skip = 'System', 'Idle', 'Registry', 'explorer', 'dwm', 'svchost', 'csrss', 'winlogon',
            'powershell', 'pwsh', 'conhost', 'cmd', 'WindowsTerminal', 'SearchHost', 'TextInputHost'
    $list = @(Get-Process -ErrorAction SilentlyContinue |
              Where-Object { $_.MainWindowHandle -ne 0 -and $skip -notcontains $_.ProcessName } |
              Sort-Object -Property @{ Expression = { $_.WorkingSet64 }; Descending = $true } |
              Select-Object -First 15)
    return $list
}

function Show-Diagnose {
    param([string]$ProcName = '')
    Write-Title '帧数瓶颈诊断（实时采样）'
    $target = $null
    if ($ProcName) {
        $target = Get-Process -Name $ProcName -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $target) { Write-Warn "没找到进程 $ProcName"; return }
    } else {
        $list = @(Get-GameProcessChoice)
        if ($list.Count -eq 0) { Write-Warn '没发现带窗口的进程，先把游戏开起来（窗口化也可以）'; return }
        $i = 0
        foreach ($p in $list) { $i++; Write-Host ("   {0,2}) {1,-26} PID {2,-7} 内存 {3} MB" -f $i, $p.ProcessName, $p.Id, [math]::Round($p.WorkingSet64 / 1MB, 0)) -ForegroundColor Gray }
        $sel = Read-Host '   选择正在跑的游戏序号'
        $idx = 0
        if (-not [int]::TryParse($sel, [ref]$idx) -or $idx -lt 1 -or $idx -gt $list.Count) { Write-Warn '无效选择'; return }
        $target = $list[$idx - 1]
    }

    Write-Info ("目标: {0} (PID {1})" -f $target.ProcessName, $target.Id)
    Write-Info ("采样 {0} 秒：GPU 3D 占用 / 整机 CPU / 进程 CPU / 内存..." -f $Seconds)
    Write-Host ''

    $gpu = Measure-GpuUsage -ProcId $target.Id -Samples 10 -IntervalMs 450
    $t0 = $target.TotalProcessorTime
    Start-Sleep -Milliseconds 900
    $target.Refresh()
    $t1 = $target.TotalProcessorTime
    $procCpu = [math]::Round((($t1 - $t0).TotalMilliseconds / 900.0) / [Environment]::ProcessorCount * 100, 1)
    $sysCpu = Measure-SystemCpu -Samples 5 -IntervalMs 300
    $mem = Get-MemStatus

    Write-Host ''
    Write-Host '   采样结果' -ForegroundColor Cyan
    if ($gpu) { Write-Info ("GPU 3D 占用 : 平均 {0}%  峰值 {1}%" -f $gpu.Avg, $gpu.Max) }
    else { Write-Warn 'GPU 占用采不到（该进程可能没用 3D 引擎，或显卡驱动不提供计数器）' }
    Write-Info ("整机 CPU    : {0}%" -f $sysCpu)
    Write-Info ("进程 CPU    : {0}%（占全机 4 线程的百分比）" -f $procCpu)
    if ($mem.FreeMb) { Write-Info ("可用内存    : {0} MB / {1} GB   提交率 {2}%" -f $mem.FreeMb, $mem.TotalGb, $mem.CommitPct) }

    Write-Host ''
    Write-Host '   结论' -ForegroundColor Cyan
    $verdict = ''
    if ($gpu -and $gpu.Avg -ge 90) {
        $verdict = 'GPU 瓶颈：显卡已经吃满。提帧只能靠降画质/降分辨率/开 FSR·XeSS，系统优化空间基本用完了。'
    } elseif ($gpu -and $gpu.Avg -lt 65 -and $procCpu -ge 45) {
        $verdict = 'CPU 瓶颈：GPU 没吃满而 CPU 很忙。优先关后台、绑物理核、关 VBS/HVCI、开高性能电源；游戏内降"绘制距离/阴影/粒子"这类吃 CPU 的选项。'
    } elseif ($gpu -and $gpu.Avg -lt 65 -and $procCpu -lt 45) {
        $verdict = '两头都不忙：帧数大概率被限制（垂直同步/帧率上限/窗口模式合成）或卡在单线程等待。检查游戏内 V-Sync 与限帧设置，确认已开全屏独占。'
    } elseif (-not $gpu) {
        $verdict = '读不到 GPU 计数器，改用整机 CPU 判断：CPU 长期 85% 以上基本就是 CPU 瓶颈。'
    } else {
        $verdict = '负载居中：属于混合瓶颈，优先做系统层优化（3 号菜单）再调画质。'
    }
    Write-Host ("   → $verdict") -ForegroundColor White
    if ($mem.FreeMb -and $mem.FreeMb -lt 1200) {
        Write-Warn ("可用内存只剩 {0} MB：核显要用内存当显存，进游戏前先清内存（6 号菜单）。" -f $mem.FreeMb)
    }
    if ($sysCpu -and $sysCpu -gt 40 -and $procCpu -lt 30) {
        Write-Warn ("整机 CPU {0}% 但游戏只占 {1}%：后台在抢 CPU，用 5/6 号菜单清一遍启动项与服务。" -f $sysCpu, $procCpu)
    }
}

# ---------------------------------------------------------------- 显卡驱动
function Show-DriverGuide {
    Write-Title '显卡驱动体检'
    $h = Get-Hardware
    Write-Info ("GPU   : {0}" -f $h.GpuName)
    Write-Info ("驱动  : {0}" -f $h.GpuDriver)
    if ($h.GpuDriverDate) {
        $days = [int]((Get-Date) - $h.GpuDriverDate).TotalDays
        Write-Info ("日期  : {0:yyyy-MM-dd}（已 {1} 天）" -f $h.GpuDriverDate, $days)
        Write-Host ''
        if ($days -gt 540) { Write-Warn '驱动已经两年以上没更新：核显/独显的驱动更新通常带来 5~30% 的帧数提升，这是本机收益最大的一步。' }
        elseif ($days -gt 270) { Write-Info '驱动偏旧，建议顺手更新到最新。' }
        else { Write-Ok '驱动比较新，不用折腾。' }
    }
    Write-Host ''
    Write-Host '   更新方法（核显/OEM 笔记本常见坑）' -ForegroundColor Cyan
    if ($h.GpuName -match 'Intel') {
        Write-Raw '1) 优先用 Intel 官方 "Driver & Support Assistant"（自动识别并安装 DCH 驱动）'
        Write-Raw '2) 或手动下载：Intel 下载中心 → 图形驱动 → 选 Iris Xe / UHD Graphics 对应型号'
        Write-Raw '3) 华硕/联想等 OEM 机器若提示"制造商驱动"，用设备管理器 → 更新驱动 → 浏览 → 手动选 .inf'
        Write-Raw '4) 装完确认：设备管理器 → 显示适配器 → 属性 → 驱动程序 → 日期应变成最近'
        $url = 'https://www.intel.cn/content/www/cn/zh/download-center/home.html'
    } elseif ($h.GpuName -match 'NVIDIA|GeForce|RTX|GTX') {
        Write-Raw '1) 用 GeForce Experience 或官网驱动页，选 Game Ready Driver'
        Write-Raw '2) 安装时勾选"执行干净安装"可避免残留配置'
        $url = 'https://www.nvidia.cn/Download/index.aspx?lang=cn'
    } elseif ($h.GpuName -match 'AMD|Radeon') {
        Write-Raw '1) 用 AMD Software: Adrenalin Edition 自动检测'
        Write-Raw '2) 装完在 Adrenalin 里关掉 Radeon Chill / 图像锐化等会干扰帧数的选项'
        $url = 'https://www.amd.com/zh-cn/support/download/drivers.html'
    } else {
        $url = 'https://www.intel.cn/content/www/cn/zh/download-center/home.html'
    }
    Write-Host ''
    $ans = Read-Host '   现在打开下载页面? (y/N)'
    if ($ans -match '^[yY]') { try { Start-Process $url } catch { Write-Bad '打不开浏览器，手动访问上面的网址' } }
}


function Invoke-FpsApply {
    Write-Title '一键帧数优化'
    if (-not (Test-Admin)) {
        if ($Silent) { Write-Bad '需要管理员权限：请从 GameBoost 应用里点"以管理员身份重启"'; return }
        Write-Warn '需要管理员权限，正在请求提权...'
        if (Invoke-Elevate -Arguments '-Action apply -NoPause') { Write-Info '已在管理员窗口继续'; Start-Sleep -Seconds 2 }
        return
    }
    $state = Get-State
    if (-not $state) { $state = [pscustomobject]@{} }
    $h = Get-Hardware

    Write-Host ''
    Write-Host '   [1/5] 关掉系统对游戏的限频' -ForegroundColor Cyan
    if (Set-Reg -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' -Name 'PowerThrottlingOff' -Value 1 -Backup -Tag 'powerthrottling') {
        Write-Ok 'Power Throttling = 关闭（进程不再被按省电降频）'
    } else { Write-Bad 'Power Throttling 写入失败' }

    Write-Host ''
    Write-Host '   [2/5] 显卡与渲染管线' -ForegroundColor Cyan
    if (Set-Reg -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -Name 'HwSchMode' -Value 2 -Backup -Tag 'graphicsdrivers') {
        Write-Ok '硬件加速 GPU 计划(HAGS) = 开启（重启生效）'
    } else { Write-Bad 'HAGS 写入失败' }
    if (Set-Reg -Path 'HKCU:\Software\Microsoft\DirectX\GraphicsSettings' -Name 'SwapEffectUpgradeEnable' -Value 1 -Backup -Tag 'dxgfx') {
        Set-Reg -Path 'HKCU:\Software\Microsoft\DirectX\GraphicsSettings' -Name 'VRROptimizeEnable' -Value 1 | Out-Null
        Write-Ok 'Win11 窗口化游戏优化 + VRR 优化 = 开启'
    } else { Write-Bad 'DirectX 设置写入失败' }
    $dx = Get-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' 'DirectXUserGlobalSettings'
    if (-not $dx) {
        Set-Reg -Path 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' -Name 'DirectXUserGlobalSettings' -Value 'SwapEffectUpgradeEnable=1;' -Type 'String' -Backup -Tag 'gpupref' | Out-Null
        Write-Ok '全局 GPU 首选项 = 高性能模式'
    }

    Write-Host ''
    Write-Host '   [3/5] 电源与 CPU 调度' -ForegroundColor Cyan
    if ($h.Cores -le 4) {
        Write-Warn ("CPU 只有 {0} 核：最小处理器状态设 100% 会增加发热，笔记本可能因温度反而掉帧。" -f $h.Cores)
        $ans = if ($Silent) { if ($MinCpu) { 'y' } else { 'n' } } else { Read-Host '   仍然设置 100%（不改散热的前提下更吃频率）? (y/N)' }
        if ($ans -match '^[yY]') {
            & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 100 2>&1 | Out-Null
            & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 100 2>&1 | Out-Null
            Write-Ok '最小处理器状态 = 100%（AC/DC）'
        } else { Write-Info '已跳过（保守，推荐）' }
    } else {
        & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 100 2>&1 | Out-Null
        & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 100 2>&1 | Out-Null
        Write-Ok '最小处理器状态 = 100%（AC/DC）'
    }
    & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMAX 100 2>&1 | Out-Null
    & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100 2>&1 | Out-Null
    & powercfg.exe /setactive SCHEME_CURRENT 2>&1 | Out-Null
    Write-Ok '最大处理器状态 100% + 核心不挂起'

    Write-Host ''
    Write-Host '   [4/5] 桌面合成与录制' -ForegroundColor Cyan
    if (Set-Reg -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'EnableTransparency' -Value 0 -Backup -Tag 'transparency') {
        Write-Ok '窗口透明特效 = 关闭（核显上能白拿几帧）'
    }
    Set-Reg -Path 'HKCU:\Software\Microsoft\GameBar' -Name 'ShowStartupPanel' -Value 0 | Out-Null
    Set-Reg -Path 'HKCU:\Software\Microsoft\GameBar' -Name 'UseNexusForGameBarEnabled' -Value 0 | Out-Null
    Set-Reg -Path 'HKCU:\System\GameConfigStore' -Name 'GameDVR_Enabled' -Value 0 -Backup -Tag 'gamedvr' | Out-Null
    Write-Ok 'GameBar 启动提示 / GameDVR 录制 = 关闭'

    Write-Host ''
    Write-Host '   [5/5] 安全虚拟化（可选项，收益最直接也最需要确认）' -ForegroundColor Cyan
    $vbs = $null
    try { $vbs = [int](Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop).VirtualizationBasedSecurityStatus } catch {}
    $hvci = Get-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled'
    if ($vbs -eq 2 -or $hvci -eq 1) {
        Write-Warn ("检测到 VBS={0} HVCI={1}：它会在虚拟化层拦截每次内存调用，{2} 核机器上通常吃掉 5~10% 游戏帧数。" -f $vbs, $hvci, $h.Cores)
        $ans = if ($Silent) { if ($Vbs) { 'y' } else { 'n' } } else { Read-Host '   关闭 VBS / 内存完整性?（需重启；关掉后"内存完整性"变灰，部分反作弊游戏可能提示，可随时还原）(y/N)' }
        if ($ans -match '^[yY]') {
            Set-Reg -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' -Name 'Enabled' -Value 0 -Backup -Tag 'hvci' | Out-Null
            Set-Reg -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard' -Name 'EnableVirtualizationBasedSecurity' -Value 0 -Backup -Tag 'vbs' | Out-Null
            Write-Ok 'VBS / HVCI = 关闭（重启后生效，任务管理器"虚拟化: 已禁用"）'
        } else { Write-Info '已保留（安全优先，帧数影响约 5~10%）' }
    } else {
        Write-Ok 'VBS / HVCI 已经是关闭状态，无需处理'
    }

    Write-Host ''
    Write-Host '   进阶：内核动态节拍' -ForegroundColor Cyan
    Write-Info '关闭动态节拍能让调度更准（帧时间更稳），代价是待机功耗略升。'
    $ans = if ($Silent) { if ($Tick) { 'y' } else { 'n' } } else { Read-Host '   设置 disabledynamictick=yes?（需重启，可还原）(y/N)' }
    if ($ans -match '^[yY]') {
        & bcdedit.exe /set disabledynamictick yes 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Ok 'disabledynamictick = yes（重启生效）' }
        else { Write-Bad 'bcdedit 失败（安全启动/固件限制）' }
    }

    $state | Add-Member -NotePropertyName LastFpsApply -NotePropertyValue (Get-Date).ToString('s') -Force
    $state | Add-Member -NotePropertyName BackupDir -NotePropertyValue (Get-BackupDir) -Force
    Save-State $state

    Write-Title '完成'
    Write-Ok '帧数优化已写入。**重启一次**才全部生效（HAGS / VBS / 动态节拍都要重启）。'
    Write-Info '进游戏前再跑一次 4 号菜单（定时器守护）+ 6 号菜单（内存整理），效果叠加。'
    Write-Info ("备份目录: {0}" -f (Get-BackupDir))
}

function Invoke-FpsRestore {
    Write-Title '还原帧数优化'
    $ans = Read-Host '   确认回滚本模块的所有改动? (y/N)'
    if ($ans -notmatch '^[yY]') { Write-Info '已取消'; return }
    $state = Get-State
    $dir = $null
    if ($state -and $state.BackupDir -and (Test-Path -LiteralPath $state.BackupDir)) { $dir = $state.BackupDir }
    elseif (Test-Path -LiteralPath $Script:BackRoot) {
        $dir = @(Get-ChildItem -LiteralPath $Script:BackRoot -Directory | Sort-Object Name -Descending | Select-Object -First 1).FullName
    }
    $n = 0
    if ($dir) {
        foreach ($r in @(Get-ChildItem -LiteralPath $dir -Filter '*.reg' -ErrorAction SilentlyContinue)) {
            & reg.exe import "$($r.FullName)" 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) { $n++ }
        }
    }
    if ($n -gt 0) { Write-Ok ("已导入 {0} 个注册表备份" -f $n) } else { Write-Warn '没有找到注册表备份，按默认值回写' }

    Set-Reg -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' -Name 'PowerThrottlingOff' -Value 0 | Out-Null
    Set-Reg -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'EnableTransparency' -Value 1 | Out-Null
    & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 5 2>&1 | Out-Null
    & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 5 2>&1 | Out-Null
    & powercfg.exe /setactive SCHEME_CURRENT 2>&1 | Out-Null
    Write-Ok 'Power Throttling / 透明特效 / 最小处理器状态 = 默认'
    if (Test-Admin) {
        & bcdedit.exe /deletevalue disabledynamictick 2>&1 | Out-Null
        Write-Ok 'disabledynamictick = 已移除'
    }
    Write-Warn 'HAGS 与 VBS 的还原需要重启；若导入备份后仍显示开启，重启一次即可。'
}

# ---------------------------------------------------------------- 单游戏图形配置
function Set-GameGraphicsProfile {
    param([string]$ExePath)
    Write-Title '单游戏图形配置'
    if (-not $ExePath) {
        Write-Info '把游戏 exe 的完整路径粘进来（或直接把 exe 拖到本窗口）'
        $ExePath = Read-Host '   游戏 exe'
    }
    $ExePath = $ExePath.Trim('"', ' ', "'")
    if (-not (Test-Path -LiteralPath $ExePath)) { Write-Warn "找不到文件: $ExePath"; return }
    $name = [System.IO.Path]::GetFileName($ExePath)
    Write-Info ("目标: {0}" -f $ExePath)

    # 1) GPU 高性能偏好（双显卡机器上强制走独显）
    $prefKey = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
    if (-not (Test-Path -LiteralPath $prefKey)) { New-Item -Path $prefKey -Force | Out-Null }
    try {
        New-ItemProperty -Path $prefKey -Name $ExePath -PropertyType String -Value 'GpuPreference=2;' -Force -ErrorAction Stop | Out-Null
        Write-Ok 'GPU 首选项 = 高性能（双显卡时强制走独显）'
    } catch { Write-Bad "GPU 首选项写入失败: $($_.Exception.Message)" }

    # 2) 关闭全屏优化（减少 DWM 合成介入）
    $layerKey = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
    if (-not (Test-Path -LiteralPath $layerKey)) { New-Item -Path $layerKey -Force | Out-Null }
    try {
        $cur = Get-Reg $layerKey $ExePath
        $val = if ($cur) { $cur } else { '~ DISABLEDXMAXIMIZEDWINDOWEDMODE' }
        if ($val -notmatch 'DISABLEDXMAXIMIZEDWINDOWEDMODE') { $val = "$val DISABLEDXMAXIMIZEDWINDOWEDMODE" }
        New-ItemProperty -Path $layerKey -Name $ExePath -PropertyType String -Value $val -Force -ErrorAction Stop | Out-Null
        Write-Ok '全屏优化 = 关闭（独占全屏更直接，延迟更低）'
    } catch { Write-Bad "全屏优化设置失败: $($_.Exception.Message)" }

    # 3) 兼容性标记：高 DPI 缩放不参与（避免被拉伸导致模糊+额外合成）
    try {
        $val2 = Get-Reg $layerKey $ExePath
        if ($val2 -notmatch 'HIGHDPIAWARE') {
            New-ItemProperty -Path $layerKey -Name $ExePath -PropertyType String -Value ("$val2 HIGHDPIAWARE").Trim() -Force | Out-Null
        }
        Write-Ok 'DPI 缩放策略 = 应用自行处理（避免系统缩放带来额外合成）'
    } catch {}

    Write-Host ''
    Write-Info ("已写好 {0} 的配置。下次启动游戏生效。" -f $name)
    Write-Info '想撤销：删掉注册表 HKCU\Software\Microsoft\DirectX\UserGpuPreferences 下对应项，以及 AppCompatFlags\Layers 下对应项。'
}

# ---------------------------------------------------------------- 内存整理
function Clear-BackgroundMemory {
    Write-Title '内存整理（核显机器收益明显）'
    [void](Get-TimerResolution)
    $keep = @('System', 'Idle', 'Registry', 'Memory Compression', 'csrss', 'wininit', 'winlogon',
              'services', 'lsass', 'smss', 'dwm')
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $keep -notcontains $_.ProcessName })
    $before = (Get-MemStatus).FreeMb
    $trimmed = 0; $freed = 0.0
    foreach ($p in $procs) {
        try {
            if ($p.WorkingSet64 -lt 30MB) { continue }
            $h = [FpsNative]::OpenProcess(0x0500, $false, $p.Id)
            if ($h -ne [IntPtr]::Zero) {
                $ws = $p.WorkingSet64
                if ([FpsNative]::EmptyWorkingSet($h)) {
                    $trimmed++
                    Start-Sleep -Milliseconds 2
                    try { $p.Refresh(); $freed += [math]::Max(0, ($ws - $p.WorkingSet64)) / 1MB } catch {}
                }
                [void][FpsNative]::CloseHandle($h)
            }
        } catch {}
    }
    $after = (Get-MemStatus).FreeMb
    Write-Ok ("整理了 {0} 个进程的工作集" -f $trimmed)
    if ($before -and $after) {
        Write-Info ("可用内存: {0} MB → {1} MB" -f $before, $after)
    }
    Write-Warn '整理只影响"暂时不用的内存页"，被换出的页面再次访问会略慢；刚整理完前几秒有轻微卡顿是正常的。'
}

# ---------------------------------------------------------------- 启动项
function Get-StartupItems {
    $items = @()
    $keys = @(
        @{ Hive = 'HKCU'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' },
        @{ Hive = 'HKLM'; Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' },
        @{ Hive = 'HKLM'; Path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' }
    )
    foreach ($k in $keys) {
        if (-not (Test-Path -LiteralPath $k.Path)) { continue }
        $p = Get-Item -LiteralPath $k.Path
        foreach ($n in $p.GetValueNames()) {
            $items += [pscustomobject]@{ Hive = $k.Hive; Path = $k.Path; Name = $n; Cmd = "$($p.GetValue($n))" }
        }
    }
    $folders = @(
        [Environment]::GetFolderPath('Startup'),
        "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp"
    )
    foreach ($f in $folders) {
        if (-not (Test-Path -LiteralPath $f)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $f -File -ErrorAction SilentlyContinue)) {
            $items += [pscustomobject]@{ Hive = 'File'; Path = $f; Name = $file.Name; Cmd = $file.FullName }
        }
    }
    return $items
}

function Show-StartupTrim {
    Write-Title '启动项精简（减少开机后台抢资源）'
    $items = @(Get-StartupItems)
    if ($items.Count -eq 0) { Write-Info '没有发现启动项。'; return }
    $i = 0
    foreach ($it in $items) {
        $i++
        $cmd = $it.Cmd
        if ($cmd.Length -gt 62) { $cmd = $cmd.Substring(0, 62) + '...' }
        Write-Host ("   {0,2}) [{1}] {2}" -f $i, $it.Hive, $it.Name) -ForegroundColor Gray
        Write-Raw ("     $cmd")
    }
    Write-Host ''
    Write-Info '输入要禁用的序号（多个用逗号，如 1,3,5）；回车取消。禁用的项会记进备份，7 号菜单可恢复。'
    $sel = Read-Host '   序号'
    if (-not $sel) { Write-Info '已取消'; return }
    $idx = @($sel.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
    $state = Get-State
    if (-not $state) { $state = [pscustomobject]@{} }
    $saved = @()
    if ($state.StartupDisabled) { $saved += @($state.StartupDisabled) }
    foreach ($n in $idx) {
        if ($n -lt 1 -or $n -gt $items.Count) { continue }
        $it = $items[$n - 1]
        try {
            if ($it.Hive -eq 'File') {
                $bak = Join-Path (Get-BackupDir) 'startup'
                if (-not (Test-Path -LiteralPath $bak)) { New-Item -ItemType Directory -Path $bak -Force | Out-Null }
                Move-Item -LiteralPath $it.Cmd -Destination $bak -Force -ErrorAction Stop
                Write-Ok ("已移出启动文件夹: {0}" -f $it.Name)
            } else {
                Remove-ItemProperty -Path $it.Path -Name $it.Name -ErrorAction Stop
                Write-Ok ("已移除启动项: [{0}] {1}" -f $it.Hive, $it.Name)
            }
            $saved += [pscustomobject]@{ Hive = $it.Hive; Path = $it.Path; Name = $it.Name; Cmd = $it.Cmd }
        } catch {
            Write-Bad ("{0} 处理失败: {1}" -f $it.Name, $_.Exception.Message)
        }
    }
    $state | Add-Member -NotePropertyName StartupDisabled -NotePropertyValue $saved -Force
    Save-State $state
    if ($saved.Count -gt 0) { Write-Info ("已记录 {0} 项，可随时恢复" -f $saved.Count) }
}

function Restore-StartupItems {
    $state = Get-State
    if (-not $state -or -not $state.StartupDisabled) { Write-Info '没有需要恢复的启动项。'; return }
    $n = 0
    foreach ($it in @($state.StartupDisabled)) {
        try {
            if ($it.Hive -eq 'File') {
                $leaf = Split-Path -Leaf $it.Cmd
                $src = $null
                if (Test-Path -LiteralPath $Script:BackRoot) {
                    $src = @(Get-ChildItem -LiteralPath $Script:BackRoot -Recurse -File -Filter $leaf -ErrorAction SilentlyContinue |
                             Select-Object -First 1).FullName
                }
                if ($src) { Move-Item -LiteralPath $src -Destination $it.Cmd -Force -ErrorAction Stop; $n++ }
            } else {
                if (-not (Test-Path -LiteralPath $it.Path)) { New-Item -Path $it.Path -Force | Out-Null }
                New-ItemProperty -Path $it.Path -Name $it.Name -Value $it.Cmd -PropertyType String -Force -ErrorAction Stop | Out-Null
                $n++
            }
        } catch {}
    }
    Write-Ok ("已恢复 {0} 个启动项" -f $n)
}

# ---------------------------------------------------------------- 服务精简
function Show-ServiceTrim {
    Write-Title '服务精简（保守清单）'
    $list = @(
        @{ Name = 'DiagTrack';        Desc = '连接用户体验和遥测（后台常驻上报）' },
        @{ Name = 'dmwappushservice'; Desc = 'WAP 推送消息路由' },
        @{ Name = 'MapsBroker';       Desc = '已下载地图管理' },
        @{ Name = 'RetailDemo';       Desc = '零售演示模式' },
        @{ Name = 'WMPNetworkSvc';    Desc = 'WMP 媒体共享' },
        @{ Name = 'Fax';              Desc = '传真' },
        @{ Name = 'lfsvc';            Desc = '地理位置服务' },
        @{ Name = 'RemoteRegistry';   Desc = '远程注册表' },
        @{ Name = 'WalletService';    Desc = '钱包服务' },
        @{ Name = 'XblGameSave';      Desc = 'Xbox 云存档（不用 Xbox 才关）' }
    )
    Write-Info '只动这几个纯后台服务，不动音频/网络/输入，游戏不会受影响：'
    $i = 0
    $cur = @()
    foreach ($s in $list) {
        $i++
        $svc = Get-Service -Name $s.Name -ErrorAction SilentlyContinue
        $st = if ($svc) { "$($svc.Status)/$($svc.StartType)" } else { '不存在' }
        $cur += [pscustomobject]@{ Item = $s; Service = $svc }
        Write-Host ("   {0,2}) {1}{2}{3}" -f $i, (Pad-Disp $s.Name 22), (Pad-Disp $st 22), $s.Desc) -ForegroundColor Gray
    }
    Write-Host ''
    Write-Info '输入要停用并禁用的序号（多个用逗号）；回车改为全部保守项（不含 Xbox 云存档）。'
    $sel = Read-Host '   序号'
    $idx = @()
    if (-not $sel) { $idx = @(1, 2, 3, 4, 5, 6, 7, 9) }
    else { $idx = @($sel.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ }) }
    if (-not (Test-Admin)) { Write-Bad '需要管理员权限，请从提权窗口运行'; return }
    $state = Get-State
    if (-not $state) { $state = [pscustomobject]@{} }
    $saved = @()
    if ($state.ServiceBackup) { $saved += @($state.ServiceBackup) }
    foreach ($n in $idx) {
        if ($n -lt 1 -or $n -gt $list.Count) { continue }
        $name = $list[$n - 1].Name
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $svc) { continue }
        $saved += [pscustomobject]@{ Name = $name; StartType = "$($svc.StartType)" }
        try {
            if ($svc.Status -eq 'Running') { Stop-Service -Name $name -Force -ErrorAction SilentlyContinue }
            Set-Service -Name $name -StartupType Disabled -ErrorAction Stop
            Write-Ok ("{0} = 已停止并禁用" -f $name)
        } catch { Write-Bad ("{0} 处理失败: {1}" -f $name, $_.Exception.Message) }
    }
    $state | Add-Member -NotePropertyName ServiceBackup -NotePropertyValue $saved -Force
    Save-State $state
    Write-Info '7 号菜单可把服务启动类型恢复原状。'
}

function Restore-Services {
    $state = Get-State
    if (-not $state -or -not $state.ServiceBackup) { Write-Info '没有服务备份。'; return }
    if (-not (Test-Admin)) { Write-Bad '需要管理员权限'; return }
    foreach ($s in @($state.ServiceBackup)) {
        try {
            Set-Service -Name $s.Name -StartupType $s.StartType -ErrorAction Stop
            Write-Ok ("{0} → {1}" -f $s.Name, $s.StartType)
        } catch {}
    }
}

# ---------------------------------------------------------------- 自检
function Invoke-SelfTest {
    Write-Title '自检'
    $script:stPass = 0; $script:stFail = 0
    function T { param([string]$n, [scriptblock]$b)
        try { if (& $b) { Write-Ok $n; $script:stPass++ } else { Write-Bad "$n → false"; $script:stFail++ } }
        catch { Write-Bad "$n → $($_.Exception.Message)"; $script:stFail++ }
    }
    T '读取硬件信息' { $h = Get-Hardware; $h.CpuName -and $h.Cores -gt 0 }
    T '读取设置状态' { $s = Get-FpsSettings; $null -ne $s.TimerMs -and $s.PowerScheme }
    T '定时器查询/设置/还原' {
        [void](Get-TimerResolution)
        $ok = Set-TimerResolution -Ms 0.5 -Enable $true
        [void](Get-TimerResolution)
        $low = $Script:TimerCurMs
        [void](Set-TimerResolution -Ms 0.5 -Enable $false)
        $ok -and $low -le 1
    }
    T 'GPU 计数器可读' { $c = Get-Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction SilentlyContinue; $c.CounterSamples.Count -gt 0 }
    T 'CPU 计数器可读' { $c = Get-Counter '\Processor(_Total)\% Processor Time' -ErrorAction SilentlyContinue; $c.CounterSamples.Count -gt 0 }
    T '内存状态可读' { $m = Get-MemStatus; $m.FreeMb -gt 0 }
    T '启动项枚举' { @(Get-StartupItems).Count -ge 0 }
    T '注册表写入/删除' {
        $k = 'HKCU:\Software\FpsBoostSelfTest'
        Set-Reg -Path $k -Name 'Probe' -Value 7 | Out-Null
        $v = Get-Reg $k 'Probe'
        Remove-Item -Path $k -Recurse -Force -ErrorAction SilentlyContinue
        $v -eq 7
    }
    T '工作集整理 API' {
        $h = [FpsNative]::OpenProcess(0x0500, $false, $PID)
        if ($h -eq [IntPtr]::Zero) { return $false }
        $r = [FpsNative]::EmptyWorkingSet($h)
        [void][FpsNative]::CloseHandle($h)
        [bool]$r
    }
    Write-Host ''
    if ($script:stFail -eq 0) { Write-Ok ("全部通过 ({0}/{0})" -f $script:stPass) }
    else { Write-Warn ("通过 {0}，失败 {1}" -f $script:stPass, $script:stFail) }
    Write-Info ("管理员权限: {0}" -f $(if (Test-Admin) { '是' } else { '否（apply/服务精简需提权）' }))
}

# ---------------------------------------------------------------- 菜单
function Show-Banner {
    param([string]$Sub = '')
    Clear-Host
    Write-Host @'
   ____  ____  ____  ____                 _
  |  ___|  _ \/ ___||  _ \  ___   ___  _| |_
  | |_  | |_) \___ \| |_) |/ _ \ / _ \/ _| __|
  |  _| |  __/ ___) |  __/| (_) | (_) \__ \ |_
  |_|   |_|   |____/|_|    \___/ \___/|___/\__|
'@ -ForegroundColor DarkCyan
    Write-Host '           帧数优化 · 让游戏多跑几帧、少卡几下' -ForegroundColor Cyan
    if ($Sub) { Write-Host ("           $Sub") -ForegroundColor DarkGray }
    Write-Host ('   ' + ('-' * 56)) -ForegroundColor DarkGray
    Write-Host ("   权限: {0}" -f $(if (Test-Admin) { '管理员' } else { '普通（3/5/6 号需提权）' })) -ForegroundColor DarkGray
    Write-Host ''
}
function Show-Menu {
    Write-Host '   [1] 硬件与帧数潜力体检（含针对本机的建议）' -ForegroundColor White
    Write-Host '   [2] 瓶颈诊断（GPU/CPU 实测占用，判断该降什么）' -ForegroundColor White
    Write-Host '   [3] 一键帧数优化（HAGS/节流/合成/VBS）' -ForegroundColor White
    Write-Host '   [4] 定时器精度守护（0.5ms，改善 1% Low）' -ForegroundColor White
    Write-Host '   [5] 单游戏图形配置（独显偏好+关全屏优化）' -ForegroundColor White
    Write-Host '   [6] 内存整理（核显机器收益明显）' -ForegroundColor White
    Write-Host '   [7] 启动项 / 服务精简 + 全部还原' -ForegroundColor White
    Write-Host '   [8] 显卡驱动体检（最容易被忽略的大头）' -ForegroundColor White
    Write-Host '   [0] 返回' -ForegroundColor White
    Write-Host ''
}
function Invoke-MenuLoop {
    while ($true) {
        Show-Banner
        Show-Menu
        $sel = Read-Host '   请输入序号'
        switch ($sel) {
            '1' { Show-Profile | Out-Null; Read-Host '   回车返回' | Out-Null }
            '2' { Show-Diagnose -ProcName $Proc ; Read-Host '   回车返回' | Out-Null }
            '3' { Invoke-FpsApply ; Read-Host '   回车返回' | Out-Null }
            '4' {
                $t = Read-Host '   守护哪个进程名?（回车=定时保持，输入游戏进程名如 game = 游戏退出后自动还原）'
                Start-TimerGuard -Target $t
                Read-Host '   回车返回' | Out-Null
            }
            '5' { Set-GameGraphicsProfile -ExePath '' ; Read-Host '   回车返回' | Out-Null }
            '6' { Clear-BackgroundMemory ; Read-Host '   回车返回' | Out-Null }
            '7' {
                Show-Banner '启动项 / 服务 / 还原'
                Write-Host '   [1] 查看并禁用启动项' -ForegroundColor White
                Write-Host '   [2] 保守服务精简' -ForegroundColor White
                Write-Host '   [3] 全部还原（注册表 + 启动项 + 服务 + 定时节拍）' -ForegroundColor White
                Write-Host '   [0] 返回' -ForegroundColor White
                $s2 = Read-Host '   序号'
                if ($s2 -eq '1') { Show-StartupTrim ; Read-Host '   回车返回' | Out-Null }
                elseif ($s2 -eq '2') { Show-ServiceTrim ; Read-Host '   回车返回' | Out-Null }
                elseif ($s2 -eq '3') {
                    Restore-StartupItems
                    Restore-Services
                    Invoke-FpsRestore
                    Read-Host '   回车返回' | Out-Null
                }
            }
            '8' { Show-DriverGuide ; Read-Host '   回车返回' | Out-Null }
            '0' { return }
            default { Write-Warn '无效序号'; Start-Sleep -Milliseconds 600 }
        }
    }
}

# ---------------------------------------------------------------- 入口
switch ($Action) {
    'profile'   { Show-Profile | Out-Null }
    'diagnose'  { Show-Diagnose -ProcName $Proc }
    'apply'     { Invoke-FpsApply }
    'restore'   { Invoke-FpsRestore }
    'timer'     { Start-TimerGuard -Target $Proc }
    'gamecfg'   { Set-GameGraphicsProfile -ExePath $Exe }
    'cleanmem'  { Clear-BackgroundMemory }
    'startup'   { Show-StartupTrim }
    'services'  { Show-ServiceTrim }
    'driver'    { Show-DriverGuide }
    'selftest'  { Invoke-SelfTest }
    default     { Invoke-MenuLoop }
}
if (-not $NoPause -and $Action -ne 'menu') {
    Write-Host ''
    Read-Host '   按回车退出' | Out-Null
}
