#requires -version 5.1
<#
=======================================================================
 游戏网络与体验优化助手  GameBoost  v1.0
 ---------------------------------------------------------------------
 目标：降低游戏延迟 / 抖动 / 丢包，减少后台抢占，提升帧稳定性与操作手感
 特性：全量可回滚（改动前自动备份 .reg + 状态 JSON）
 用法：双击 启动游戏助手.bat（会自动请求管理员权限）
       或  powershell -NoProfile -ExecutionPolicy Bypass -File GameBoost.ps1
 参数：-Action  status|report|ping|dns|boost|monitor|restore
       -Target  目标主机（IP 或域名，默认按游戏常用服务器测）
       -Count   探测次数
       -NoPause 结束后不等待按键（便于自动化调用）
=======================================================================
#>
[CmdletBinding()]
param(
    [ValidateSet('menu', 'status', 'report', 'ping', 'dns', 'boost', 'monitor', 'restore', 'mtu', 'selftest')]
    [string]$Action = 'menu',
    [string]$Target = '',
    [int]$Count = 20,
    [switch]$NoPause
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

# ---------------------------------------------------------------- 路径
$Script:Root = $PSScriptRoot
if (-not $Script:Root) { $Script:Root = Split-Path -Parent $MyInvocation.MyCommand.Definition }
if (-not $Script:Root) { $Script:Root = (Get-Location).Path }
$Script:DataDir  = Join-Path $env:LOCALAPPDATA 'GameBoost'
$Script:BackRoot = Join-Path $Script:DataDir 'backup'
$Script:LogDir   = Join-Path $Script:DataDir 'logs'
$Script:StateFile = Join-Path $Script:DataDir 'state.json'
foreach ($d in @($Script:DataDir, $Script:BackRoot, $Script:LogDir)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}
$Script:RunStamp = Get-Date -Format 'yyyyMMdd-HHmmss'

# ---------------------------------------------------------------- 输出
function Write-Title {
    param([string]$Text)
    Write-Host ''
    Write-Host ('  ' + ('-' * 58)) -ForegroundColor DarkCyan
    Write-Host ("   $Text") -ForegroundColor Cyan
    Write-Host ('  ' + ('-' * 58)) -ForegroundColor DarkCyan
}
function Write-Ok    { param([string]$T) Write-Host "   [√] $T" -ForegroundColor Green }
function Write-BadOk { param([string]$T) Write-Host "   [×] $T" -ForegroundColor Red }
function Write-Warn2 { param([string]$T) Write-Host "   [!] $T" -ForegroundColor Yellow }
function Write-Info  { param([string]$T) Write-Host "   ·   $T" -ForegroundColor Gray }
function Write-Raw   { param([string]$T) Write-Host "       $T" -ForegroundColor DarkGray }

# 按显示宽度对齐（中文算 2 列），解决中文表格错位
function Pad-Disp {
    param([string]$S, [int]$Width = 12)
    if ($null -eq $S) { $S = '' }
    $len = 0
    foreach ($ch in $S.ToCharArray()) {
        if ([int][char]$ch -gt 0x2E80) { $len += 2 } else { $len += 1 }
    }
    if ($len -ge $Width) { return $S }
    return $S + (' ' * ($Width - $len))
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-Elevate {
    param([string]$Arguments = '')
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $exe)) { $exe = 'powershell.exe' }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -NoExit -File "{0}" {1}' -f $PSCommandPath, $Arguments
    try {
        Start-Process -FilePath $exe -ArgumentList $argLine -Verb RunAs | Out-Null
        return $true
    } catch {
        Write-BadOk '提权被取消，部分功能不可用（网络/注册表优化需要管理员）'
        return $false
    }
}

# ---------------------------------------------------------------- 备份状态
function Get-State {
    if (Test-Path -LiteralPath $Script:StateFile) {
        try { return (Get-Content -LiteralPath $Script:StateFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
    }
    return $null
}
function Save-State {
    param($State)
    try {
        $State | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Script:StateFile -Encoding UTF8
    } catch { Write-Warn2 "状态写入失败: $($_.Exception.Message)" }
}
function Get-RunBackupDir {
    if (-not $Script:RunBackupDir) {
        $Script:RunBackupDir = Join-Path $Script:BackRoot $Script:RunStamp
        if (-not (Test-Path -LiteralPath $Script:RunBackupDir)) {
            New-Item -ItemType Directory -Path $Script:RunBackupDir -Force | Out-Null
        }
    }
    return $Script:RunBackupDir
}
function Backup-RegKey {
    param([string]$KeyPath)
    $dir = Get-RunBackupDir
    $safe = ($KeyPath -replace '[\\/:*?"<>|]', '_')
    $file = Join-Path $dir ("reg_{0}.reg" -f $safe)
    if (Test-Path -LiteralPath $file) { return }
    & reg.exe export "$KeyPath" "$file" /y 2>$null | Out-Null
}
function Backup-NetSnapshot {
    $dir = Get-RunBackupDir
    try { & netsh.exe int tcp show global > (Join-Path $dir 'netsh_tcp_global.txt') 2>&1 } catch {}
    try { & netsh.exe int tcp show supplemental > (Join-Path $dir 'netsh_tcp_supplemental.txt') 2>&1 } catch {}
    try {
        $snap = @()
        foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)) {
            $snap += [pscustomobject]@{
                Name      = $a.Name
                Desc      = $a.InterfaceDescription
                AdvProps  = @(Get-NetAdapterAdvancedProperty -Name $a.Name -ErrorAction SilentlyContinue |
                              Select-Object DisplayName, DisplayValue, RegistryKeyword)
            }
        }
        $snap | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $dir 'netadapters.json') -Encoding UTF8
    } catch {}
}

# ---------------------------------------------------------------- 基础探测
function Get-ActiveAdapter {
    $list = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })
    if ($list.Count -eq 0) { $list = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' }) }
    return $list
}
function Test-IsWireless {
    param($Adapter)
    if (-not $Adapter) { return $false }
    $d = "$($Adapter.InterfaceDescription) $($Adapter.Name)"
    if ($d -match 'Wi-?Fi|Wireless|WLAN|802\.11|无线') { return $true }
    try { if ($Adapter.PhysicalMediaType -match 'Native 802.11|Wireless') { return $true } } catch {}
    return $false
}
function Get-HostResolve {
    param([string]$Name)
    try {
        $r = [System.Net.Dns]::GetHostAddresses($Name) |
             Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork } |
             Select-Object -First 1
        if ($r) { return $r.IPAddressToString }
    } catch {}
    return $null
}
function Invoke-Ping {
    param(
        [string]$Target,
        [int]$Times = 10,
        [int]$TimeoutMs = 1500,
        [int]$BufferSize = 32,
        [switch]$DontFragment,
        [int]$IntervalMs = 60
    )
    $res = [pscustomobject]@{
        Target = $Target; Sent = 0; Recv = 0; Lost = 0
        Min = $null; Avg = $null; Max = $null; Jitter = $null; LossPct = 100
        Rtts = @(); Error = ''
    }
    $ip = $null
    if (-not [System.Net.IPAddress]::TryParse($Target, [ref]$ip)) {
        $ipStr = Get-HostResolve $Target
        if (-not $ipStr) { $res.Error = '域名解析失败'; return $res }
        $Target = $ipStr
    }
    $p = New-Object System.Net.NetworkInformation.Ping
    $opt = $null
    if ($DontFragment) {
        $opt = New-Object System.Net.NetworkInformation.PingOptions
        $opt.DontFragment = $true
        $opt.Ttl = 64
    }
    $buf = New-Object byte[] $BufferSize
    $rtts = New-Object System.Collections.Generic.List[double]
    for ($i = 0; $i -lt $Times; $i++) {
        $res.Sent++
        try {
            if ($opt) { $r = $p.Send($Target, $TimeoutMs, $buf, $opt) }
            else       { $r = $p.Send($Target, $TimeoutMs, $buf) }
            if ($r -and $r.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                $res.Recv++
                $rtts.Add([double]$r.RoundtripTime)
            } else {
                $res.Lost++
            }
        } catch {
            $res.Lost++
        }
        if ($i -lt ($Times - 1)) { Start-Sleep -Milliseconds $IntervalMs }
    }
    try { $p.Dispose() } catch {}
    $res.Rtts = @($rtts)
    if ($rtts.Count -gt 0) {
        $res.Min = ($rtts | Measure-Object -Minimum).Minimum
        $res.Max = ($rtts | Measure-Object -Maximum).Maximum
        $res.Avg = [math]::Round((($rtts | Measure-Object -Average).Average), 1)
        if ($rtts.Count -gt 1) {
            $diffs = @()
            for ($k = 1; $k -lt $rtts.Count; $k++) { $diffs += [math]::Abs($rtts[$k] - $rtts[$k - 1]) }
            $res.Jitter = [math]::Round((($diffs | Measure-Object -Average).Average), 1)
        } else { $res.Jitter = 0 }
    }
    $res.LossPct = [math]::Round(($res.Lost / [double]$res.Sent) * 100, 1)
    return $res
}

