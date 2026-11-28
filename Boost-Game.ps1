#requires -version 5.1
<#
=======================================================================
 单游戏加速启动器  Boost-Game.ps1
 ---------------------------------------------------------------------
 用法（可以做成桌面快捷方式）：
   powershell -NoProfile -ExecutionPolicy Bypass -File "Boost-Game.ps1" -Exe "D:\Games\xxx\game.exe"
   powershell -NoProfile -ExecutionPolicy Bypass -File "Boost-Game.ps1"            # 从已运行游戏里选
   powershell -NoProfile -ExecutionPolicy Bypass -File "Boost-Game.ps1" -Exe "..." -Affinity -Clean
 参数：
   -Exe       游戏可执行文件完整路径（含空格请加引号）
   -Affinity  把游戏绑到物理核心（避免超线程争抢，帧时间更稳）
   -Clean     启动前结束网盘/下载器/云同步等占带宽程序
   -Keep      游戏运行期间持续守护优先级（被系统降级会自动提回来）
   -Priority  High | AboveNormal | Normal   （默认 High）
=======================================================================
#>
[CmdletBinding()]
param(
    [string]$Exe = '',
    [switch]$Affinity,
    [switch]$Clean,
    [switch]$Keep,
    [switch]$Fps,
    [ValidateSet('High', 'AboveNormal', 'Normal')]
    [string]$Priority = 'High'
)

$ErrorActionPreference = 'Continue'
function Say  { param([string]$t, [string]$c = 'Gray') Write-Host "   $t" -ForegroundColor $c }
function Ok   { param([string]$t) Write-Host "   [√] $t" -ForegroundColor Green }
function Warn { param([string]$t) Write-Host "   [!] $t" -ForegroundColor Yellow }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

function Set-PriorityOn {
    param([System.Diagnostics.Process]$p, [string]$Level)
    $cls = switch ($Level) {
        'High'        { [System.Diagnostics.ProcessPriorityClass]::High }
        'AboveNormal' { [System.Diagnostics.ProcessPriorityClass]::AboveNormal }
        default       { [System.Diagnostics.ProcessPriorityClass]::Normal }
    }
    try { $p.PriorityClass = $cls; return $true } catch { return $false }
}

function Set-PhysicalAffinity {
    param([System.Diagnostics.Process]$p)
    try {
        $cores = [Environment]::ProcessorCount
        $val = 0L
        for ($i = 0; $i -lt $cores; $i += 2) { $val = $val -bor ([int64]1 -shl $i) }
        if ($val -eq 0) { return $false }
        $p.ProcessorAffinity = [IntPtr]$val
        return $true
    } catch { return $false }
}

function Clear-Hogs {
    $names = 'OneDrive', 'Dropbox', 'GoogleDriveFS', 'BaiduNetdisk', 'baidunetdisk', 'Xunlei',
             'ThunderPlatform', 'qbittorrent', 'BitTorrent', 'uTorrent', 'Transmission', 'IDMan',
             'Motrix', 'FreeDownloadManager', 'wpscloudsvr', 'wpscenter', 'AliyunNet', 'SyncFolder'
    $n = 0
    foreach ($name in $names) {
        foreach ($p in @(Get-Process -Name $name -ErrorAction SilentlyContinue)) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop; $n++ } catch {}
        }
    }
    if ($n -gt 0) { Ok "已结束 $n 个占带宽后台进程" } else { Say '没有需要清理的后台进程' }
}

function Set-GamePowerPlan {
    if (-not $isAdmin) { return }
    foreach ($g in '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c', 'e9a42b02-d5df-448d-aa00-03f14749eb61') {
        & powercfg.exe /setactive $g 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { Ok '电源方案 = 高性能'; return }
    }
}

Write-Host ''
Write-Host '   ======================================================' -ForegroundColor DarkCyan
Write-Host '     游戏加速启动器' -ForegroundColor Cyan
Write-Host '   ======================================================' -ForegroundColor DarkCyan

if ($Clean) { Clear-Hogs }
Set-GamePowerPlan

