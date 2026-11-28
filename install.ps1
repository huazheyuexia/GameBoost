#requires -version 5.1
<#
=======================================================================
 GameBoost 一键安装 / 修复
 ---------------------------------------------------------------------
 做三件事：
   1. 检查环境（Windows / PowerShell 版本）
   2. 下载录屏组件 ffmpeg 到 app\tools\（国内镜像优先，失败退官网）
   3. 在桌面创建「游戏助手 GameBoost」快捷方式
 用法：
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
   powershell ... -File .\install.ps1 -SkipFfmpeg      # 只要网络/帧数功能
   powershell ... -File .\install.ps1 -NoShortcut      # 不建桌面快捷方式
=======================================================================
#>
[CmdletBinding()]
param(
    [switch]$SkipFfmpeg,
    [switch]$NoShortcut,
    [switch]$Launch
)

$ErrorActionPreference = 'Continue'
$Root = $PSScriptRoot
if (-not $Root) { $Root = Split-Path -Parent $MyInvocation.MyCommand.Definition }
$AppDir = Join-Path $Root 'app'
$ToolDir = Join-Path $AppDir 'tools'
$Vbs = Join-Path $AppDir '启动GameBoost.vbs'
$Ico = Join-Path $AppDir 'app.ico'

function Line { param([string]$t = '') Write-Host $t }
function Ok   { param([string]$t) Write-Host "  [√] $t" -ForegroundColor Green }
function Warn { param([string]$t) Write-Host "  [!] $t" -ForegroundColor Yellow }
function Bad  { param([string]$t) Write-Host "  [×] $t" -ForegroundColor Red }
function Step { param([string]$t) Write-Host ""; Write-Host "== $t" -ForegroundColor Cyan }

Line ''
Write-Host '  GameBoost 安装程序' -ForegroundColor Cyan
Write-Host '  游戏网络 / 帧数 / 录屏 / 浮窗' -ForegroundColor DarkGray
Write-Host ('  ' + ('-' * 56)) -ForegroundColor DarkGray

