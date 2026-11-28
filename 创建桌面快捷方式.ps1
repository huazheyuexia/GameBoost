#requires -version 5.1
<#
 创建桌面快捷方式：双击生成「游戏助手」快捷方式，以后一键启动（自动提权）。
 用法: powershell -NoProfile -ExecutionPolicy Bypass -File 创建桌面快捷方式.ps1
#>
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if (-not $root) { $root = Split-Path -Parent $MyInvocation.MyCommand.Definition }
$ps1  = Join-Path $root 'GameBoost.ps1'
if (-not (Test-Path -LiteralPath $ps1)) { Write-Host "找不到 GameBoost.ps1：$root" -ForegroundColor Red; Read-Host '回车退出' | Out-Null; exit 1 }

$shell = New-Object -ComObject WScript.Shell
$desktop = [Environment]::GetFolderPath('Desktop')
$lnk = Join-Path $desktop '游戏助手 GameBoost.lnk'

$sc = $shell.CreateShortcut($lnk)
$sc.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$sc.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`""
$sc.WorkingDirectory = $root
$sc.IconLocation = "$env:SystemRoot\System32\shell32.dll,138"
$sc.WindowStyle = 1
$sc.Description = '游戏网络与体验优化助手'
$sc.Save()

Write-Host "已创建桌面快捷方式：$lnk" -ForegroundColor Green
Write-Host '双击它即可打开游戏助手（需要管理员权限时会弹 UAC，点"是"）。' -ForegroundColor Gray
Read-Host '回车退出' | Out-Null