function Test-MtuPath {
    param([string]$Target = '223.5.5.5')
    foreach ($size in 1472, 1464, 1450, 1420, 1400) {
        $r = Invoke-Ping -Target $Target -Times 1 -TimeoutMs 1200 -BufferSize $size -DontFragment -IntervalMs 0
        if ($r.Recv -gt 0) { return ($size + 28) }
    }
    return $null
}

# ---------------------------------------------------------------- 网络体检
function Get-NetReport {
    param([string]$GameTarget = '')

    $adapters = Get-ActiveAdapter
    if (-not $adapters -or $adapters.Count -eq 0) {
        Write-BadOk '没有找到已连接的网络适配器，请先联网。'
        return $null
    }
    $mac = $adapters[0]
    $wireless = Test-IsWireless $mac

    $gw = $null; $dns = @(); $ipv4 = $null
    try {
        $cfg = Get-NetIPConfiguration -InterfaceIndex $mac.ifIndex -ErrorAction Stop
        if ($cfg.IPv4DefaultGateway) { $gw = $cfg.IPv4DefaultGateway.NextHop }
        if ($cfg.IPv4Address) { $ipv4 = ($cfg.IPv4Address | Select-Object -First 1).IPAddress }
    } catch {}
    try { $dns = @((Get-DnsClientServerAddress -InterfaceIndex $mac.ifIndex -AddressFamily IPv4 -ErrorAction Stop).ServerAddresses) } catch {}
    if (-not $dns -or $dns.Count -eq 0) { $dns = @('(自动/未配置)') }

    $rep = [pscustomobject]@{
        AdapterName = $mac.Name
        AdapterDesc = $mac.InterfaceDescription
        Wireless    = $wireless
        LinkSpeed   = "$($mac.LinkSpeed)"
        LocalIP     = $ipv4
        Gateway     = $gw
        Dns         = $dns
        GatewayPing = $null
        InternetPing = $null
        GamePing    = $null
        Mtu         = $null
        Score       = 100
        Tips        = @()
    }
    Write-Info ("网卡      : {0}  ({1})" -f $rep.AdapterName, $rep.AdapterDesc)
    Write-Info ("连接方式  : {0}   速率: {1}" -f $(if ($wireless) { '无线 Wi-Fi' } else { '有线以太网' }), $rep.LinkSpeed)
    if ($ipv4) { Write-Info "本机 IP   : $ipv4" }
    if ($gw)   { Write-Info "网关      : $gw" }
    Write-Info ("DNS       : {0}" -f ($rep.Dns -join ', '))

    Write-Host ''
    Write-Info '正在探测网关 / 公网 / 游戏服务器延迟（约 10 秒）...'
    if ($gw) {
        $rep.GatewayPing = Invoke-Ping -Target $gw -Times 12 -TimeoutMs 800
        Write-Info ("网关延迟  : 平均 {0} ms   抖动 {1} ms   丢包 {2}%" -f $rep.GatewayPing.Avg, $rep.GatewayPing.Jitter, $rep.GatewayPing.LossPct)
    }
    $rep.InternetPing = Invoke-Ping -Target '223.5.5.5' -Times 12 -TimeoutMs 1200
    Write-Info ("公网延迟  : 平均 {0} ms   抖动 {1} ms   丢包 {2}%" -f $rep.InternetPing.Avg, $rep.InternetPing.Jitter, $rep.InternetPing.LossPct)

    if ($GameTarget) {
        $rep.GamePing = Invoke-Ping -Target $GameTarget -Times 15 -TimeoutMs 1500
        if ($rep.GamePing.Error) {
            Write-Warn2 ("游戏服务器 {0} : {1}" -f $GameTarget, $rep.GamePing.Error)
        } else {
            Write-Info ("服务器延迟: 平均 {0} ms   最小 {1} / 最大 {2}   抖动 {3} ms   丢包 {4}%" -f `
                $rep.GamePing.Avg, $rep.GamePing.Min, $rep.GamePing.Max, $rep.GamePing.Jitter, $rep.GamePing.LossPct)
        }
    }

    $rep.Mtu = Test-MtuPath
    if ($rep.Mtu) { Write-Info "路径 MTU  : $($rep.Mtu) 字节（标准值 1500）" }
    else { Write-Info '路径 MTU  : 无法测出（ICMP 被中间设备屏蔽，属正常）' }

    # -------- 评分
    if ($wireless) { $rep.Score -= 12; $rep.Tips += '当前走 Wi-Fi：能拉网线就拉网线（延迟抖动可降 50% 以上）；不能拉线时优先 5GHz 频段、贴近路由器、避开 2.4G 微波干扰。' }
    if ($rep.GatewayPing -and $rep.GatewayPing.Avg -ne $null) {
        if ($rep.GatewayPing.Avg -gt 5)  { $rep.Score -= 8;  $rep.Tips += ("到路由器就有 {0} ms：局域网这一段偏慢，检查 Wi-Fi 信号/路由器负载/是否有人在下 BT。" -f $rep.GatewayPing.Avg) }
        if ($rep.GatewayPing.Jitter -ne $null -and $rep.GatewayPing.Jitter -gt 3) { $rep.Score -= 6; $rep.Tips += '局域网抖动大：Wi-Fi 干扰或路由器 CPU 打满，建议固定 5G 信道、关掉路由器 QoS 智能限速或换信道。' }
        if ($rep.GatewayPing.LossPct -gt 0) { $rep.Score -= 10; $rep.Tips += '局域网有丢包：多半是 Wi-Fi 弱信号/驱动问题，先用网线复测排除。' }
    }
    if ($rep.InternetPing -and $rep.InternetPing.Avg -ne $null) {
        if ($rep.InternetPing.Avg -gt 60) { $rep.Score -= 8; $rep.Tips += '公网基础延迟偏高：确认是否走了代理/VPN/加速器节点绕路，或换更快 DNS 与更近的服务器区服。' }
        if ($rep.InternetPing.Jitter -ne $null -and $rep.InternetPing.Jitter -gt 15) { $rep.Score -= 8; $rep.Tips += '公网抖动大：典型是带宽被别人占满，开启路由器的游戏优先/QoS，或关掉后台下载与网盘同步。' }
        if ($rep.InternetPing.LossPct -gt 0) { $rep.Score -= 12; $rep.Tips += '公网丢包：先测有线，仍丢包则联系运营商，同时把 MTU 调到路径实际值（本工具可设）。' }
    }
    if ($rep.GamePing -and -not $rep.GamePing.Error -and $rep.GamePing.Avg -ne $null) {
        if ($rep.GamePing.LossPct -gt 1) { $rep.Score -= 10; $rep.Tips += '游戏服务器有丢包：换区服/换节点，或检查是否有加速器双重转发。' }
        if ($rep.GamePing.Jitter -ne $null -and $rep.GamePing.Jitter -gt 20) { $rep.Score -= 6; $rep.Tips += '到游戏服务器抖动大：优先选延迟最低且抖动最小的区服，而不是单纯延迟低的。' }
    }
    if ($rep.Mtu -and $rep.Mtu -lt 1500) { $rep.Tips += ("路径 MTU 只有 {0}：把网卡 MTU 设为该值可减少分片与重传。" -f $rep.Mtu) }

    if ($rep.Score -lt 0) { $rep.Score = 0 }
    return $rep
}

function Show-NetReport {
    param([string]$GameTarget = '')
    Write-Title '网络体检'
    $rep = Get-NetReport -GameTarget $GameTarget
    if (-not $rep) { return }
    Write-Host ''
    $color = if ($rep.Score -ge 85) { 'Green' } elseif ($rep.Score -ge 65) { 'Yellow' } else { 'Red' }
    Write-Host ("   网络体验评分: {0}/100" -f $rep.Score) -ForegroundColor $color
    if ($rep.Tips.Count -gt 0) {
        Write-Host ''
        Write-Host '   优化建议:' -ForegroundColor Cyan
        $i = 0
        foreach ($t in $rep.Tips) { $i++; Write-Host ("   {0}. {1}" -f $i, $t) -ForegroundColor Gray }
    } else {
        Write-Host ''
        Write-Ok '网络状态良好，没有发现明显瓶颈。'
    }
    return $rep
}

# ---------------------------------------------------------------- DNS 测速
function Get-DnsCandidates {
    $list = @(
        [pscustomobject]@{ Name = '阿里 DNS';       Ips = @('223.5.5.5', '223.6.6.6') },
        [pscustomobject]@{ Name = '腾讯 DNS';       Ips = @('119.29.29.29', '182.254.116.116') },
        [pscustomobject]@{ Name = '114 DNS';        Ips = @('114.114.114.114', '114.114.115.115') },
        [pscustomobject]@{ Name = '百度 DNS';       Ips = @('180.76.76.76') },
        [pscustomobject]@{ Name = 'CNNIC sDNS';     Ips = @('1.2.4.8', '210.2.4.8') },
        [pscustomobject]@{ Name = 'Cloudflare';     Ips = @('1.1.1.1', '1.0.0.1') },
        [pscustomobject]@{ Name = 'Google';         Ips = @('8.8.8.8', '8.8.4.4') },
        [pscustomobject]@{ Name = 'Quad9';          Ips = @('9.9.9.9') }
    )
    return $list
}

function Measure-DnsServer {
    param([string]$Server, [string[]]$Domains, [int]$Rounds = 2)
    $times = New-Object System.Collections.Generic.List[double]
    $fail = 0
    $hasCmdlet = $null -ne (Get-Command Resolve-DnsName -ErrorAction SilentlyContinue)
    foreach ($r in 1..$Rounds) {
        foreach ($d in $Domains) {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $ok = $false
            try {
                if ($hasCmdlet) {
                    $null = Resolve-DnsName -Name $d -Server $Server -Type A -DnsOnly -QuickTimeout -ErrorAction Stop
                    $ok = $true
                } else {
                    $out = & nslookup.exe $d $Server 2>&1
                    if ($out -match 'Address(es)?:') { $ok = $true }
                }
            } catch {
                $ok = $false
            }
            $sw.Stop()
            if ($ok -and $sw.Elapsed.TotalMilliseconds -lt 3000) { $times.Add($sw.Elapsed.TotalMilliseconds) }
            else { $fail++ }
        }
    }
    $avg = $null
    if ($times.Count -gt 0) { $avg = [math]::Round((($times | Measure-Object -Average).Average), 1) }
    $total = $Rounds * $Domains.Count
    return [pscustomobject]@{
        Server = $Server
        AvgMs  = $avg
        MinMs  = $(if ($times.Count) { [math]::Round((($times | Measure-Object -Minimum).Minimum), 1) } else { $null })
        Fail   = $fail
        Total  = $total
        LossPct = [math]::Round(($fail / [double]$total) * 100, 0)
    }
}

function Invoke-DnsBenchmark {
    param([switch]$Apply)
    Write-Title 'DNS 解析测速'
    $domains = @('www.qq.com', 'www.163.com', 'www.bilibili.com', 'api.steampowered.com', 'www.microsoft.com')
    Write-Info '测试域名: www.qq.com / www.163.com / www.bilibili.com / api.steampowered.com / www.microsoft.com'
    Write-Info '每个服务器探测 10 次，请稍候...'
    Write-Host ''

    $rows = @()
    foreach ($c in (Get-DnsCandidates)) {
        foreach ($ip in $c.Ips) {
            Write-Host ("   正在测: {0,-14} {1}" -f $c.Name, $ip) -ForegroundColor DarkGray
            $m = Measure-DnsServer -Server $ip -Domains $domains -Rounds 2
            $m | Add-Member -NotePropertyName Name -NotePropertyValue $c.Name -PassThru | Out-Null
            $rows += $m
        }
    }
    Write-Host ''
    $sorted = $rows | Sort-Object @{ Expression = { if ($_.AvgMs -eq $null) { 99999 } else { $_.AvgMs } } }
    Write-Host ("   " + (Pad-Disp '服务商' 16) + (Pad-Disp 'DNS' 18) + (Pad-Disp '平均(ms)' 12) + (Pad-Disp '最快(ms)' 12) + '丢包') -ForegroundColor Cyan
    Write-Host ("   " + ('-' * 62)) -ForegroundColor DarkGray
    foreach ($rw in $sorted) {
        if ($rw.AvgMs -eq $null) { $col = 'DarkGray'; $avgTxt = '超时' }
        elseif ($rw.AvgMs -le 40) { $col = 'Green'; $avgTxt = "$($rw.AvgMs)" }
        elseif ($rw.AvgMs -le 100) { $col = 'Yellow'; $avgTxt = "$($rw.AvgMs)" }
        else { $col = 'Gray'; $avgTxt = "$($rw.AvgMs)" }
        Write-Host ("   " + (Pad-Disp $rw.Name 16) + (Pad-Disp $rw.Server 18) + (Pad-Disp $avgTxt 12) +
                    (Pad-Disp "$($rw.MinMs)" 12) + "$($rw.LossPct)%") -ForegroundColor $col
    }

    $best = $rows | Where-Object { $_.AvgMs -ne $null -and $_.Total -gt 0 -and $_.Fail -eq 0 } |
            Sort-Object AvgMs | Select-Object -First 1
    if (-not $best) { Write-Warn2 '没有可用的 DNS 结果，检查网络后重试。'; return }

    Write-Ok ("最快 DNS: {0} ({1})  平均 {2} ms" -f $best.Name, $best.Server, $best.AvgMs)
    $pair = @($best.Server)
    $partner = ($rows | Where-Object { $_.Name -eq $best.Name -and $_.Server -ne $best.Server -and $_.AvgMs -ne $null } |
                Sort-Object AvgMs | Select-Object -First 1)
    if ($partner) { $pair += $partner.Server }

    Write-Info ("推荐 DNS: {0}    （主菜单 3 选 y 即可一键应用）" -f ($pair -join ' , '))
    return [pscustomobject]@{ Pair = $pair; Name = $best.Name; AvgMs = $best.AvgMs }
}

function Set-DnsServers {
    param([string[]]$Pair)
    if (-not $Pair -or $Pair.Count -eq 0) { Write-Warn2 '没有可用的 DNS 地址'; return }
    $state = Get-State
    if (-not $state) { $state = [pscustomobject]@{} }
    $origDns = @()
    foreach ($a in (Get-ActiveAdapter)) {
        $cur = @((Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
        $origDns += [pscustomobject]@{ ifIndex = $a.ifIndex; Name = $a.Name; Servers = $cur }
        try {
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses $Pair -ErrorAction Stop
            Write-Ok ("已把 {0} 的 DNS 设为 {1}" -f $a.Name, ($Pair -join ', '))
        } catch {
            Write-BadOk ("设置 {0} 的 DNS 失败: {1}" -f $a.Name, $_.Exception.Message)
        }
    }
    $state | Add-Member -NotePropertyName DnsBackup -NotePropertyValue $origDns -Force
    $state | Add-Member -NotePropertyName DnsApplied -NotePropertyValue $Pair -Force
    $state | Add-Member -NotePropertyName SavedAt -NotePropertyValue (Get-Date).ToString('s') -Force
    Save-State $state
    try { Clear-DnsClientCache -ErrorAction SilentlyContinue; & ipconfig.exe /flushdns | Out-Null } catch {}
    Write-Ok 'DNS 缓存已清空。若浏览器/游戏仍走旧解析，重启对应程序即可。'
}

# ---------------------------------------------------------------- 注册表工具
function Set-RegDword {
    param([string]$Path, [string]$Name, [int]$Value, [switch]$Backup)
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    if ($Backup) { Backup-RegKey -KeyPath $Path }
    try {
        New-ItemProperty -Path $Path -Name $Name -PropertyType DWord -Value $Value -Force -ErrorAction Stop | Out-Null
        return $true
    } catch { return $false }
}

# ---------------------------------------------------------------- 一键优化
function Optimize-NetworkStack {
    Write-Title '1/4  网络协议栈调优'
    if (-not (Test-Admin)) { Write-BadOk '需要管理员权限，已跳过。'; return }
    Backup-NetSnapshot

    $cmds = @(
        @{ Arg = 'int tcp set global autotuninglevel=normal';   Desc = '接收窗口自动调优 = 正常（吞吐最优）' },
        @{ Arg = 'int tcp set global rss=enabled';              Desc = 'RSS 多核收包 = 开启' },
        @{ Arg = 'int tcp set global ecncapability=disabled';   Desc = 'ECN = 关闭（避免部分老旧路由丢包）' },
        @{ Arg = 'int tcp set global timestamps=disabled';      Desc = 'TCP 时间戳 = 关闭（减小包头开销）' },
        @{ Arg = 'int tcp set global initialRto=2000';          Desc = '初始重传超时 = 2000ms（更快恢复）' },
        @{ Arg = 'int tcp set global nonsackrttresiliency=disabled'; Desc = '关闭 non-SACK RTT 弹性（更快重传）' }
    )
    foreach ($c in $cmds) {
        $out = & netsh.exe $c.Arg.Split(' ') 2>&1
        if ($LASTEXITCODE -eq 0) { Write-Ok $c.Desc } else { Write-Raw ("跳过: {0}" -f $c.Desc) }
    }
    # 拥塞控制算法
    $cc = & netsh.exe int tcp show supplemental 2>&1 | Out-String
    foreach ($tmpl in 'internet', 'datacenter') {
        $r = & netsh.exe int tcp set supplemental "template=$tmpl" congestionprovider=ctcp 2>&1
        if ($LASTEXITCODE -eq 0) { Write-Ok ("拥塞控制 [{0}] = C-TCP（更平滑的增窗，弱网更稳）" -f $tmpl) }
    }

    # 关掉 Nagle：小包即时发送，FPS 类游戏手感明显
    $ifRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'
    $n = 0
    foreach ($k in @(Get-ChildItem -Path $ifRoot -ErrorAction SilentlyContinue)) {
        $hasIp = $false
        try { $hasIp = ($null -ne (Get-ItemProperty -Path $k.PSPath -Name DhcpIPAddress -ErrorAction Stop)) } catch {}
        if (-not $hasIp) {
            try { $hasIp = ($null -ne (Get-ItemProperty -Path $k.PSPath -Name IPAddress -ErrorAction Stop)) } catch {}
        }
        if (-not $hasIp) { continue }
        Backup-RegKey -KeyPath ($k.Name -replace '^HKLM:', 'HKLM')
        foreach ($pair in @(@('TcpAckFrequency', 1), @('TCPNoDelay', 1), @('TcpDelAckTicks', 0))) {
            try {
                New-ItemProperty -Path $k.PSPath -Name $pair[0] -PropertyType DWord -Value $pair[1] -Force -ErrorAction Stop | Out-Null
            } catch {}
        }
        $n++
    }
    if ($n -gt 0) { Write-Ok "已对 $n 个网络接口关闭 Nagle 延迟合并（TcpAckFrequency=1 / TCPNoDelay=1）" }

    # QoS 预留带宽归零
    if (Set-RegDword -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched' -Name 'NonBestEffortLimit' -Value 0 -Backup) {
        Write-Ok 'QoS 预留带宽 = 0（不再给系统保留 20%）'
    }
    Write-Info '以上部分设置需重启网络适配器或重启系统后生效。'
}

function Optimize-Adapter {
    Write-Title '2/4  网卡与无线优化'
    if (-not (Test-Admin)) { Write-BadOk '需要管理员权限，已跳过。'; return }
    $adapters = Get-ActiveAdapter
    foreach ($a in $adapters) {
        $wireless = Test-IsWireless $a
        Write-Info ("处理网卡: {0} ({1})" -f $a.Name, $(if ($wireless) { '无线' } else { '有线' }))
        # 关掉节能
        try {
            Disable-NetAdapterPowerManagement -Name $a.Name -NoRestart -ErrorAction Stop | Out-Null
            Write-Ok '  已关闭网卡节能（允许计算机关闭此设备）'
        } catch {
            try {
                $key = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}"
                $guid = $a.InterfaceGuid
                foreach ($sub in @(Get-ChildItem $key -ErrorAction SilentlyContinue)) {
                    $p = Get-ItemProperty -Path $sub.PSPath -Name NetCfgInstanceId -ErrorAction SilentlyContinue
                    if ($p -and $p.NetCfgInstanceId -eq $guid) {
                        Backup-RegKey -KeyPath ($sub.Name -replace '^HKLM:', 'HKLM')
                        New-ItemProperty -Path $sub.PSPath -Name 'PnPCapabilities' -PropertyType DWord -Value 24 -Force | Out-Null
                        Write-Ok '  已通过注册表关闭网卡节能'
                        break
                    }
                }
            } catch { Write-Raw '  网卡节能项跳过（驱动未暴露该选项）' }
        }

        # 高级属性调优（存在才改）
        $prefs = @(
            @{ Name = 'Interrupt Moderation'; Value = 'Disabled'; SkipWifi = $true;  Desc = '中断裁决 = 关闭（降低输入延迟）' },
            @{ Name = 'Interrupt Moderation'; Value = 'Disabled'; SkipWifi = $false; Desc = '中断裁决 = 关闭' },
            @{ Name = 'Energy Efficient Ethernet'; Value = 'Disabled'; SkipWifi = $false; Desc = 'EEE 节能以太网 = 关闭' },
            @{ Name = 'Green Ethernet'; Value = 'Disabled'; SkipWifi = $false; Desc = '绿色以太网 = 关闭' },
            @{ Name = 'Ultra Low Power Mode'; Value = 'Disabled'; SkipWifi = $false; Desc = '超低功耗模式 = 关闭' },
            @{ Name = 'Flow Control'; Value = 'Disabled'; SkipWifi = $false; Desc = '流控 = 关闭（避免 pause 帧卡顿）' },
            @{ Name = 'Receive Side Scaling'; Value = 'Enabled'; SkipWifi = $false; Desc = 'RSS = 开启' },
            @{ Name = 'Fat Channel Intolerant'; Value = 'Disabled'; SkipWifi = $true; Desc = '宽信道兼容模式 = 关闭' },
            @{ Name = 'Roaming Aggressiveness'; Value = '1. Lowest'; SkipWifi = $false; Desc = '无线漫游积极性 = 最低（减少无谓切换）' },
            @{ Name = 'Preferred Band'; Value = 'Prefer 5GHz band'; SkipWifi = $false; Desc = '优先 5GHz 频段' }
        )
        $done = @{}
        foreach ($p in $prefs) {
            if ($wireless -and $p.SkipWifi) { continue }
            if ($done.ContainsKey($p.Name)) { continue }
            $prop = $null
            try {
                $prop = Get-NetAdapterAdvancedProperty -Name $a.Name -ErrorAction Stop |
                        Where-Object { $_.DisplayName -eq $p.Name } | Select-Object -First 1
            } catch {}
            if (-not $prop) { continue }
            $valid = @()
            try { $valid = @($prop.ValidDisplayValues) } catch {}
            if ($valid.Count -gt 0 -and ($valid -notcontains $p.Value)) { continue }
            try {
                Set-NetAdapterAdvancedProperty -Name $a.Name -DisplayName $p.Name -DisplayValue $p.Value -NoRestart -ErrorAction Stop
                Write-Ok ("  {0}" -f $p.Desc)
                $done[$p.Name] = $true
            } catch { Write-Raw ("  跳过 {0}（当前驱动不支持该值）" -f $p.Name) }
        }
        Write-Info '  网卡高级属性改动在适配器重启或重启系统后生效（本工具不主动断网）。'
    }
}

function Optimize-System {
    Write-Title '3/4  系统响应与游戏模式'
    $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    if (Set-RegDword -Path $mm -Name 'NetworkThrottlingIndex' -Value 0xFFFFFFFF -Backup) {
        Write-Ok '多媒网络限流 = 关闭（游戏联机不再被限到 10 包/ms）'
    }
    if (Set-RegDword -Path $mm -Name 'SystemResponsiveness' -Value 0 -Backup) {
        Write-Ok '系统保留 CPU 给后台 = 0%（前台游戏优先）'
    }
    $games = Join-Path $mm 'Tasks\Games'
    if (Set-RegDword -Path $games -Name 'GPU Priority' -Value 8 -Backup) { Write-Ok 'Games 任务 GPU 优先级 = 8' }
    foreach ($kv in @(@('Priority', 6), @('Scheduling Category', 'high'), @('SFIO Priority', 'high'))) {
        try {
            if (-not (Test-Path $games)) { New-Item -Path $games -Force | Out-Null }
            $type = if ($kv[1] -is [int]) { 'DWord' } else { 'String' }
            New-ItemProperty -Path $games -Name $kv[0] -PropertyType $type -Value $kv[1] -Force | Out-Null
        } catch {}
    }
    Write-Ok 'Games 任务优先级模板 = 高'

    if (Set-RegDword -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' -Name 'Win32PrioritySeparation' -Value 38 -Backup) {
        Write-Ok '前台进程时间片 = 38（游戏前台拿到更多 CPU 时间片）'
    }

    # Game DVR / 全屏优化 / 游戏模式
    $gcd = 'HKCU:\System\GameConfigStore'
    if (Set-RegDword -Path $gcd -Name 'GameDVR_Enabled' -Value 0 -Backup) { Write-Ok '后台录制 Game DVR = 关闭（省 5~10% 性能）' }
    foreach ($kv in @(@('GameDVR_FSEBehaviorMode', 2), @('GameDVR_HonorUserFSEBehaviorMode', 1), @('GameDVR_DXGIHonorFSEWindowsCompatible', 1), @('GameDVR_EFSEFeatureFlags', 0))) {
        Set-RegDword -Path $gcd -Name $kv[0] -Value $kv[1] | Out-Null
    }
    Write-Ok '独占全屏优化 = 开启（减少合成器延迟）'
    $gb = 'HKCU:\Software\Microsoft\GameBar'
    Set-RegDword -Path $gb -Name 'AutoGameModeEnabled' -Value 1 -Backup | Out-Null
    Set-RegDword -Path $gb -Name 'AllowAutoGameMode' -Value 1 | Out-Null
    Write-Ok 'Windows 游戏模式 = 强制开启'

    # 鼠标加速（影响瞄准手感）
    $mouse = 'HKCU:\Control Panel\Mouse'
    if (Set-RegDword -Path $mouse -Name 'MouseSpeed' -Value 0 -Backup) {
        Set-RegDword -Path $mouse -Name 'MouseThreshold1' -Value 0 | Out-Null
        Set-RegDword -Path $mouse -Name 'MouseThreshold2' -Value 0 | Out-Null
        Write-Ok '鼠标指针加速 = 关闭（还原 1:1 手感，注销后彻底生效）'
    }
}

function Optimize-Power {
    Write-Title '4/4  电源与调度'
    if (-not (Test-Admin)) { Write-BadOk '需要管理员权限，已跳过。'; return }
    $state = Get-State
    if (-not $state) { $state = [pscustomobject]@{} }
    $cur = (powercfg /getactivescheme) 2>$null | Out-String
    $m = [regex]::Match($cur, '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})')
    if ($m.Success) {
        $state | Add-Member -NotePropertyName PowerSchemeBackup -NotePropertyValue $m.Groups[1].Value -Force
        $state | Add-Member -NotePropertyName SavedAt -NotePropertyValue (Get-Date).ToString('s') -Force
        Save-State $state
        Write-Info ("已记录原电源方案: {0}" -f $m.Groups[1].Value)
    }
    $okScheme = $false
    foreach ($g in '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c', 'e9a42b02-d5df-448d-aa00-03f14749eb61') {
        & powercfg.exe /setactive $g 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { $okScheme = $true; break }
    }
    if ($okScheme) { Write-Ok '电源方案 = 高性能 / 卓越性能（CPU 不再降频混日子）' }
    else { Write-Warn2 '切换高性能电源方案失败，可在控制面板手动选择。' }
    # 关掉 USB 选择性挂起 / PCIe 链路电源管理
    & powercfg.exe /setacvalueindex SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0 2>&1 | Out-Null
    & powercfg.exe /setacvalueindex SCHEME_CURRENT 501a4d13-42af-4429-9fd1-a8218c268e20 ee12f906-d277-404b-b6da-e5fa1a576df5 0 2>&1 | Out-Null
    & powercfg.exe /setactive SCHEME_CURRENT 2>&1 | Out-Null
    Write-Ok 'USB 选择性挂起 / PCIe 省电 = 关闭（外设与网卡不再掉电重连）'
}

function Get-InterfaceMtu {
    param([string]$Name)
    $out = & netsh.exe interface ipv4 show subinterfaces 2>&1 | Out-String
    foreach ($ln in ($out -split "`r?`n")) {
        if ($ln -match '^\s*(\d+)\s+\d+\s+\d+\s+\d+\s+(.+?)\s*$') {
            if ($matches[2].Trim() -eq $Name) { return [int]$matches[1] }
        }
    }
    return $null
}
function Set-InterfaceMtu {
    param([string]$Name, [int]$Mtu)
    $null = & netsh.exe interface ipv4 set subinterface "$Name" "mtu=$Mtu" "store=persistent" 2>&1
    return ($LASTEXITCODE -eq 0)
}

function Set-OptimalMtu {
    Write-Title '网卡 MTU 自适应'
    if (-not (Test-Admin)) { Write-BadOk '需要管理员权限，已跳过。'; return }
    Write-Info '探测路径 MTU（约 5 秒）...'
    $mtu = Test-MtuPath
    if ($mtu) {
        Write-Ok ("探测到路径 MTU = {0} 字节" -f $mtu)
    } else {
        Write-Warn2 '探测不到（ICMP 被屏蔽）。PPPoE 拨号宽带通常是 1492，普通光纤/局域网是 1500。'
        $s = Read-Host '   输入要设置的 MTU（回车用 1492，输入 q 取消）'
        if ($s -eq 'q') { return }
        if (-not $s) { $mtu = 1492 }
        else {
            $tmp = 0
            if ([int]::TryParse($s, [ref]$tmp) -and $tmp -ge 576 -and $tmp -le 1500) { $mtu = $tmp }
            else { Write-Warn2 '输入无效（范围 576-1500）'; return }
        }
    }
    $state = Get-State
    if (-not $state) { $state = [pscustomobject]@{} }
    $bk = @()
    foreach ($a in (Get-ActiveAdapter)) {
        $cur = Get-InterfaceMtu -Name $a.Name
        $bk += [pscustomobject]@{ ifIndex = $a.ifIndex; Name = $a.Name; Mtu = $cur }
        if (Set-InterfaceMtu -Name $a.Name -Mtu $mtu) {
            Write-Ok ("{0}: MTU {1} → {2}" -f $a.Name, $cur, $mtu)
        } else {
            Write-BadOk ("{0}: 设置失败（可能需要管理员权限）" -f $a.Name)
        }
    }
    $state | Add-Member -NotePropertyName MtuBackup -NotePropertyValue $bk -Force
    $state | Add-Member -NotePropertyName SavedAt -NotePropertyValue (Get-Date).ToString('s') -Force
    Save-State $state
    Write-Info 'MTU 修改即时生效。若某些网站反而打不开，用主菜单 7 恢复默认（1500）。'
}

function Invoke-SelfTest {
    Write-Title '自检'
    $script:stPass = 0
    $script:stFail = 0
    function T { param([string]$n, [scriptblock]$b)
        try {
            if (& $b) { Write-Ok $n; $script:stPass++ }
            else { Write-BadOk "$n  → 返回 false"; $script:stFail++ }
        } catch {
            Write-BadOk "$n  → $($_.Exception.Message)"; $script:stFail++
        }
    }
    T 'Ping 回环' { (Invoke-Ping -Target '127.0.0.1' -Times 3 -TimeoutMs 500).Recv -eq 3 }
    T 'Ping 域名解析' { $r = Invoke-Ping -Target 'www.baidu.com' -Times 3 -TimeoutMs 1500; $r.Recv -ge 1 -and -not $r.Error }
    T 'DNS 单点测量' { $r = Measure-DnsServer -Server '223.5.5.5' -Domains @('www.qq.com') -Rounds 1; $null -ne $r.AvgMs }
    T '读取网卡 MTU' { $a = Get-ActiveAdapter; (Get-InterfaceMtu -Name $a[0].Name) -gt 0 }
    T '显示宽度对齐' {
        $s = Pad-Disp '阿里 DNS' 16
        $w = 0
        foreach ($ch in $s.ToCharArray()) { if ([int][char]$ch -gt 0x2E80) { $w += 2 } else { $w += 1 } }
        $w -eq 16
    }
    T '注册表写入/读取/删除' {
        $k = 'HKCU:\Software\GameBoostSelfTest'
        Set-RegDword -Path $k -Name 'Probe' -Value 12345 | Out-Null
        $v = (Get-ItemProperty -Path $k -Name 'Probe').Probe
        Remove-Item -Path $k -Recurse -Force -ErrorAction SilentlyContinue
        $v -eq 12345
    }
    T '状态文件读写' {
        $s = [pscustomobject]@{ Probe = 1 }
        $s | Add-Member -NotePropertyName Extra -NotePropertyValue '中文字段' -Force
        $tmp = Join-Path $Script:DataDir 'selftest.json'
        $s | ConvertTo-Json | Set-Content -LiteralPath $tmp -Encoding UTF8
        $back = Get-Content -LiteralPath $tmp -Raw -Encoding UTF8 | ConvertFrom-Json
        Remove-Item -LiteralPath $tmp -Force
        $back.Extra -eq '中文字段'
    }
    T '备份目录可写' {
        $d = Get-RunBackupDir
        $f = Join-Path $d 'probe.txt'
        'x' | Set-Content -LiteralPath $f -Encoding UTF8
        $ok = (Test-Path -LiteralPath $f)
        Remove-Item -LiteralPath $f -Force
        $ok
    }
    Write-Host ''
    if ($script:stFail -eq 0) { Write-Ok ("全部通过 ({0}/{0})" -f $script:stPass) }
    else { Write-Warn2 ("通过 {0}，失败 {1}" -f $script:stPass, $script:stFail) }
    Write-Info ("管理员权限: {0}" -f $(if (Test-Admin) { '是' } else { '否（网络/注册表优化需提权）' }))
}


function Invoke-FullOptimize {
    param([switch]$SkipAdapter)
    Write-Host ''
    Write-Host '  ============================================================' -ForegroundColor DarkCyan
    Write-Host '   一键优化：网络协议栈 → 网卡 → 系统响应 → 电源' -ForegroundColor Cyan
    Write-Host '   所有改动均已备份，可随时用主菜单 7 恢复' -ForegroundColor DarkGray
    Write-Host '  ============================================================' -ForegroundColor DarkCyan
    if (-not (Test-Admin)) {
        Write-Warn2 '当前不是管理员，将自动请求提权...'
        $boostArgs = '-Action boost -NoPause'
        if (Invoke-Elevate -Arguments $boostArgs) {
            Write-Info '已在管理员窗口继续执行，本窗口可关闭。'
            Start-Sleep -Seconds 2
            return
        }
        return
    }
    Optimize-NetworkStack
    if (-not $SkipAdapter) { Optimize-Adapter }
    Optimize-System
    Optimize-Power
    try { & ipconfig.exe /flushdns | Out-Null } catch {}
    Write-Title '完成'
    Write-Ok '优化已应用。建议：重启一次电脑，然后进游戏实测帧数与延迟。'
    $state = Get-State
    if (-not $state) { $state = [pscustomobject]@{} }
    $state | Add-Member -NotePropertyName LastBoost -NotePropertyValue (Get-Date).ToString('s') -Force
    $state | Add-Member -NotePropertyName BackupDir -NotePropertyValue $Script:RunBackupDir -Force
    Save-State $state
    Write-Info ("备份目录: {0}" -f $Script:RunBackupDir)
}

# ---------------------------------------------------------------- 游戏进程加速
function Get-RunningGames {
    $skip = 'System', 'Idle', 'Registry', 'Memory Compression', 'svchost', 'csrss', 'wininit',
            'winlogon', 'services', 'lsass', 'smss', 'explorer', 'dwm', 'fontdrvhost', 'sihost',
            'taskhostw', 'RuntimeBroker', 'SearchHost', 'StartMenuExperienceHost', 'ShellExperienceHost',
            'powershell', 'pwsh', 'conhost', 'WindowsTerminal', 'cmd', 'OpenConsole'
    $procs = @(Get-Process -ErrorAction SilentlyContinue |
               Where-Object { $_.MainWindowHandle -ne 0 -and $skip -notcontains $_.ProcessName } |
               Sort-Object -Property @{ Expression = { $_.WorkingSet64 }; Descending = $true })
    return $procs
}

function Set-GamePriority {
    param([System.Diagnostics.Process]$Process, [switch]$PinToPhysicalCores)
    $r = [pscustomobject]@{ Name = $Process.ProcessName; Id = $Process.Id; Priority = ''; Affinity = ''; Ok = $false }
    try {
        $Process.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::High
        $r.Priority = 'High'
    } catch {
        try { $Process.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::AboveNormal; $r.Priority = 'AboveNormal' } catch { $r.Priority = '失败' }
    }
    # CPU 亲和性：只给物理核心（超线程逻辑核会让出一点稳定性）
    if ($PinToPhysicalCores) {
        try {
            $cores = [Environment]::ProcessorCount
            # 用 ProcessorAffinity 的偶数位近似物理核心
            $mask = [IntPtr]0
            $val = 0L
            for ($i = 0; $i -lt $cores; $i += 2) { $val = $val -bor ([int64]1 -shl $i) }
            if ($val -ne 0) {
                $Process.ProcessorAffinity = [IntPtr]$val
                $r.Affinity = '物理核 0x{0:X}' -f $val
            }
        } catch { $r.Affinity = '不可设置' }
    }
    $r.Ok = $true
    return $r
}

function Stop-BandwidthHogs {
    $names = @(
        'OneDrive', 'Dropbox', 'GoogleDriveFS', 'BaiduNetdisk', 'baidunetdisk', 'Xunlei', 'ThunderPlatform',
        'qbittorrent', 'BitTorrent', 'uTorrent', 'Transmission', 'IDMan', 'Motrix', 'FreeDownloadManager',
        'WeGame', 'QQProtect', 'wpscloudsvr', 'wpscenter', 'AliyunService', 'AliyunNet', 'SyncFolder',
        'SteamWebHelper', 'EpicWebHelper', 'BATTLE.NET', 'Battle.net Helper'
    )
    $hit = @()
    foreach ($n in $names) {
        $ps = @(Get-Process -Name $n -ErrorAction SilentlyContinue)
        foreach ($p in $ps) {
            $hit += $p
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch {}
        }
    }
    return $hit
}

function Invoke-GameBoostById {
    param([int]$ProcessId)
    $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $p) { Write-BadOk "进程 $ProcessId 不存在"; return }
    Write-Info ("正在加速: {0} (PID {1})" -f $p.ProcessName, $p.Id)
    $r = Set-GamePriority -Process $p -PinToPhysicalCores
    Write-Ok ("优先级 = {0}   亲和性 = {1}" -f $r.Priority, $(if ($r.Affinity) { $r.Affinity } else { '全部核心' }))
    try {
        $procs = @(Get-Process -Name $p.ProcessName -ErrorAction SilentlyContinue)
        foreach ($x in $procs) { if ($x.Id -ne $p.Id) { try { $x.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::AboveNormal } catch {} } }
        if ($procs.Count -gt 1) { Write-Ok ("同款子进程 {0} 个已提到 AboveNormal（防子进程抢 CPU）" -f $procs.Count) }
    } catch {}
}

function Show-GameProcessPicker {
    Write-Title '游戏进程加速'
    $list = @(Get-RunningGames)
    if ($list.Count -eq 0) { Write-Warn2 '没发现带窗口的进程，先把游戏开起来再回来。'; return }
    $i = 0
    $shown = @()
    foreach ($p in ($list | Select-Object -First 20)) {
        $i++
        $shown += $p
        $mem = [math]::Round($p.WorkingSet64 / 1MB, 0)
        Write-Host ("   {0,2}) {1,-28} PID {2,-7} 内存 {3} MB" -f $i, $p.ProcessName, $p.Id, $mem) -ForegroundColor Gray
    }
    Write-Host ''
    $sel = Read-Host '   选择要加速的进程序号（回车取消）'
    if (-not $sel) { return }
    $idx = 0
    if (-not [int]::TryParse($sel, [ref]$idx)) { Write-Warn2 '输入无效'; return }
    if ($idx -lt 1 -or $idx -gt $shown.Count) { Write-Warn2 '序号超范围'; return }
    Invoke-GameBoostById -ProcessId $shown[$idx - 1].Id
}

# ---------------------------------------------------------------- 实时延迟监控
function Start-LatencyMonitor {
    param([string]$Hosts = '')
    Write-Title '实时延迟监控'
    if (-not $Hosts) {
        Write-Info '输入要监控的服务器，多个用英文逗号分隔（直接回车 = 网关 + 223.5.5.5）'
        Write-Raw '示例: 123.45.67.89,game.example.com'
        $input = Read-Host '   目标'
        $Hosts = $input
    }
    $targets = @()
    if ($Hosts) { $targets = $Hosts.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
    if ($targets.Count -eq 0) {
        $a = Get-ActiveAdapter
        $gw = $null
        try { $gw = (Get-NetIPConfiguration -InterfaceIndex $a[0].ifIndex -ErrorAction Stop).IPv4DefaultGateway.NextHop } catch {}
        if ($gw) { $targets += $gw }
        $targets += '223.5.5.5'
    }

    $log = Join-Path $Script:LogDir ("ping_{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    "time,target,rtt_ms,status" | Set-Content -LiteralPath $log -Encoding UTF8
    Write-Host ''
    Write-Info ("监控目标: {0}" -f ($targets -join ', '))
    Write-Info ("日志文件: {0}" -f $log)
    Write-Host '   按 Ctrl+C 停止，停止后会打印统计。' -ForegroundColor DarkGray
    Write-Host ''

    $stats = @{}
    foreach ($t in $targets) { $stats[$t] = New-Object System.Collections.Generic.List[double]; $stats["$t.lost"] = 0; $stats["$t.sent"] = 0 }
    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        while ($true) {
            foreach ($t in $targets) {
                $line = ''
                try {
                    $r = $ping.Send($t, 1000)
                    $stats["$t.sent"]++
                    if ($r.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) {
                        $ms = $r.RoundtripTime
                        $stats[$t].Add([double]$ms)
                        $color = if ($ms -lt 40) { 'Green' } elseif ($ms -lt 80) { 'Yellow' } elseif ($ms -lt 150) { 'DarkYellow' } else { 'Red' }
                        $line = "{0} {1,-22} {2,5} ms" -f (Get-Date -Format 'HH:mm:ss'), $t, $ms
                        Write-Host ("   " + $line) -ForegroundColor $color
                        "{0},{1},{2},ok" -f (Get-Date -Format 'HH:mm:ss'), $t, $ms | Add-Content -LiteralPath $log -Encoding UTF8
                    } else {
                        $stats["$t.lost"]++
                        Write-Host ("   {0} {1,-22}   超时/丢包" -f (Get-Date -Format 'HH:mm:ss'), $t) -ForegroundColor Red
                        "{0},{1},,timeout" -f (Get-Date -Format 'HH:mm:ss'), $t | Add-Content -LiteralPath $log -Encoding UTF8
                    }
                } catch {
                    Write-Host ("   {0} {1,-22}   错误" -f (Get-Date -Format 'HH:mm:ss'), $t) -ForegroundColor Red
                }
            }
            Start-Sleep -Milliseconds 400
        }
    } finally {
        Write-Host ''
        Write-Title '监控统计'
        foreach ($t in $targets) {
            $arr = $stats[$t]
            $sent = $stats["$t.sent"]; $lost = $stats["$t.lost"]
            if ($arr.Count -gt 0) {
                $avg = [math]::Round((($arr | Measure-Object -Average).Average), 1)
                $min = ($arr | Measure-Object -Minimum).Minimum
                $max = ($arr | Measure-Object -Maximum).Maximum
                $jit = 0
                if ($arr.Count -gt 1) {
                    $d = @(); for ($k = 1; $k -lt $arr.Count; $k++) { $d += [math]::Abs($arr[$k] - $arr[$k - 1]) }
                    $jit = [math]::Round((($d | Measure-Object -Average).Average), 1)
                }
                Write-Host ("   {0}" -f $t) -ForegroundColor Cyan
                Write-Host ("     平均 {0} ms   最小 {1}   最大 {2}   抖动 {3} ms   丢包 {4}/{5}" -f $avg, $min, $max, $jit, $lost, $sent)
            } else {
                Write-Host ("   {0}   全程不通（丢包 {1}/{2}）" -f $t, $lost, $sent) -ForegroundColor Red
            }
        }
        try { $ping.Dispose() } catch {}
        Write-Info ("日志已保存: {0}" -f $log)
    }
}

# ---------------------------------------------------------------- 状态展示
function Show-Status {
    Write-Title '当前优化状态'
    $state = Get-State
    if ($state -and $state.LastBoost) {
        Write-Ok ("上次一键优化: {0}" -f $state.LastBoost)
        if ($state.DnsApplied) { Write-Info ("当前使用的 DNS: {0}" -f ($state.DnsApplied -join ', ')) }
        if ($state.BackupDir) { Write-Info ("备份目录: {0}" -f $state.BackupDir) }
    } else {
        Write-Warn2 '还没有执行过一键优化。'
    }

    $tcp = & netsh.exe int tcp show global 2>&1 | Out-String
    Write-Host ''
    Write-Host '   TCP 全局参数:' -ForegroundColor Cyan
    foreach ($ln in ($tcp -split "`r?`n")) {
        $t = $ln.Trim()
        if ($t -and $t -notmatch '^Querying active state') { Write-Raw $t }
    }
    $mtuNow = @()
    foreach ($a in (Get-ActiveAdapter)) {
        $m = Get-InterfaceMtu -Name $a.Name
        if ($m) { $mtuNow += ("{0}={1}" -f $a.Name, $m) }
    }
    if ($mtuNow.Count) { Write-Info ("当前网卡 MTU: {0}" -f ($mtuNow -join '  ')) }

    Write-Host ''
    Write-Host '   关键注册表项:' -ForegroundColor Cyan
    $checks = @(
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'; Name = 'NetworkThrottlingIndex'; Good = 0xFFFFFFFF; Label = '多媒体网络限流(0xFFFFFFFF=最优)' },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'; Name = 'SystemResponsiveness';  Good = 0;          Label = '后台保留 CPU(0=前台优先)' },
        @{ Path = 'HKCU:\System\GameConfigStore'; Name = 'GameDVR_Enabled'; Good = 0; Label = 'GameDVR 后台录制(0=关闭)' },
        @{ Path = 'HKCU:\Software\Microsoft\GameBar'; Name = 'AutoGameModeEnabled'; Good = 1; Label = 'Windows 游戏模式(1=开)' },
        @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl'; Name = 'Win32PrioritySeparation'; Good = 38; Label = '前台时间片(38=游戏向)' }
    )
    foreach ($c in $checks) {
        $v = $null
        try { $v = (Get-ItemProperty -Path $c.Path -Name $c.Name -ErrorAction Stop).$($c.Name) } catch {}
        if ($v -eq $null) {
            Write-Host ("   - " + (Pad-Disp $c.Label 44) + "未设置") -ForegroundColor DarkGray
        } elseif ("$v" -eq "$($c.Good)") {
            Write-Host ("   √ " + (Pad-Disp $c.Label 44) + "$v") -ForegroundColor Green
        } else {
            Write-Host ("   ! " + (Pad-Disp $c.Label 44) + "$v") -ForegroundColor Yellow
        }
    }

    $ps = (powercfg /getactivescheme) 2>$null | Out-String
    Write-Host ''
    Write-Info ("当前电源方案: {0}" -f $ps.Trim())
}

# ---------------------------------------------------------------- 还原
function Restore-Defaults {
    Write-Title '恢复默认设置'
    Write-Warn2 '将回滚本工具做过的改动（注册表备份导入、DNS 重置、电源方案还原）'
    $ans = Read-Host '   确认恢复? (y/N)'
    if ($ans -notmatch '^[yY]') { Write-Info '已取消。'; return }

    $state = Get-State
    $imported = 0
    $dirs = @()
    if ($state -and $state.BackupDir -and (Test-Path -LiteralPath $state.BackupDir)) { $dirs += $state.BackupDir }
    if (Test-Path -LiteralPath $Script:BackRoot) {
        $dirs += @(Get-ChildItem -LiteralPath $Script:BackRoot -Directory | Sort-Object Name -Descending | Select-Object -ExpandProperty FullName)
    }
    $dirs = @($dirs | Select-Object -Unique)
    foreach ($d in $dirs) {
        $regs = @(Get-ChildItem -LiteralPath $d -Filter '*.reg' -ErrorAction SilentlyContinue)
        if ($regs.Count -eq 0) { continue }
        foreach ($r in $regs) {
            & reg.exe import "$($r.FullName)" 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) { $imported++ }
        }
        break   # 只回滚最近一次（或记录的那次）
    }
    if ($imported -gt 0) { Write-Ok ("已从备份导入 {0} 个注册表配置单元" -f $imported) }
    else { Write-Warn2 '没找到可用注册表备份，将按默认值回写。' }

    # 默认值兜底
    Set-RegDword -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' -Name 'NetworkThrottlingIndex' -Value 10 | Out-Null
    Set-RegDword -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' -Name 'SystemResponsiveness' -Value 20 | Out-Null
    Set-RegDword -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' -Name 'Win32PrioritySeparation' -Value 2 | Out-Null
    Set-RegDword -Path 'HKCU:\System\GameConfigStore' -Name 'GameDVR_Enabled' -Value 1 | Out-Null
    Set-RegDword -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseSpeed' -Value 1 | Out-Null
    Set-RegDword -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseThreshold1' -Value 6 | Out-Null
    Set-RegDword -Path 'HKCU:\Control Panel\Mouse' -Name 'MouseThreshold2' -Value 10 | Out-Null
    Write-Ok '系统响应/游戏模式/鼠标加速 = 微软默认值'

    if (Test-Admin) {
        foreach ($c in 'int tcp set global ecncapability=default', 'int tcp set global timestamps=default',
                       'int tcp set global autotuninglevel=normal', 'int tcp set global rss=default',
                       'int tcp set global initialRto=3000', 'int tcp set global nonsackrttresiliency=default') {
            & netsh.exe $c.Split(' ') 2>&1 | Out-Null
        }
        & netsh.exe int tcp set supplemental template=internet congestionprovider=cubic 2>&1 | Out-Null
        Write-Ok 'TCP 全局参数 = Windows 默认'

        # 移除 Nagle 改动
        $ifRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'
        foreach ($k in @(Get-ChildItem -Path $ifRoot -ErrorAction SilentlyContinue)) {
            foreach ($n in 'TcpAckFrequency', 'TCPNoDelay', 'TcpDelAckTicks') {
                try { Remove-ItemProperty -Path $k.PSPath -Name $n -ErrorAction SilentlyContinue } catch {}
            }
        }
        Write-Ok 'Nagle 相关注册表项 = 已移除'
        try { Enable-NetAdapterPowerManagement -Name '*' -NoRestart -ErrorAction SilentlyContinue | Out-Null } catch {}
    }

    if ($state -and $state.DnsBackup) {
        foreach ($d in $state.DnsBackup) {
            try {
                if ($d.Servers -and @($d.Servers).Count -gt 0) {
                    Set-DnsClientServerAddress -InterfaceIndex $d.ifIndex -ServerAddresses @($d.Servers) -ErrorAction Stop
                } else {
                    Set-DnsClientServerAddress -InterfaceIndex $d.ifIndex -ResetServerAddresses -ErrorAction Stop
                }
                Write-Ok ("DNS 已还原: {0}" -f $d.Name)
            } catch { Write-Raw ("DNS 还原失败: {0}" -f $d.Name) }
        }
    } else {
        foreach ($a in (Get-ActiveAdapter)) {
            try { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue } catch {}
        }
        Write-Ok 'DNS = 自动获取'
    }

    if ($state -and $state.MtuBackup) {
        foreach ($m in $state.MtuBackup) {
            $mval = if ($m.Mtu) { [int]$m.Mtu } else { 1500 }
            if (Set-InterfaceMtu -Name $m.Name -Mtu $mval) {
                Write-Ok ("MTU 已还原: {0} = {1}" -f $m.Name, $mval)
            } else {
                Write-Raw ("MTU 还原失败: {0}" -f $m.Name)
            }
        }
    }

    if ($state -and $state.PowerSchemeBackup) {
        & powercfg.exe /setactive $state.PowerSchemeBackup 2>&1 | Out-Null
        Write-Ok ("电源方案已还原: {0}" -f $state.PowerSchemeBackup)
    } else {
        & powercfg.exe /setactive SCHEME_BALANCED 2>&1 | Out-Null
        Write-Ok '电源方案 = 平衡'
    }
    try { & ipconfig.exe /flushdns | Out-Null } catch {}
    Write-Title '恢复完成'
    Write-Info '部分项目（网卡高级属性、MTU）重启后完全生效。'
}

# ---------------------------------------------------------------- 主菜单
function Show-Banner {
    Clear-Host
    $lines = @(
        '  ____    _    __  __ _____ ____   ___   ___  ____  ',
        ' / ___|  / \  |  \/  | ____| __ ) / _ \ / _ \/ ___| ',
        '| |  _  / _ \ | |\/| |  _| |  _ \| | | | | | \___ \ ',
        '| |_| |/ ___ \| |  | | |___| |_) | |_| | |_| |___) |',
        ' \____/_/   \_\_|  |_|_____|____/ \___/ \___/|____/ '
    )
    foreach ($l in $lines) { Write-Host $l -ForegroundColor DarkCyan }
    Write-Host '            游戏网络与体验优化助手  v1.0' -ForegroundColor Cyan
    Write-Host ('   ' + ('-' * 56)) -ForegroundColor DarkGray
    $admin = if (Test-Admin) { '管理员 ✓' } else { '普通权限（部分功能需提权）' }
    Write-Host ("   权限: {0}    数据目录: {1}" -f $admin, $Script:DataDir) -ForegroundColor DarkGray
    Write-Host ''
}
function Show-Menu {
    Write-Host '   [1] 一键优化（网络 + 网卡 + 系统 + 电源）' -ForegroundColor White
    Write-Host '   [2] 网络体检（含评分与优化建议）' -ForegroundColor White
    Write-Host '   [3] DNS 测速并切换到最快' -ForegroundColor White
    Write-Host '   [4] 游戏进程加速（提优先级 / 绑物理核）' -ForegroundColor White
    Write-Host '   [5] 实时延迟监控（延迟 / 抖动 / 丢包 + 日志）' -ForegroundColor White
    Write-Host '   [6] 清理占带宽的后台程序' -ForegroundColor White
    Write-Host '   [7] 查看当前状态 / 恢复默认设置' -ForegroundColor White
    Write-Host '   [8] 网卡 MTU 自适应（PPPoE 1492 场景降重传）' -ForegroundColor White
    Write-Host '   [9] 帧数优化 FPS（HAGS / 瓶颈诊断 / 定时器 / 省内存）' -ForegroundColor White
    Write-Host '   [0] 退出' -ForegroundColor White
    Write-Host ''
}

function Invoke-MenuLoop {
    while ($true) {
        Show-Banner
        Show-Menu
        $sel = Read-Host '   请输入序号'
        switch ($sel) {
            '1' { Invoke-FullOptimize ; Read-Host '   回车返回菜单' | Out-Null }
            '2' {
                $t = Read-Host '   游戏服务器 IP/域名（可留空）'
                Show-NetReport -GameTarget $t | Out-Null
                Read-Host '   回车返回菜单' | Out-Null
            }
            '3' {
                $best = Invoke-DnsBenchmark
                if ($best) {
                    $a = Read-Host '   是否立即应用该 DNS? (y/N)'
                    if ($a -match '^[yY]') { Set-DnsServers -Pair $best.Pair }
                    else { Write-Info '已取消应用。' }
                }
                Read-Host '   回车返回菜单' | Out-Null
            }
            '4' { Show-GameProcessPicker ; Read-Host '   回车返回菜单' | Out-Null }
            '5' { Start-LatencyMonitor ; Read-Host '   回车返回菜单' | Out-Null }
            '6' {
                Write-Title '清理占带宽后台程序'
                $a = Read-Host '   将结束 OneDrive / 网盘 / 下载器 / 云同步等进程，确认? (y/N)'
                if ($a -match '^[yY]') {
                    $hit = Stop-BandwidthHogs
                    if ($hit.Count -gt 0) {
                        foreach ($h in $hit) { Write-Ok ("已结束 {0} (PID {1})" -f $h.ProcessName, $h.Id) }
                    } else { Write-Info '没有发现需要清理的进程。' }
                } else { Write-Info '已取消。' }
                Read-Host '   回车返回菜单' | Out-Null
            }
            '7' {
                Show-Status
                $a = Read-Host '   是否恢复默认设置? (y/N)'
                if ($a -match '^[yY]') { Restore-Defaults }
                Read-Host '   回车返回菜单' | Out-Null
            }
            '8' { Set-OptimalMtu ; Read-Host '   回车返回菜单' | Out-Null }
            '9' {
                $fps = Join-Path $Script:Root 'FpsBoost.ps1'
                if (Test-Path -LiteralPath $fps) {
                    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fps -Action menu
                } else { Write-BadOk '找不到 FpsBoost.ps1，请确认文件完整。' }
            }
            '0' { return }
            default { Write-Warn2 '无效序号'; Start-Sleep -Milliseconds 700 }
        }
    }
}

# ---------------------------------------------------------------- 入口
switch ($Action) {
    'status'  { Show-Status }
    'report'  { Show-NetReport -GameTarget $Target | Out-Null }
    'ping'    {
        Write-Title '延迟测试'
        $t = if ($Target) { $Target } else { '223.5.5.5' }
        $r = Invoke-Ping -Target $t -Times $Count -TimeoutMs 1500
        if ($r.Error) { Write-BadOk $r.Error }
        else {
            Write-Info ("目标 {0}: 平均 {1} ms  最小 {2}  最大 {3}  抖动 {4} ms  丢包 {5}%" -f $t, $r.Avg, $r.Min, $r.Max, $r.Jitter, $r.LossPct)
        }
    }
    'dns'     { Invoke-DnsBenchmark | Out-Null }
    'boost'   { Invoke-FullOptimize }
    'monitor' { Start-LatencyMonitor -Hosts $Target }
    'restore' { Restore-Defaults }
    'mtu'     { Set-OptimalMtu }
    'selftest' { Invoke-SelfTest }
    default   { Invoke-MenuLoop }
}
if (-not $NoPause -and $Action -ne 'menu') {
    Write-Host ''
    Read-Host '   按回车退出' | Out-Null
}