# ---------------------------------------------------------------- 1. 环境
Step '1/3 检查环境'
if ([Environment]::OSVersion.Version.Major -lt 10) {
    Bad '需要 Windows 10 或更高版本'
    Read-Host '按回车退出' | Out-Null
    exit 1
}
Ok ("Windows {0}" -f [Environment]::OSVersion.VersionString)
if ($PSVersionTable.PSVersion.Major -lt 5) {
    Bad '需要 Windows PowerShell 5.1 或更高版本'
    Read-Host '按回车退出' | Out-Null
    exit 1
}
Ok ("PowerShell {0}" -f $PSVersionTable.PSVersion.ToString())
if (-not (Test-Path -LiteralPath $Vbs)) { Bad "缺少文件：$Vbs"; Read-Host '按回车退出' | Out-Null; exit 1 }
Ok '程序文件完整'
foreach ($d in @($ToolDir)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

# ---------------------------------------------------------------- 2. ffmpeg
Step '2/3 录屏组件 ffmpeg'
$ff = Join-Path $ToolDir 'ffmpeg.exe'
if ($SkipFfmpeg) {
    Warn '按参数要求跳过（录屏功能不可用，网络/帧数功能正常）'
} elseif (Test-Path -LiteralPath $ff) {
    try {
        $v = (& $ff '-hide_banner' '-version' 2>&1 | Select-Object -First 1)
        Ok ("已存在：$v")
    } catch { Warn '已存在但无法执行，将重新下载'; Remove-Item $ff -Force -ErrorAction SilentlyContinue }
}
if (-not $SkipFfmpeg -and -not (Test-Path -LiteralPath $ff)) {
    $mirrors = @(
        @{ Name = 'npmmirror（国内，快）'; Url = 'https://registry.npmmirror.com/-/binary/ffmpeg-static/b6.0/ffmpeg-win32-x64' },
        @{ Name = 'gyan.dev（官方）';      Url = 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip' }
    )
    $done = $false
    foreach ($m in $mirrors) {
        if ($done) { break }
        Line ("  正在从 {0} 下载..." -f $m.Name)
        $tmp = Join-Path $ToolDir 'download.part'
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        try {
            $client = New-Object System.Net.WebClient
            $client.Headers.Add('User-Agent', 'GameBoost-Installer/1.2')
            $client.DownloadFileAsync((New-Object Uri $m.Url), $tmp)
            $t0 = Get-Date
            $lastShown = -1
            $lastBytes = 0L
            $lastGrow = Get-Date
            while ($client.IsBusy) {
                Start-Sleep -Milliseconds 500
                if (Test-Path -LiteralPath $tmp) {
                    $len = (Get-Item -LiteralPath $tmp).Length
                    $mb = [int]($len / 1MB)
                    if ($mb -ne $lastShown) { Write-Host ("    {0} MB" -f $mb) -ForegroundColor DarkGray; $lastShown = $mb }
                    if (($len - $lastBytes) -gt 256KB) { $lastBytes = $len; $lastGrow = Get-Date }
                }
                if (((Get-Date) - $t0).TotalMinutes -gt 20) { throw '下载超时（20 分钟）' }
                # 20 秒没有明显增长 = 这个源基本废了（实测 gyan/GitHub 只有 2~11KB/s）
                if (((Get-Date) - $lastGrow).TotalSeconds -gt 20) { throw '速度过慢，切换下一个源' }
            }
            $client.Dispose()
            if (-not (Test-Path -LiteralPath $tmp) -or (Get-Item -LiteralPath $tmp).Length -lt 5MB) { throw '文件不完整' }
            $head = [System.IO.File]::ReadAllBytes($tmp)[0..1] -join ','
            if ($head -eq '77,90') {
                Move-Item -LiteralPath $tmp -Destination $ff -Force
            } else {
                Line '  解压中...'
                $zip = Join-Path $ToolDir 'ffmpeg.zip'
                Move-Item -LiteralPath $tmp -Destination $zip -Force
                $ex = Join-Path $ToolDir 'extract'
                if (Test-Path -LiteralPath $ex) { Remove-Item -LiteralPath $ex -Recurse -Force }
                Expand-Archive -LiteralPath $zip -DestinationPath $ex -Force
                $found = Get-ChildItem -LiteralPath $ex -Recurse -Filter 'ffmpeg.exe' | Select-Object -First 1
                if (-not $found) { throw '压缩包里没有 ffmpeg.exe' }
                Copy-Item -LiteralPath $found.FullName -Destination $ff -Force
                Remove-Item -LiteralPath $ex -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
            }
            $v = (& $ff '-hide_banner' '-version' 2>&1 | Select-Object -First 1)
            Ok ("安装成功：$v")
            $done = $true
        } catch {
            Warn ("失败：{0}" -f $_.Exception.Message)
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
    if (-not $done) {
        Warn '自动下载失败。可以手动把 ffmpeg.exe 放进 app\tools\ 后重启应用（网络/帧数功能不受影响）。'
    }
}

# ---------------------------------------------------------------- 3. 快捷方式
Step '3/3 桌面快捷方式'
if ($NoShortcut) {
    Warn '按参数要求跳过'
} else {
    try {
        $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) '游戏助手 GameBoost.lnk'
        $sh = New-Object -ComObject WScript.Shell
        $sc = $sh.CreateShortcut($lnk)
        $sc.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
        $sc.Arguments = ('"{0}"' -f $Vbs)
        $sc.WorkingDirectory = $AppDir
        if (Test-Path -LiteralPath $Ico) { $sc.IconLocation = $Ico }
        $sc.Description = 'GameBoost 游戏助手（网络 / 帧数 / 录屏 / 浮窗）'
        $sc.Save()
        Ok "已创建：$lnk"
    } catch {
        Bad ("创建失败：{0}" -f $_.Exception.Message)
    }
}

Line ''
Write-Host ('  ' + ('-' * 56)) -ForegroundColor DarkGray
Ok '安装完成'
Line '  打开方式：桌面「游戏助手 GameBoost」或 app\启动GameBoost.vbs'
Line '  系统级优化需要点应用左下角「以管理员身份重启」'
Line '  数据与日志：%LOCALAPPDATA%\GameBoost\'
Line ''

if ($Launch) {
    Line '  正在启动...'
    Start-Process -FilePath 'wscript.exe' -ArgumentList ('"{0}"' -f $Vbs)
} else {
    Read-Host '  按回车退出' | Out-Null
}