# ---- 取得目标进程
$target = $null
if ($Exe) {
    if (-not (Test-Path -LiteralPath $Exe)) {
        Warn "找不到文件: $Exe"
        Read-Host '   按回车退出' | Out-Null
        exit 1
    }
    $procName = [System.IO.Path]::GetFileNameWithoutExtension($Exe)
    $running = @(Get-Process -Name $procName -ErrorAction SilentlyContinue)
    if ($running.Count -eq 0) {
        Say "正在启动: $Exe" 'White'
        try { Start-Process -FilePath $Exe -WorkingDirectory (Split-Path -Parent $Exe) | Out-Null }
        catch { Warn "启动失败: $($_.Exception.Message)"; Read-Host '   按回车退出' | Out-Null; exit 1 }
        for ($i = 0; $i -lt 60; $i++) {
            Start-Sleep -Milliseconds 500
            $running = @(Get-Process -Name $procName -ErrorAction SilentlyContinue)
            if ($running.Count -gt 0) { break }
        }
    } else {
        Say "检测到游戏已在运行: $procName" 'White'
    }
    $target = $running | Sort-Object StartTime -Descending | Select-Object -First 1
} else {
    $skip = 'System', 'Idle', 'Registry', 'explorer', 'dwm', 'svchost', 'csrss', 'winlogon',
            'powershell', 'pwsh', 'conhost', 'cmd', 'WindowsTerminal', 'SearchHost', 'TextInputHost'
    $list = @(Get-Process -ErrorAction SilentlyContinue |
              Where-Object { $_.MainWindowHandle -ne 0 -and $skip -notcontains $_.ProcessName } |
              Sort-Object -Property @{ Expression = { $_.WorkingSet64 }; Descending = $true } |
              Select-Object -First 15)
    if ($list.Count -eq 0) { Warn '没发现带窗口的进程，请先把游戏打开。'; Read-Host '   按回车退出' | Out-Null; exit 1 }
    $i = 0
    foreach ($p in $list) { $i++; Write-Host ("   {0,2}) {1,-26} PID {2}" -f $i, $p.ProcessName, $p.Id) -ForegroundColor Gray }
    $sel = Read-Host '   选择要加速的进程序号'
    $idx = 0
    if (-not [int]::TryParse($sel, [ref]$idx) -or $idx -lt 1 -or $idx -gt $list.Count) {
        Warn '无效选择'; Read-Host '   按回车退出' | Out-Null; exit 1
    }
    $target = $list[$idx - 1]
}

if (-not $target) { Warn '没拿到目标进程。'; Read-Host '   按回车退出' | Out-Null; exit 1 }
Say ("目标: {0}  (PID {1})" -f $target.ProcessName, $target.Id) 'White'

if (Set-PriorityOn -p $target -Level $Priority) { Ok "进程优先级 = $Priority" }
else { Warn '优先级设置失败（游戏有反作弊保护时会拒绝，属正常）' }

if ($Affinity) {
    if (Set-PhysicalAffinity -p $target) { Ok '已绑定物理核心（跳过超线程逻辑核）' }
    else { Warn 'CPU 亲和性设置失败' }
}

# 同款子进程也一起提
$siblings = @(Get-Process -Name $target.ProcessName -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $target.Id })
if ($siblings.Count -gt 0) {
    foreach ($s in $siblings) { Set-PriorityOn -p $s -Level 'AboveNormal' | Out-Null }
    Ok ("同款子进程 {0} 个已提到 AboveNormal" -f $siblings.Count)
}

if ($Fps) {
    $fpsScript = Join-Path (Split-Path -Parent $PSCommandPath) 'FpsBoost.ps1'
    if (Test-Path -LiteralPath $fpsScript) {
        if ($Exe) {
            Say '写入本游戏的图形配置（GPU 高性能 + 关全屏优化）...' 'DarkGray'
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fpsScript -Action gamecfg -Exe $Exe -NoPause 2>&1 |
                Where-Object { $_ -match '√|×|·' } | ForEach-Object { Write-Host "   $_" -ForegroundColor Gray }
        }
        try {
            if (-not ('FpsTimerWin' -as [type])) {
                Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class FpsTimerWin {
    [DllImport("ntdll.dll")] public static extern int NtSetTimerResolution(uint desired, bool set, out uint actual);
}
'@ -ErrorAction Stop
            }
            $actual = [uint32]0
            $rc = [FpsTimerWin]::NtSetTimerResolution(5000, $true, [ref]$actual)
            if ($rc -eq 0) { Ok ("系统定时器精度 = {0} ms（帧时间更稳，本窗口关闭后自动还原）" -f [math]::Round($actual / 10000.0, 4)) }
        } catch { Warn '定时器精度设置失败（不影响其他加速项）' }
    } else { Warn '找不到 FpsBoost.ps1，跳过帧数配置' }
}

if ($Keep) {
    Say '守护模式：游戏退出前会持续把优先级顶回去（关闭窗口即停止）' 'DarkGray'
    $lostTimes = 0
    while ($true) {
        Start-Sleep -Seconds 5
        $p = Get-Process -Id $target.Id -ErrorAction SilentlyContinue
        if (-not $p) { break }
        try {
            if ($p.PriorityClass.ToString() -ne $Priority) {
                if (Set-PriorityOn -p $p -Level $Priority) { $lostTimes++; Say "优先级被系统改写，已恢复（第 $lostTimes 次）" 'DarkGray' }
            }
        } catch {}
        if ($Affinity -and $p.ProcessorAffinity -ne [IntPtr]0) { }
    }
    Say '游戏已退出，加速会话结束。' 'DarkGray'
} else {
    Say '加速完成。可用 -Keep 参数开启优先级守护。' 'DarkGray'
    if (-not $Exe) { Read-Host '   按回车退出' | Out-Null }
}
