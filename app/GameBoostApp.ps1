#requires -version 5.1
<#
=======================================================================
 GameBoost 游戏助手 · 桌面应用（WPF）
 ---------------------------------------------------------------------
 主窗口：仪表盘 / 网络 / 帧数 / 录屏 / 浮窗 / 设置
 浮窗  ：置顶、不抢游戏焦点、可拖拽，实时显示延迟/占用/录制状态
 录屏  ：ffmpeg + 硬件编码（QSV/NVENC/AMF 优先），低开销
 热键  ：F8 录制   F9 保存回放   F10 浮窗   F11 截图   F7 一键提速
=======================================================================
#>
param([switch]$Minimized, [string]$Snapshot = '', [string]$SnapshotPage = 'Dash', [string]$SnapshotOverlay = '')

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Drawing, System.Windows.Forms
$ErrorActionPreference = 'Stop'
# 让 WPF 直接按物理像素渲染（否则 125% 缩放下窗口被系统二次缩放，界面会被裁掉）
try {
    if (-not ('GboDpi' -as [type])) {
        Add-Type -TypeDefinition 'using System;using System.Runtime.InteropServices;public static class GboDpi{[DllImport("user32.dll")]public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);[DllImport("user32.dll")]public static extern bool SetProcessDPIAware();}'
    }
    if (-not [GboDpi]::SetProcessDpiAwarenessContext([IntPtr](-4))) { [void][GboDpi]::SetProcessDPIAware() }
} catch { }
. (Join-Path $PSScriptRoot 'Core.ps1')

if (-not $Snapshot -and -not $SnapshotOverlay) {
    $mtx = New-Object System.Threading.Mutex($false, 'Global\GameBoostAppSingleInstance')
    if (-not $mtx.WaitOne(0)) { return }   # 已有实例在跑
}
$Script:Cfg = Get-Config
$Script:FfInfo = Get-FfmpegInfo
$Script:IsAdmin = Test-Admin
$Script:CliLog = ''
$Script:CliProcess = $null
$Script:Overlay = $null
$Script:RecUiTimer = $null

# =====================================================================  主窗口 XAML
$xamlMain = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="Win" Title="GameBoost 游戏助手" Height="640" Width="1120"
        MinHeight="560" MinWidth="1000"
        WindowStartupLocation="CenterScreen" Background="#0B1119"
        FontFamily="Microsoft YaHei UI" TextOptions.TextFormattingMode="Display"
        UseLayoutRounding="True">
  <Window.Resources>
    <SolidColorBrush x:Key="CardBg" Color="#141D28"/>
    <SolidColorBrush x:Key="Line" Color="#1E2B38"/>
    <SolidColorBrush x:Key="Accent" Color="#22D3C4"/>
    <SolidColorBrush x:Key="Dim" Color="#7C8C9C"/>
    <Style x:Key="NavBtn" TargetType="Button">
      <Setter Property="Foreground" Value="#B9C7D4"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Padding" Value="16,11"/>
      <Setter Property="Margin" Value="8,2"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#16212D"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="ActBtn" TargetType="Button">
      <Setter Property="Foreground" Value="#E6F1F5"/>
      <Setter Property="Background" Value="#1B2836"/>
      <Setter Property="BorderBrush" Value="#2A3B4C"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="Margin" Value="0,0,8,8"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="7" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#24374A"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#22D3C4"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="PrimaryBtn" TargetType="Button" BasedOn="{StaticResource ActBtn}">
      <Setter Property="Background" Value="#15494A"/>
      <Setter Property="BorderBrush" Value="#22D3C4"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{StaticResource CardBg}"/>
      <Setter Property="CornerRadius" Value="10"/>
      <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="14,10"/>
      <Setter Property="Margin" Value="0,0,10,10"/>
    </Style>
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="#C7D5E0"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#C7D5E0"/>
      <Setter Property="Margin" Value="0,4,18,4"/>
      <Setter Property="FontSize" Value="13"/>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Width" Value="120"/>
      <Setter Property="Margin" Value="0,0,12,0"/>
      <Setter Property="Background" Value="#16212D"/>
      <Setter Property="Foreground" Value="#0B1119"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Padding" Value="6,4"/>
    </Style>
    <Style x:Key="OutBox" TargetType="TextBox">
      <Setter Property="Background" Value="#0A1119"/>
      <Setter Property="Foreground" Value="#9FE8DF"/>
      <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Padding" Value="10"/>
      <Setter Property="IsReadOnly" Value="True"/>
      <Setter Property="TextWrapping" Value="NoWrap"/>
      <Setter Property="VerticalScrollBarVisibility" Value="Auto"/>
      <Setter Property="HorizontalScrollBarVisibility" Value="Auto"/>
    </Style>
    <Style x:Key="Hk" TargetType="TextBox">
      <Setter Property="Width" Value="90"/>
      <Setter Property="Background" Value="#16212D"/>
      <Setter Property="Foreground" Value="#E6F1F5"/>
      <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
      <Setter Property="Padding" Value="6,5"/>
      <Setter Property="Margin" Value="0,0,10,0"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="TextAlignment" Value="Center"/>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="214"/>
      <ColumnDefinition Width="*"/>
    </Grid.ColumnDefinitions>
    <Grid.RowDefinitions>
      <RowDefinition Height="*"/>
      <RowDefinition Height="32"/>
    </Grid.RowDefinitions>

    <!-- ============ 侧边栏 ============ -->
    <Border Grid.Column="0" Background="#0E1621" BorderBrush="#16212D" BorderThickness="0,0,1,0">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Margin="18,20,18,14">
          <TextBlock Text="GAMEBOOST" FontSize="20" FontWeight="Bold" Foreground="#22D3C4"/>
          <TextBlock Text="游戏助手 · 网络 · 帧数 · 录屏" FontSize="11" Foreground="#5F7285" Margin="0,3,0,0"/>
        </StackPanel>
        <StackPanel Grid.Row="1" x:Name="NavPanel">
          <Button x:Name="NavDash"     Style="{StaticResource NavBtn}" Content="仪表盘"/>
          <Button x:Name="NavNet"      Style="{StaticResource NavBtn}" Content="网络优化"/>
          <Button x:Name="NavFps"      Style="{StaticResource NavBtn}" Content="帧数优化"/>
          <Button x:Name="NavRec"      Style="{StaticResource NavBtn}" Content="录屏"/>
          <Button x:Name="NavOverlay"  Style="{StaticResource NavBtn}" Content="游戏浮窗"/>
          <Button x:Name="NavSettings" Style="{StaticResource NavBtn}" Content="设置"/>
        </StackPanel>
        <StackPanel Grid.Row="2" Margin="14,10,14,14">
          <Border Background="#101A24" CornerRadius="8" Padding="10,8" Margin="0,0,0,8">
            <StackPanel>
              <TextBlock x:Name="TxtAdmin" Text="权限：检测中" FontSize="11" Foreground="#7C8C9C"/>
              <TextBlock x:Name="TxtFfState" Text="录屏组件：检测中" FontSize="11" Foreground="#7C8C9C" Margin="0,2,0,0"/>
            </StackPanel>
          </Border>
          <Button x:Name="BtnElevate" Style="{StaticResource ActBtn}" Content="以管理员身份重启" Margin="0"/>
        </StackPanel>
      </Grid>
    </Border>

    <!-- ============ 内容区 ============ -->
    <Grid Grid.Column="1" Margin="18,16,18,8">

      <!-- 仪表盘 -->
      <Grid x:Name="PageDash">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <TextBlock Grid.Row="0" Text="仪表盘" FontSize="22" FontWeight="Bold" Foreground="#E8F3F7" Margin="0,0,0,12"/>

        <UniformGrid Grid.Row="1" Columns="2" Rows="3">
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="网络延迟" FontSize="11" Foreground="{StaticResource Dim}"/>
              <StackPanel Orientation="Horizontal">
                <TextBlock x:Name="TxtPing" Text="--" FontSize="28" FontWeight="Bold" Foreground="#22D3C4"/>
                <TextBlock Text=" ms" FontSize="12" Foreground="{StaticResource Dim}" VerticalAlignment="Bottom" Margin="2,0,0,4"/>
              </StackPanel>
              <TextBlock x:Name="TxtPingSub" Text="丢包 --" FontSize="11" Foreground="{StaticResource Dim}"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="GPU 占用" FontSize="11" Foreground="{StaticResource Dim}"/>
              <TextBlock x:Name="TxtGpu" Text="--" FontSize="28" FontWeight="Bold" Foreground="#7DD3FC"/>
              <TextBlock Text="3D 引擎" FontSize="11" Foreground="{StaticResource Dim}"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="CPU 占用" FontSize="11" Foreground="{StaticResource Dim}"/>
              <TextBlock x:Name="TxtCpu" Text="--" FontSize="28" FontWeight="Bold" Foreground="#FBBF24"/>
              <TextBlock x:Name="TxtTimer" Text="定时器 -- ms" FontSize="11" Foreground="{StaticResource Dim}"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="可用内存" FontSize="11" Foreground="{StaticResource Dim}"/>
              <TextBlock x:Name="TxtRam" Text="--" FontSize="28" FontWeight="Bold" Foreground="#A78BFA"/>
              <TextBlock Text="MB" FontSize="11" Foreground="{StaticResource Dim}"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="当前游戏" FontSize="11" Foreground="{StaticResource Dim}"/>
              <TextBlock x:Name="TxtGame" Text="未检测到" FontSize="16" FontWeight="SemiBold" Foreground="#E8F3F7" TextTrimming="CharacterEllipsis"/>
              <TextBlock x:Name="TxtGameCpu" Text="进程占用 --" FontSize="11" Foreground="{StaticResource Dim}"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="录制状态" FontSize="11" Foreground="{StaticResource Dim}"/>
              <StackPanel Orientation="Horizontal">
                <Ellipse x:Name="DotRec" Width="10" Height="10" Fill="#3B4A5A" VerticalAlignment="Center" Margin="0,0,7,0"/>
                <TextBlock x:Name="TxtRecDash" Text="待机" FontSize="15" FontWeight="SemiBold" Foreground="#E8F3F7"/>
              </StackPanel>
              <TextBlock x:Name="TxtRecLen2" Text="--" FontSize="11" Foreground="{StaticResource Dim}"/>
            </StackPanel>
          </Border>
        </UniformGrid>

        <StackPanel Grid.Row="2" Margin="0,4,0,8">
          <WrapPanel>
            <Button x:Name="BtnBoost"   Style="{StaticResource PrimaryBtn}" Content="一键提速" />
            <Button x:Name="BtnRecDash" Style="{StaticResource ActBtn}" Content="开始录制" />
            <Button x:Name="BtnOverlay" Style="{StaticResource ActBtn}" Content="显示浮窗" />
            <Button x:Name="BtnTrim"    Style="{StaticResource ActBtn}" Content="清理内存" />
            <Button x:Name="BtnShot"    Style="{StaticResource ActBtn}" Content="截图" />
          </WrapPanel>
        </StackPanel>

        <Border Grid.Row="3" Background="{StaticResource CardBg}" CornerRadius="10" BorderBrush="{StaticResource Line}" BorderThickness="1" Padding="10">
          <DockPanel>
            <TextBlock DockPanel.Dock="Top" Text="日志" FontSize="11" Foreground="{StaticResource Dim}" Margin="2,0,0,6"/>
            <TextBox x:Name="TxtLog" Style="{StaticResource OutBox}" Height="Auto"/>
          </DockPanel>
        </Border>
      </Grid>

      <!-- 网络 -->
      <Grid x:Name="PageNet" Visibility="Collapsed">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <TextBlock Grid.Row="0" Text="网络优化" FontSize="22" FontWeight="Bold" Foreground="#E8F3F7" Margin="0,0,0,6"/>
        <StackPanel Grid.Row="1">
          <TextBlock Text="治理延迟 / 抖动 / 丢包：协议栈、网卡、DNS、MTU。输出与命令行版完全一致。" FontSize="12" Foreground="{StaticResource Dim}" Margin="0,0,0,10"/>
          <WrapPanel>
            <Button x:Name="BtnNetReport" Style="{StaticResource PrimaryBtn}" Content="网络体检（含评分）"/>
            <Button x:Name="BtnDns"       Style="{StaticResource ActBtn}" Content="DNS 测速并推荐"/>
            <Button x:Name="BtnNetBoost"  Style="{StaticResource ActBtn}" Content="一键网络优化"/>
            <Button x:Name="BtnNetStatus" Style="{StaticResource ActBtn}" Content="当前网络状态"/>
            <Button x:Name="BtnNetClear"  Style="{StaticResource ActBtn}" Content="清空输出"/>
          </WrapPanel>
        </StackPanel>
        <TextBox Grid.Row="2" x:Name="TxtNetOut" Style="{StaticResource OutBox}" Margin="0,6,0,0"/>
      </Grid>

      <!-- 帧数 -->
      <Grid x:Name="PageFps" Visibility="Collapsed">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <TextBlock Grid.Row="0" Text="帧数优化" FontSize="22" FontWeight="Bold" Foreground="#E8F3F7" Margin="0,0,0,6"/>
        <StackPanel Grid.Row="1">
          <TextBlock Text="提高帧数、改善 1% Low 卡顿：HAGS / 节流 / 合成 / VBS / 定时器精度。" FontSize="12" Foreground="{StaticResource Dim}" Margin="0,0,0,10"/>
          <WrapPanel>
            <Button x:Name="BtnFpsProfile" Style="{StaticResource PrimaryBtn}" Content="帧数体检"/>
            <Button x:Name="BtnFpsDiag"    Style="{StaticResource ActBtn}" Content="瓶颈诊断（10 秒）"/>
            <Button x:Name="BtnFpsApply"   Style="{StaticResource ActBtn}" Content="一键帧数优化"/>
            <Button x:Name="BtnFpsMem"     Style="{StaticResource ActBtn}" Content="内存整理"/>
            <Button x:Name="BtnTimer"      Style="{StaticResource ActBtn}" Content="定时器 0.5ms"/>
            <Button x:Name="BtnGameCfg"    Style="{StaticResource ActBtn}" Content="为当前游戏写图形配置"/>
            <Button x:Name="BtnFpsClear"   Style="{StaticResource ActBtn}" Content="清空输出"/>
          </WrapPanel>
          <WrapPanel Margin="0,2,0,6">
            <CheckBox x:Name="ChkVbs"  Content="同时关闭 VBS/内存完整性（需重启）"/>
            <CheckBox x:Name="ChkTick" Content="关闭内核动态节拍（需重启）"/>
            <CheckBox x:Name="ChkMinCpu" Content="最小 CPU 状态 100%"/>
          </WrapPanel>
        </StackPanel>
        <Border Grid.Row="2" Background="#101C24" CornerRadius="8" Padding="12,9" Margin="0,0,0,8"
                BorderBrush="#1E2B38" BorderThickness="1">
          <TextBlock x:Name="TxtVerdict" Text="点「瓶颈诊断」开始采样：GPU 吃满=显卡瓶颈，GPU 空闲而 CPU 忙=CPU 瓶颈。" TextWrapping="Wrap" FontSize="12.5"/>
        </Border>
        <TextBox Grid.Row="3" x:Name="TxtFpsOut" Style="{StaticResource OutBox}"/>
      </Grid>

      <!-- 录屏 -->
      <Grid x:Name="PageRec" Visibility="Collapsed">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/><RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <TextBlock Grid.Row="0" Text="录屏（低开销）" FontSize="22" FontWeight="Bold" Foreground="#E8F3F7" Margin="0,0,0,6"/>

        <StackPanel Grid.Row="1" Margin="0,0,0,10">
          <TextBlock Text="优先走显卡硬件编码（Intel QSV / NVIDIA NVENC / AMD AMF），CPU 只负责抓屏；ffmpeg 进程自动降到 BelowNormal，游戏优先级更高。"
                     FontSize="12" Foreground="{StaticResource Dim}" TextWrapping="Wrap" Margin="0,0,0,10"/>
          <WrapPanel Margin="0,0,0,8">
            <TextBlock Text="编码器" VerticalAlignment="Center" FontSize="12" Margin="0,0,6,0" Foreground="{StaticResource Dim}"/>
            <ComboBox x:Name="CmbEncoder" Width="104"/>
            <TextBlock Text="帧率" VerticalAlignment="Center" FontSize="12" Margin="14,0,6,0" Foreground="{StaticResource Dim}"/>
            <ComboBox x:Name="CmbFps" Width="76"/>
            <TextBlock Text="质量" VerticalAlignment="Center" FontSize="12" Margin="14,0,6,0" Foreground="{StaticResource Dim}"/>
            <ComboBox x:Name="CmbQuality" Width="76"/>
            <TextBlock Text="缩放" VerticalAlignment="Center" FontSize="12" Margin="14,0,6,0" Foreground="{StaticResource Dim}"/>
            <ComboBox x:Name="CmbScale" Width="88"/>
            <TextBlock Text="码率" VerticalAlignment="Center" FontSize="12" Margin="14,0,6,0" Foreground="{StaticResource Dim}"/>
            <ComboBox x:Name="CmbBitrate" Width="88"/>
          </WrapPanel>
          <WrapPanel>
            <CheckBox x:Name="ChkAudio" Content="录制系统声音（需要虚拟声卡，检测不到则只录画面）"/>
            <CheckBox x:Name="ChkReplay" Content="开启回放缓冲（时刻在录，按 F9 保存刚才的一段）"/>
          </WrapPanel>
        </StackPanel>

        <StackPanel Grid.Row="2">
          <WrapPanel>
            <Button x:Name="BtnRec"        Style="{StaticResource PrimaryBtn}" Content="开始录制 (F8)"/>
            <Button x:Name="BtnSaveReplay" Style="{StaticResource ActBtn}" Content="保存回放 (F9)"/>
            <Button x:Name="BtnShot2"      Style="{StaticResource ActBtn}" Content="截图 (F11)"/>
            <Button x:Name="BtnOpenDir"    Style="{StaticResource ActBtn}" Content="打开录制文件夹"/>
            <Button x:Name="BtnGetFfmpeg"  Style="{StaticResource ActBtn}" Content="检测/安装录屏组件"/>
            <Button x:Name="BtnRecOverhead" Style="{StaticResource ActBtn}" Content="实测录制开销"/>
          </WrapPanel>
        </StackPanel>

        <Border Grid.Row="3" Background="{StaticResource CardBg}" CornerRadius="10" BorderBrush="{StaticResource Line}"
                BorderThickness="1" Padding="14,10" Margin="0,0,0,8">
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0">
              <TextBlock Text="状态" FontSize="11" Foreground="{StaticResource Dim}"/>
              <TextBlock x:Name="TxtRecState" Text="待机" FontSize="15" FontWeight="SemiBold"/>
            </StackPanel>
            <StackPanel Grid.Column="1">
              <TextBlock Text="时长" FontSize="11" Foreground="{StaticResource Dim}"/>
              <TextBlock x:Name="TxtRecTime" Text="00:00:00" FontSize="15" FontWeight="SemiBold"/>
            </StackPanel>
            <StackPanel Grid.Column="2">
              <TextBlock Text="大小" FontSize="11" Foreground="{StaticResource Dim}"/>
              <TextBlock x:Name="TxtRecSize" Text="--" FontSize="15" FontWeight="SemiBold"/>
            </StackPanel>
            <StackPanel Grid.Column="3">
              <TextBlock Text="编码/抓屏" FontSize="11" Foreground="{StaticResource Dim}"/>
              <TextBlock x:Name="TxtRecEnc" Text="--" FontSize="15" FontWeight="SemiBold"/>
            </StackPanel>
          </Grid>
        </Border>

        <TextBox Grid.Row="4" x:Name="TxtRecOut" Style="{StaticResource OutBox}"/>
      </Grid>

      <!-- 浮窗 -->
      <Grid x:Name="PageOverlay" Visibility="Collapsed">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <TextBlock Grid.Row="0" Text="游戏浮窗" FontSize="22" FontWeight="Bold" Foreground="#E8F3F7" Margin="0,0,0,6"/>
        <StackPanel Grid.Row="1">
          <TextBlock Text="置顶显示且不抢游戏焦点（点击不会把游戏切到后台），可拖到任意角落。热键 F10 显示/隐藏。"
                     FontSize="12" Foreground="{StaticResource Dim}" TextWrapping="Wrap" Margin="0,0,0,10"/>
          <WrapPanel Margin="0,0,0,6">
            <CheckBox x:Name="ChkOverlayOn" Content="启用浮窗"/>
            <CheckBox x:Name="ChkOvPing" Content="延迟"/>
            <CheckBox x:Name="ChkOvGpu" Content="GPU"/>
            <CheckBox x:Name="ChkOvCpu" Content="CPU"/>
            <CheckBox x:Name="ChkOvRam" Content="内存"/>
            <CheckBox x:Name="ChkOvGame" Content="游戏名"/>
            <CheckBox x:Name="ChkOvRec" Content="录制状态"/>
          </WrapPanel>
          <WrapPanel Margin="0,0,0,10">
            <CheckBox x:Name="ChkOvClick" Content="鼠标穿透（完全不影响点击游戏）"/>
          </WrapPanel>
          <WrapPanel Margin="0,0,0,10">
            <TextBlock Text="透明度" VerticalAlignment="Center" FontSize="12" Foreground="{StaticResource Dim}" Margin="0,0,8,0"/>
            <Slider x:Name="SldOpacity" Width="180" Minimum="0.4" Maximum="1" TickFrequency="0.05" IsSnapToTickEnabled="True" VerticalAlignment="Center"/>
            <Button x:Name="BtnOvApply" Style="{StaticResource ActBtn}" Content="应用设置" Margin="14,0,8,0"/>
            <Button x:Name="BtnOvShow"  Style="{StaticResource ActBtn}" Content="显示浮窗" Margin="0,0,8,0"/>
            <Button x:Name="BtnOvReset" Style="{StaticResource ActBtn}" Content="重置位置" Margin="0"/>
          </WrapPanel>
        </StackPanel>
        <Border Grid.Row="2" Style="{StaticResource Card}" VerticalAlignment="Top">
          <StackPanel>
            <TextBlock Text="热键（全局生效，游戏内也能按）" FontSize="13" FontWeight="SemiBold" Foreground="#22D3C4" Margin="0,0,0,8"/>
            <TextBlock Text="F8  开始 / 停止录制      F9  保存回放      F10  显示 / 隐藏浮窗" FontSize="12.5"/>
            <TextBlock Text="F11 截图                 F7  一键提速（清内存 + 定时器 + 提优先级）" FontSize="12.5" Margin="0,4,0,0"/>
            <TextBlock Text="提示：浮窗开启鼠标穿透后，请用 F10 隐藏、或在主窗口这里关掉穿透。" FontSize="12" Foreground="{StaticResource Dim}" Margin="0,10,0,0" TextWrapping="Wrap"/>
          </StackPanel>
        </Border>
      </Grid>

      <!-- 设置 -->
      <Grid x:Name="PageSettings" Visibility="Collapsed">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <TextBlock Grid.Row="0" Text="设置" FontSize="22" FontWeight="Bold" Foreground="#E8F3F7" Margin="0,0,0,12"/>
        <StackPanel Grid.Row="1">
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="全局热键" FontSize="13" FontWeight="SemiBold" Foreground="#22D3C4" Margin="0,0,0,8"/>
              <WrapPanel>
                <TextBlock Text="录制" VerticalAlignment="Center" FontSize="12" Foreground="{StaticResource Dim}" Margin="0,0,6,0"/>
                <TextBox x:Name="TxtHkRec" Style="{StaticResource Hk}"/>
                <TextBlock Text="回放" VerticalAlignment="Center" FontSize="12" Foreground="{StaticResource Dim}" Margin="6,0,6,0"/>
                <TextBox x:Name="TxtHkReplay" Style="{StaticResource Hk}"/>
                <TextBlock Text="浮窗" VerticalAlignment="Center" FontSize="12" Foreground="{StaticResource Dim}" Margin="6,0,6,0"/>
                <TextBox x:Name="TxtHkOverlay" Style="{StaticResource Hk}"/>
                <TextBlock Text="截图" VerticalAlignment="Center" FontSize="12" Foreground="{StaticResource Dim}" Margin="6,0,6,0"/>
                <TextBox x:Name="TxtHkShot" Style="{StaticResource Hk}"/>
                <TextBlock Text="提速" VerticalAlignment="Center" FontSize="12" Foreground="{StaticResource Dim}" Margin="6,0,6,0"/>
                <TextBox x:Name="TxtHkBoost" Style="{StaticResource Hk}"/>
                <Button x:Name="BtnSaveHk" Style="{StaticResource PrimaryBtn}" Content="保存并重新注册" Margin="4,0,0,0"/>
              </WrapPanel>
              <TextBlock x:Name="TxtHkState" Text="支持 F1~F24 或单个字母；被别的软件占用时会提示注册失败。" FontSize="11.5" Foreground="{StaticResource Dim}" Margin="0,8,0,0"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <StackPanel>
              <TextBlock Text="系统集成" FontSize="13" FontWeight="SemiBold" Foreground="#22D3C4" Margin="0,0,0,8"/>
              <WrapPanel>
                <Button x:Name="BtnAutostart" Style="{StaticResource ActBtn}" Content="加入开机启动"/>
                <Button x:Name="BtnNoAutostart" Style="{StaticResource ActBtn}" Content="取消开机启动"/>
                <Button x:Name="BtnOpenData" Style="{StaticResource ActBtn}" Content="打开数据目录"/>
                <Button x:Name="BtnOpenLog" Style="{StaticResource ActBtn}" Content="查看日志"/>
                <Button x:Name="BtnElevate2" Style="{StaticResource ActBtn}" Content="以管理员身份重启"/>
              </WrapPanel>
              <TextBlock x:Name="TxtPaths" Text="" FontSize="11.5" Foreground="{StaticResource Dim}" TextWrapping="Wrap" Margin="0,6,0,0"/>
            </StackPanel>
          </Border>
        </StackPanel>
        <Border Grid.Row="2" Style="{StaticResource Card}" VerticalAlignment="Top">
          <StackPanel>
            <TextBlock x:Name="TxtEnv" Text="" FontSize="12" TextWrapping="Wrap"/>
          </StackPanel>
        </Border>
      </Grid>
    </Grid>

    <!-- ============ 状态栏 ============ -->
    <Border Grid.Row="1" Grid.ColumnSpan="2" Background="#0E1621" BorderBrush="#16212D" BorderThickness="0,1,0,0">
      <Grid Margin="14,0">
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <TextBlock x:Name="TxtStatus" Grid.Column="0" Text="就绪" FontSize="11.5" Foreground="#7C8C9C" VerticalAlignment="Center"/>
        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
          <Ellipse x:Name="DotRecBar" Width="8" Height="8" Fill="#3B4A5A" Margin="0,0,6,0"/>
          <TextBlock x:Name="TxtRecBar" Text="未录制" FontSize="11.5" Foreground="#7C8C9C"/>
        </StackPanel>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

# =====================================================================  浮窗 XAML
$xamlOverlay = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="Ov" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" Width="252" Height="196"
        ResizeMode="NoResize" FontFamily="Microsoft YaHei UI"
        TextOptions.TextFormattingMode="Display" UseLayoutRounding="True">
  <Border x:Name="OvRoot" Background="#E00B1119" CornerRadius="12" BorderBrush="#5522D3C4" BorderThickness="1" Padding="12,8">
    <StackPanel Width="224">
      <Grid Margin="0,0,0,6">
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <TextBlock x:Name="OvGame" Grid.Column="0" Text="未检测到游戏" FontSize="12" FontWeight="SemiBold"
                   Foreground="#22D3C4" TextTrimming="CharacterEllipsis"/>
        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
          <Ellipse x:Name="OvDot" Width="8" Height="8" Fill="#3B4A5A" Margin="0,0,4,0"/>
          <TextBlock x:Name="OvRecTime" Text="" FontSize="11" Foreground="#F87171"/>
        </StackPanel>
      </Grid>
      <Grid x:Name="RowPing" Margin="0,1">
        <Grid.ColumnDefinitions><ColumnDefinition Width="58"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <TextBlock Grid.Column="0" Text="延迟" FontSize="11.5" Foreground="#7C8C9C"/>
        <TextBlock x:Name="OvPing" Grid.Column="1" Text="-- ms" FontSize="14" FontWeight="Bold" Foreground="#22D3C4"/>
      </Grid>
      <Grid x:Name="RowGpu" Margin="0,1">
        <Grid.ColumnDefinitions><ColumnDefinition Width="58"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <TextBlock Grid.Column="0" Text="GPU" FontSize="11.5" Foreground="#7C8C9C"/>
        <TextBlock x:Name="OvGpu" Grid.Column="1" Text="-- %" FontSize="12.5" Foreground="#7DD3FC"/>
      </Grid>
      <Grid x:Name="RowCpu" Margin="0,1">
        <Grid.ColumnDefinitions><ColumnDefinition Width="58"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <TextBlock Grid.Column="0" Text="CPU" FontSize="11.5" Foreground="#7C8C9C"/>
        <TextBlock x:Name="OvCpu" Grid.Column="1" Text="-- %" FontSize="12.5" Foreground="#FBBF24"/>
      </Grid>
      <Grid x:Name="RowRam" Margin="0,1">
        <Grid.ColumnDefinitions><ColumnDefinition Width="58"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <TextBlock Grid.Column="0" Text="内存" FontSize="11.5" Foreground="#7C8C9C"/>
        <TextBlock x:Name="OvRam" Grid.Column="1" Text="-- MB" FontSize="12.5" Foreground="#A78BFA"/>
      </Grid>
            <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
        <Button x:Name="OvBtnRec" Background="#1B2836" Foreground="#DDE9F0" BorderBrush="#2A3B4C" BorderThickness="1"
                Width="64" Height="26" Padding="0" FontFamily="Microsoft YaHei UI" Cursor="Hand">
          <TextBlock Text="录制" FontSize="11" TextWrapping="NoWrap"/>
        </Button>
        <Button x:Name="OvBtnBoost" Background="#15494A" Foreground="#DDE9F0" BorderBrush="#22D3C4" BorderThickness="1"
                Width="64" Height="26" Padding="0" FontFamily="Microsoft YaHei UI" Margin="6,0,0,0" Cursor="Hand">
          <TextBlock Text="提速" FontSize="11" TextWrapping="NoWrap"/>
        </Button>
        <Button x:Name="OvBtnHide" Background="#1B2836" Foreground="#DDE9F0" BorderBrush="#2A3B4C" BorderThickness="1"
                Width="64" Height="26" Padding="0" FontFamily="Microsoft YaHei UI" Margin="6,0,0,0" Cursor="Hand">
          <TextBlock Text="收起" FontSize="11" TextWrapping="NoWrap"/>
        </Button>
      </StackPanel>
    </StackPanel>
  </Border>
</Window>
'@

# =====================================================================  加载界面
$win = [System.Windows.Markup.XamlReader]::Parse($xamlMain)
$ico = Get-AppIconPath
function N { param([string]$n) return $win.FindName($n) }

# 常用控件引用
$NavButtons = @{
    Dash = N 'NavDash'; Net = N 'NavNet'; Fps = N 'NavFps'
    Rec = N 'NavRec'; Overlay = N 'NavOverlay'; Settings = N 'NavSettings'
}
$Pages = @{
    Dash = N 'PageDash'; Net = N 'PageNet'; Fps = N 'PageFps'
    Rec = N 'PageRec'; Overlay = N 'PageOverlay'; Settings = N 'PageSettings'
}
$TxtLog = N 'TxtLog'
$Script:LogBox = $TxtLog

function Set-Page {
    param([string]$Key)
    foreach ($k in $Pages.Keys) { $Pages[$k].Visibility = 'Collapsed' }
    if ($Pages[$Key]) { $Pages[$Key].Visibility = 'Visible' }
    foreach ($k in $NavButtons.Keys) {
        if ($k -eq $Key) {
            $NavButtons[$k].Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(255, 21, 73, 74))
            $NavButtons[$k].Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(255, 34, 211, 196))
        } else {
            $NavButtons[$k].Background = [System.Windows.Media.Brushes]::Transparent
            $NavButtons[$k].Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(255, 185, 199, 212))
        }
    }
}
function Update-Ui {
    try { $win.Dispatcher.Invoke([System.Action] {}, [System.Windows.Threading.DispatcherPriority]::Render) } catch {}
}
function Set-Status { param([string]$t) (N 'TxtStatus').Text = $t }

# =====================================================================  初始化控件值
$CmbEncoder = N 'CmbEncoder'; $CmbFps = N 'CmbFps'; $CmbQuality = N 'CmbQuality'
$CmbScale = N 'CmbScale'; $CmbBitrate = N 'CmbBitrate'
$encItems = @('auto', 'qsv', 'nvenc', 'amf', 'x264')
$CmbEncoder.ItemsSource = $encItems
$CmbFps.ItemsSource = @('30', '45', '60', '90', '120')
$CmbQuality.ItemsSource = @('18', '20', '23', '25', '28')
$CmbScale.ItemsSource = @('原始', '1600', '1280', '1024', '960')
$CmbBitrate.ItemsSource = @('6M', '8M', '12M', '20M', '30M')
try {
    $CmbEncoder.SelectedItem = $Script:Cfg.Recorder.Encoder
    $CmbFps.SelectedItem = "$($Script:Cfg.Recorder.Fps)"
    $CmbQuality.SelectedItem = "$($Script:Cfg.Recorder.Quality)"
    $sc = [int]$Script:Cfg.Recorder.Scale
    $CmbScale.SelectedItem = if ($sc -le 0) { '原始' } else { "$sc" }
    $CmbBitrate.SelectedItem = $Script:Cfg.Recorder.Bitrate
} catch {}
if (-not $CmbEncoder.SelectedItem) { $CmbEncoder.SelectedIndex = 0 }
if (-not $CmbFps.SelectedItem) { $CmbFps.SelectedIndex = 2 }
if (-not $CmbQuality.SelectedItem) { $CmbQuality.SelectedIndex = 2 }
if (-not $CmbScale.SelectedItem) { $CmbScale.SelectedIndex = 0 }
if (-not $CmbBitrate.SelectedItem) { $CmbBitrate.SelectedIndex = 2 }

(N 'ChkAudio').IsChecked = [bool]$Script:Cfg.Recorder.Audio
(N 'ChkReplay').IsChecked = [bool]$Script:Cfg.Recorder.Replay.Enabled
(N 'ChkOverlayOn').IsChecked = [bool]$Script:Cfg.Overlay.Enabled
(N 'ChkOvPing').IsChecked = [bool]$Script:Cfg.Overlay.ShowPing
(N 'ChkOvGpu').IsChecked = [bool]$Script:Cfg.Overlay.ShowGpu
(N 'ChkOvCpu').IsChecked = [bool]$Script:Cfg.Overlay.ShowCpu
(N 'ChkOvRam').IsChecked = [bool]$Script:Cfg.Overlay.ShowRam
(N 'ChkOvGame').IsChecked = [bool]$Script:Cfg.Overlay.ShowGame
(N 'ChkOvRec').IsChecked = [bool]$Script:Cfg.Overlay.ShowRec
(N 'ChkOvClick').IsChecked = [bool]$Script:Cfg.Overlay.ClickThrough
(N 'SldOpacity').Value = [double]$Script:Cfg.Overlay.Opacity
(N 'TxtHkRec').Text = $Script:Cfg.Hotkeys.Record
(N 'TxtHkReplay').Text = $Script:Cfg.Hotkeys.Replay
(N 'TxtHkOverlay').Text = $Script:Cfg.Hotkeys.Overlay
(N 'TxtHkShot').Text = $Script:Cfg.Hotkeys.Screenshot
(N 'TxtHkBoost').Text = $Script:Cfg.Hotkeys.Boost
(N 'TxtAdmin').Text = if ($Script:IsAdmin) { '权限：管理员 ' } else { '权限：普通用户（部分功能受限）' }
(N 'TxtFfState').Text = if ($Script:FfInfo) { '录屏组件：已就绪' } else { '录屏组件：未安装' }
(N 'BtnElevate').IsEnabled = -not $Script:IsAdmin
(N 'BtnElevate2').IsEnabled = -not $Script:IsAdmin

$envInfo = @()
$envInfo += ("应用目录: {0}" -f $Script:AppDir)
$envInfo += ("录制目录: {0}" -f $Script:Cfg.Recorder.Dir)
$envInfo += ("配置/日志: {0}" -f $Script:DataDir)
$envInfo += ("ffmpeg  : {0}" -f $(if ($Script:FfInfo) { $Script:FfInfo.Path } else { '未安装（点录屏页的"检测/安装录屏组件"）' }))
(N 'TxtPaths').Text = ($envInfo -join "`r`n")
if ($Script:FfInfo) {
    $encTxt = @()
    if ($Script:FfInfo.Qsv) { $encTxt += 'Intel QSV' }
    if ($Script:FfInfo.Nvenc) { $encTxt += 'NVIDIA NVENC' }
    if ($Script:FfInfo.Amf) { $encTxt += 'AMD AMF' }
    if ($Script:FfInfo.X264) { $encTxt += 'x264(软编)' }
    (N 'TxtEnv').Text = ("ffmpeg : {0}`r`n可用硬件编码: {1}`r`n当前择优: {2}`r`n抓屏方式: {3}" -f
        $Script:FfInfo.Version, ($encTxt -join ' / '),
        (Get-BestEncoder -Info $Script:FfInfo -Prefer $Script:Cfg.Recorder.Encoder),
        $(if ($Script:FfInfo.Ddagrab) { 'DXGI 桌面复制(最低开销)' } else { 'GDI 抓屏(通用)' }))
} else {
    (N 'TxtEnv').Text = '录屏组件未安装。点录屏页「检测/安装录屏组件」，会从国内镜像下载 ffmpeg（约 80MB，几秒到一分钟）。'
}

# =====================================================================  输出工具
function Append-Cli {
    param([string]$Box, [string]$Text)
    $tb = N $Box
    if (-not $tb) { return }
    $tb.AppendText($Text)
    $tb.ScrollToEnd()
}

$Script:CliQueue = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
$Script:Jobs = New-Object System.Collections.ArrayList
$Script:CliTimer = New-Object System.Windows.Threading.DispatcherTimer
$Script:CliTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$Script:CliTimer.Add_Tick({
    while ($Script:CliQueue.Count -gt 0) {
        $item = $Script:CliQueue.Dequeue()
        Append-Cli -Box $item.Box -Text $item.Text
        if ($item.Done) { Set-Status $item.Status }
    }
    if ($Script:Jobs.Count -eq 0) { return }
    for ($i = $Script:Jobs.Count - 1; $i -ge 0; $i--) {
        $job = $Script:Jobs[$i]
        $proc = $job.Proc
        if (-not $proc.HasExited) { continue }
        $text = ''
        if (Test-Path -LiteralPath $job.Log) {
            try { $text = Get-Content -LiteralPath $job.Log -Raw -Encoding UTF8 } catch {}
        }
        $Script:CliQueue.Enqueue([pscustomobject]@{ Box = $job.Box; Text = $text; Done = $true; Status = "$($job.Label) 完成" })
        try { Remove-Item -LiteralPath $job.Log -Force -ErrorAction SilentlyContinue } catch {}
        try { $proc.Dispose() } catch {}
        [void]$Script:Jobs.RemoveAt($i)
    }
})

function Start-CliJob {
    param([string]$ScriptPath, [string]$Arguments, [string]$Box = 'TxtNetOut', [string]$Label = '')
    if (-not (Test-Path -LiteralPath $ScriptPath)) { Append-Cli $Box "`r`n[错误] 找不到脚本：$ScriptPath`r`n"; return }
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $log = Join-Path $Script:DataDir ("cli_{0}.log" -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    $cmd = "& '$ScriptPath' $Arguments *> '$log'"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $psExe
    $psi.Arguments = ('-NoProfile -ExecutionPolicy Bypass -Command "{0}"' -f $cmd)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    Append-Cli $Box ("`r`n===== {0} =====`r`n" -f $(if ($Label) { $Label } else { '执行中' }))
    Set-Status $(if ($Label) { "$Label 执行中..." } else { '执行中...' })
    [void]$Script:Jobs.Add([pscustomobject]@{ Proc = $p; Log = $log; Box = $Box; Label = $(if ($Label) { $Label } else { '任务' }) })
    $Script:CliTimer.Start()
}

# =====================================================================  页面切换
$NavButtons.Dash.Add_Click({ Set-Page -Key 'Dash' })
$NavButtons.Net.Add_Click({ Set-Page -Key 'Net' })
$NavButtons.Fps.Add_Click({ Set-Page -Key 'Fps' })
$NavButtons.Rec.Add_Click({ Set-Page -Key 'Rec' })
$NavButtons.Overlay.Add_Click({ Set-Page -Key 'Overlay' })
$NavButtons.Settings.Add_Click({ Set-Page -Key 'Settings' })

# =====================================================================  采样显示
$Script:UiTimer = New-Object System.Windows.Threading.DispatcherTimer
$Script:UiTimer.Interval = [TimeSpan]::FromSeconds(1)
$Script:UiTimer.Add_Tick({
    $s = $Script:StatsTable
    if (-not $s) { return }
    # 延迟
    if ($s.PingMs) {
        (N 'TxtPing').Text = "$($s.PingMs)"
        $col = if ($s.PingMs -lt 40) { '#22D3C4' } elseif ($s.PingMs -lt 90) { '#FBBF24' } else { '#F87171' }
        (N 'TxtPing').Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($col))
        (N 'TxtPingSub').Text = "丢包 $($s.PingLoss)%"
    } else {
        (N 'TxtPing').Text = '超时'
        (N 'TxtPingSub').Text = '丢包 100%'
    }
    if ($null -ne $s.Gpu) { (N 'TxtGpu').Text = "$($s.Gpu) %" } else { (N 'TxtGpu').Text = '--' }
    if ($null -ne $s.Cpu) { (N 'TxtCpu').Text = "$($s.Cpu) %" }
    if ($s.TimerMs) { (N 'TxtTimer').Text = "定时器 $($s.TimerMs) ms" }
    if ($null -ne $s.RamFree) { (N 'TxtRam').Text = "$($s.RamFree)" }
    if ($s.Game) {
        (N 'TxtGame').Text = $s.Game
        (N 'TxtGameCpu').Text = "进程占用 $($s.GameCpu)%"
    } else {
        (N 'TxtGame').Text = '未检测到游戏窗口'
    }
    # 录制状态
    $recOn = [bool]$Script:RecProcess
    $len = '--'
    if ($recOn -and $Script:RecStart) {
        $ts = (Get-Date) - $Script:RecStart
        $len = '{0:00}:{1:00}:{2:00}' -f [int]$ts.TotalHours, $ts.Minutes, $ts.Seconds
    }
    (N 'TxtRecDash').Text = if ($recOn) { '录制中' } else { '待机' }
    (N 'TxtRecLen2').Text = $len
    (N 'TxtRecBar').Text = if ($recOn) { "录制中 $len" } else { '未录制' }
    $dotFill = if ($recOn) { '#EF4444' } else { '#3B4A5A' }
    (N 'DotRec').Fill = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($dotFill))
    (N 'DotRecBar').Fill = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($dotFill))
    (N 'BtnRecDash').Content = if ($recOn) { '停止录制' } else { '开始录制' }
    (N 'BtnRec').Content = if ($recOn) { '停止录制 (F8)' } else { '开始录制 (F8)' }
    (N 'TxtRecState').Text = if ($recOn) { '录制中' } else { '待机' }
    (N 'TxtRecTime').Text = $len
    if ($recOn -and $Script:RecFile -and (Test-Path -LiteralPath $Script:RecFile)) {
        $mb = [math]::Round((Get-Item -LiteralPath $Script:RecFile).Length / 1MB, 1)
        (N 'TxtRecSize').Text = "$mb MB"
    }
    Update-Overlay
})

# =====================================================================  浮窗
function Update-Overlay {
    $ov = $Script:Overlay
    if (-not $ov) { return }
    $s = $Script:StatsTable
    if (-not $s) { return }
    if ($s.PingMs) {
        $ov.FindName('OvPing').Text = "$($s.PingMs) ms"
        $col = if ($s.PingMs -lt 40) { '#22D3C4' } elseif ($s.PingMs -lt 90) { '#FBBF24' } else { '#F87171' }
        $ov.FindName('OvPing').Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($col))
    } else { $ov.FindName('OvPing').Text = '超时' }
    $ov.FindName('OvGpu').Text = if ($null -ne $s.Gpu) { "$($s.Gpu) %" } else { '--' }
    $ov.FindName('OvCpu').Text = if ($null -ne $s.Cpu) { "$($s.Cpu) %" } else { '--' }
    $ov.FindName('OvRam').Text = if ($null -ne $s.RamFree) { "$($s.RamFree) MB" } else { '--' }
    $ov.FindName('OvGame').Text = if ($s.Game) { $s.Game } else { '未检测到游戏' }
    $recOn = [bool]$Script:RecProcess
    if ($recOn -and $Script:RecStart) {
        $ts = (Get-Date) - $Script:RecStart
        $ov.FindName('OvRecTime').Text = '{0:00}:{1:00}' -f [int]$ts.TotalMinutes, $ts.Seconds
        $ov.FindName('OvDot').Fill = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(255, 239, 68, 68))
    } else {
        $ov.FindName('OvRecTime').Text = ''
        $ov.FindName('OvDot').Fill = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(255, 59, 74, 90))
    }
}

function Show-Overlay {
    if ($Script:Overlay) { $Script:Overlay.Show(); $Script:Overlay.Activate() | Out-Null; return }
    $ov = [System.Windows.Markup.XamlReader]::Parse($xamlOverlay)
    $Script:Overlay = $ov
    if ($ico) { try { $ov.Icon = New-Object System.Windows.Media.Imaging.BitmapImage (New-Object Uri $ico) } catch {} }
    # 位置
    $x = [double]$Script:Cfg.Overlay.X; $y = [double]$Script:Cfg.Overlay.Y
    if ($x -lt 0 -or $y -lt 0) { $x = 24; $y = 140 }
    $ov.Left = $x; $ov.Top = $y
    $ov.Opacity = [double]$Script:Cfg.Overlay.Opacity
    # 拖动（用屏幕坐标算增量，避免移动窗口导致的漂移）
    $ov.Add_MouseLeftButtonDown({
        param($s, $e)
        $Script:DragOn = $true
        $pt = New-Object GBNative+POINT
        [void][GBNative]::GetCursorPos([ref]$pt)
        $Script:DragCursor = @($pt.X, $pt.Y)
        $Script:DragPos = @($ov.Left, $ov.Top)
        $ov.CaptureMouse()
    })
    $ov.Add_MouseMove({
        param($s, $e)
        if (-not $Script:DragOn) { return }
        $pt = New-Object GBNative+POINT
        [void][GBNative]::GetCursorPos([ref]$pt)
        $dx = $pt.X - $Script:DragCursor[0]
        $dy = $pt.Y - $Script:DragCursor[1]
        $ov.Left = $Script:DragPos[0] + $dx
        $ov.Top = $Script:DragPos[1] + $dy
    })
    $ov.Add_MouseLeftButtonUp({
        param($s, $e)
        $Script:DragOn = $false
        try { $ov.ReleaseMouseCapture() } catch {}
        $Script:Cfg.Overlay.X = [int]$ov.Left
        $Script:Cfg.Overlay.Y = [int]$ov.Top
        Save-Config $Script:Cfg
    })
    $ov.Add_Closed({ $Script:Overlay = $null })
    $ov.Show()
    # 设置窗口样式：不抢焦点 + 不显示在 Alt-Tab
    $h = (New-Object System.Windows.Interop.WindowInteropHelper($ov)).Handle
    Set-OverlayStyle -Hwnd $h
    if ($Script:Cfg.Overlay.ClickThrough) { Set-OverlayClickThrough -Hwnd $h -Enable $true }
    # 显示项
    Apply-OverlayOptions
    if (-not $Script:OvBound) { Bind-OverlayButtons; $Script:OvBound = $true }
    (N 'BtnOverlay').Content = '隐藏浮窗'
    Set-Status '浮窗已显示（F10 切换）'
}
function Hide-Overlay {
    if ($Script:Overlay) { try { $Script:Overlay.Hide() } catch {} }
    (N 'BtnOverlay').Content = '显示浮窗'
    Set-Status '浮窗已隐藏'
}
function Toggle-Overlay {
    if ($Script:Overlay -and $Script:Overlay.IsVisible) { Hide-Overlay } else { Show-Overlay }
}
function Apply-OverlayOptions {
    $ov = $Script:Overlay
    if (-not $ov) { return }
    $map = @{ RowPing = 'ShowPing'; RowGpu = 'ShowGpu'; RowCpu = 'ShowCpu'; RowRam = 'ShowRam' }
    foreach ($row in $map.Keys) {
        $el = $ov.FindName($row)
        if ($el) { $el.Visibility = if ($Script:Cfg.Overlay.($map[$row])) { 'Visible' } else { 'Collapsed' } }
    }
    $g = $ov.FindName('OvGame')
    if ($g) { $g.Visibility = if ($Script:Cfg.Overlay.ShowGame) { 'Visible' } else { 'Collapsed' } }
    $t = $ov.FindName('OvRecTime')
    if ($t -and -not $Script:Cfg.Overlay.ShowRec) { $t.Visibility = 'Collapsed' }
    $ov.Opacity = [double]$Script:Cfg.Overlay.Opacity
    $h = (New-Object System.Windows.Interop.WindowInteropHelper($ov)).Handle
    Set-OverlayClickThrough -Hwnd $h -Enable ([bool]$Script:Cfg.Overlay.ClickThrough)
}

# =====================================================================  录屏动作
function Sync-RecCfg {
    $Script:Cfg.Recorder.Encoder = $(if ($CmbEncoder.SelectedItem) { "$($CmbEncoder.SelectedItem)" } else { 'auto' })
    $Script:Cfg.Recorder.Fps = [int]$(if ($CmbFps.SelectedItem) { $CmbFps.SelectedItem } else { 60 })
    $Script:Cfg.Recorder.Quality = [int]$(if ($CmbQuality.SelectedItem) { $CmbQuality.SelectedItem } else { 23 })
    $Script:Cfg.Recorder.Bitrate = $(if ($CmbBitrate.SelectedItem) { "$($CmbBitrate.SelectedItem)" } else { '12M' })
    $scaleSel = if ($CmbScale.SelectedItem) { "$($CmbScale.SelectedItem)" } else { '原始' }
    $Script:Cfg.Recorder.Scale = if ($scaleSel -eq '原始') { 0 } else { [int]$scaleSel }
    $Script:Cfg.Recorder.Audio = [bool](N 'ChkAudio').IsChecked
    $Script:Cfg.Recorder.Replay.Enabled = [bool](N 'ChkReplay').IsChecked
    Save-Config $Script:Cfg
}
function Toggle-Recording {
    if ($Script:RecProcess) {
        $f = Stop-Recording
        Append-Cli 'TxtRecOut' ("`r`n 已停止，文件：{0}`r`n" -f $f)
        Set-Status '录制已停止'
        return
    }
    if (-not $Script:FfInfo) {
        Append-Cli 'TxtRecOut' "`r`n[!] 还没装录屏组件，先点「检测/安装录屏组件」。`r`n"
        return
    }
    Sync-RecCfg
    Set-Status '正在启动录制...'
    Update-Ui
    $ok = Start-Recording -Cfg $Script:Cfg.Recorder -Info $Script:FfInfo
    if ($ok) {
        try {
            # 录制进程降优先级，保证游戏优先
            $p = Get-Process -Id $Script:RecProcess.Id -ErrorAction SilentlyContinue
            if ($p) { $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal }
        } catch {}
        (N 'TxtRecEnc').Text = "$($Script:Cfg.Recorder.Encoder) / $($Script:Cfg.Recorder.Fps)fps"
        Append-Cli 'TxtRecOut' ("`r`n● 开始录制：{0}`r`n  {1}fps  质量 {2}  码率 {3}  缩放 {4}`r`n" -f
            $Script:RecFile, $Script:Cfg.Recorder.Fps, $Script:Cfg.Recorder.Quality, $Script:Cfg.Recorder.Bitrate,
            $(if ($Script:Cfg.Recorder.Scale -gt 0) { "$($Script:Cfg.Recorder.Scale) 宽" } else { '原始' }))
        Set-Status '录制中'
    } else {
        Append-Cli 'TxtRecOut' "`r`n[×] 启动失败，详情见日志（%LOCALAPPDATA%\GameBoost\logs\app.log）`r`n"
        Set-Status '录制启动失败'
    }
}
function Take-Shot {
    $f = Save-Screenshot
    if ($f) { Append-Cli 'TxtRecOut' ("`r`n 截图：{0}`r`n" -f $f); Set-Status '截图已保存' }
    else { Set-Status '截图失败（需要 ffmpeg）' }
}
function Do-Boost {
    Set-Status '正在提速...'
    Update-Ui
    $r = Invoke-MemoryTrim
    [void](Set-TimerPrecision -Enable $true)
    $g = Get-GameProcess
    $pri = $false
    if ($g) { $pri = Set-GamePriority -Process $g -Affinity }
    $Script:Cfg.Recorder | Out-Null
    Write-AppLog ("一键提速: 清理 {0} 进程 释放 {1}MB; 定时器 0.5ms; 游戏={2} 提优先级={3}" -f $r.Trimmed, $r.FreedMb, $(if ($g) { $g.ProcessName } else { '无' }), $pri)
    Append-Cli 'TxtLog' ("`r`n 一键提速完成：清理 {0} 个进程，释放 {1} MB；定时器 0.5ms；{2}`r`n" -f
        $r.Trimmed, $r.FreedMb, $(if ($g) { "已把 $($g.ProcessName) 提到 High" } else { '未检测到游戏进程' }))
    Set-Status '提速完成'
}

# =====================================================================  热键
$Script:HotkeyHandlers = @{}
function Register-AllHotkeys {
    $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($win)).Handle
    Unregister-AppHotkeys -Hwnd $hwnd
    $Script:HotkeyHandlers = @{}
    $defs = @(
        @{ Id = 1; Key = $Script:Cfg.Hotkeys.Record;     Act = { Toggle-Recording } },
        @{ Id = 2; Key = $Script:Cfg.Hotkeys.Replay;     Act = {
                $f = Save-ReplayBuffer
                if ($f) { Append-Cli 'TxtRecOut' ("`r`n 回放已保存：{0}`r`n" -f $f); Set-Status '回放已保存' }
                else { Set-Status '没有可保存的回放（需先开启回放缓冲）' }
            } },
        @{ Id = 3; Key = $Script:Cfg.Hotkeys.Overlay;    Act = { Toggle-Overlay } },
        @{ Id = 4; Key = $Script:Cfg.Hotkeys.Screenshot; Act = { Take-Shot } },
        @{ Id = 5; Key = $Script:Cfg.Hotkeys.Boost;      Act = { Do-Boost } }
    )
    $results = @()
    foreach ($d in $defs) {
        $ok = Register-AppHotkey -Hwnd $hwnd -Id $d.Id -KeyName $d.Key -Action $d.Act
        $results += ("{0}:{1}" -f $d.Key, $(if ($ok) { 'OK' } else { '失败' }))
    }
    try {
        $src = [System.Windows.Interop.HwndSource]::FromHwnd($hwnd)
        if (-not $Script:HookAdded) {
            $src.AddHook([System.Windows.Interop.HwndSourceHook] {
                param($h, $msg, $wParam, $lParam)
                if ($msg -eq 0x0312) {
                    $id = [int]$wParam
                    if ($Script:HotkeyHandlers.ContainsKey($id)) {
                        try { & $Script:HotkeyHandlers[$id] } catch { Write-AppLog "热键处理异常: $($_.Exception.Message)" 'ERROR' }
                    }
                    return [IntPtr]::Zero
                }
                return [IntPtr]::Zero
            })
            $Script:HookAdded = $true
        }
    } catch { Write-AppLog "注册热键钩子失败: $($_.Exception.Message)" 'WARN' }
    foreach ($d in $defs) { $Script:HotkeyHandlers[$d.Id] = $d.Act }
    return ($results -join '  ')
}

# =====================================================================  事件绑定
# 仪表盘
(N 'BtnBoost').Add_Click({ Do-Boost })
(N 'BtnRecDash').Add_Click({ Toggle-Recording })
(N 'BtnOverlay').Add_Click({ Toggle-Overlay })
(N 'BtnTrim').Add_Click({
    $r = Invoke-MemoryTrim
    Append-Cli 'TxtLog' ("`r`n 内存整理：{0} 个进程，释放 {1} MB`r`n" -f $r.Trimmed, $r.FreedMb)
    Set-Status "释放 $($r.FreedMb) MB"
})
(N 'BtnShot').Add_Click({ Take-Shot })

# 网络页
(N 'BtnNetReport').Add_Click({
    Sync-RecCfg
    (N 'TxtNetOut').Clear()
    Start-CliJob -ScriptPath (Join-Path $Script:RootDir 'GameBoost.ps1') -Arguments '-Action report -NoPause' -Box 'TxtNetOut' -Label '网络体检'
})
(N 'BtnDns').Add_Click({
    (N 'TxtNetOut').Clear()
    Start-CliJob -ScriptPath (Join-Path $Script:RootDir 'GameBoost.ps1') -Arguments '-Action dns -NoPause' -Box 'TxtNetOut' -Label 'DNS 测速'
})
(N 'BtnNetBoost').Add_Click({
    if (-not $Script:IsAdmin) { Append-Cli 'TxtNetOut' "`r`n[!] 网络优化需要管理员权限，先点左侧「以管理员身份重启」。`r`n"; return }
    Start-CliJob -ScriptPath (Join-Path $Script:RootDir 'GameBoost.ps1') -Arguments '-Action boost -NoPause' -Box 'TxtNetOut' -Label '一键网络优化'
})
(N 'BtnNetStatus').Add_Click({
    Start-CliJob -ScriptPath (Join-Path $Script:RootDir 'GameBoost.ps1') -Arguments '-Action status -NoPause' -Box 'TxtNetOut' -Label '当前状态'
})
(N 'BtnNetClear').Add_Click({ (N 'TxtNetOut').Clear() })

# 帧数页
(N 'BtnFpsProfile').Add_Click({
    (N 'TxtFpsOut').Clear()
    (N 'TxtVerdict').Text = '正在读取硬件与设置...'
    Start-CliJob -ScriptPath (Join-Path $Script:RootDir 'FpsBoost.ps1') -Arguments '-Action profile -NoPause' -Box 'TxtFpsOut' -Label '帧数体检'
})
(N 'BtnFpsDiag').Add_Click({
    (N 'BtnFpsDiag').IsEnabled = $false
    Set-Status '正在采样 GPU/CPU（约 8 秒）...'
    Update-Ui
    $g = Get-GameProcess
    if (-not $g) {
        (N 'TxtVerdict').Text = '没检测到游戏窗口，先把游戏打开（窗口化/无边框也可以）再诊断。'
        (N 'BtnFpsDiag').IsEnabled = $true
        return
    }
    Start-Sleep -Milliseconds 300
    $samples = @()
    $gpu = $null
    $t0 = $g.TotalProcessorTime
    $sw = [Diagnostics.Stopwatch]::StartNew()
    for ($i = 0; $i -lt 8; $i++) {
        try {
            $c = Get-Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction Stop
            $tot = 0.0
            foreach ($cs in $c.CounterSamples) {
                if ($cs.InstanceName -match ("pid_{0}_" -f $g.Id) -and $cs.InstanceName -match 'engtype_3d') { $tot += $cs.CookedValue }
            }
            $samples += $tot
            $gpu = [math]::Round((($samples | Measure-Object -Average).Average), 0)
        } catch {}
        Start-Sleep -Milliseconds 500
    }
    $g.Refresh()
    $cpuPct = [math]::Round((($g.TotalProcessorTime - $t0).TotalMilliseconds / $sw.ElapsedMilliseconds) / [Environment]::ProcessorCount * 100, 0)
    $sysCpu = $Script:StatsTable.Cpu
    $verdict = ''
    if ($null -eq $gpu) {
        $verdict = "读不到 GPU 计数器；整机 CPU $sysCpu%。CPU 长期 85% 以上基本就是 CPU 瓶颈。"
    } elseif ($gpu -ge 90) {
        $verdict = "GPU 占用 $gpu%：显卡吃满了。提帧只能靠降画质/降分辨率/开 FSR，系统层优化空间已用尽。"
    } elseif ($gpu -lt 65 -and $cpuPct -ge 45) {
        $verdict = "GPU 只有 $gpu%，游戏进程 CPU $cpuPct%：CPU 瓶颈。关后台、绑物理核、关 VBS，游戏内降阴影/绘制距离/粒子。"
    } elseif ($gpu -lt 65) {
        $verdict = "GPU $gpu%、进程 CPU $cpuPct%：两头都不忙，帧数多半被限制（垂直同步/限帧/窗口合成）。检查游戏内 V-Sync 与限帧设置。"
    } else {
        $verdict = "GPU $gpu%、CPU $cpuPct%：混合瓶颈，先做系统层优化再调画质。"
    }
    (N 'TxtVerdict').Text = "【$($g.ProcessName)】$verdict"
    Append-Cli 'TxtFpsOut' ("`r`n 诊断：GPU {0}%  进程CPU {1}%  整机CPU {2}%  可用内存 {3}MB`r`n   {4}`r`n" -f
        $(if ($null -ne $gpu) { $gpu } else { '?' }), $cpuPct, $sysCpu, $Script:StatsTable.RamFree, $verdict)
    (N 'BtnFpsDiag').IsEnabled = $true
    Set-Status '诊断完成'
})
(N 'BtnFpsApply').Add_Click({
    if (-not $Script:IsAdmin) { Append-Cli 'TxtFpsOut' "`r`n[!] 帧数优化需要管理员权限，先点左侧「以管理员身份重启」。`r`n"; return }
    $a = '-Action apply -Silent -NoPause'
    if ((N 'ChkVbs').IsChecked) { $a += ' -Vbs' }
    if ((N 'ChkTick').IsChecked) { $a += ' -Tick' }
    if ((N 'ChkMinCpu').IsChecked) { $a += ' -MinCpu' }
    Start-CliJob -ScriptPath (Join-Path $Script:RootDir 'FpsBoost.ps1') -Arguments $a -Box 'TxtFpsOut' -Label '一键帧数优化'
})
(N 'BtnFpsMem').Add_Click({
    $r = Invoke-MemoryTrim
    Append-Cli 'TxtFpsOut' ("`r`n 内存整理：{0} 个进程，释放 {1} MB`r`n" -f $r.Trimmed, $r.FreedMb)
    Set-Status "释放 $($r.FreedMb) MB"
})
(N 'BtnTimer').Add_Click({
    if (Set-TimerPrecision -Enable $true) {
        Append-Cli 'TxtFpsOut' "`r`n 定时器精度已提到 0.5ms（本应用运行期间持续生效）`r`n"
        Set-Status '定时器 0.5ms'
    } else { Set-Status '定时器设置失败' }
})
(N 'BtnGameCfg').Add_Click({
    $g = Get-GameProcess
    if (-not $g) { Append-Cli 'TxtFpsOut' "`r`n[!] 没检测到游戏窗口。先开游戏，再点这里。`r`n"; return }
    $path = ''
    try { $path = $g.Path } catch {}
    if (-not $path) { Append-Cli 'TxtFpsOut' "`r`n[!] 读不到游戏 exe 路径（可能权限不足）`r`n"; return }
    $a = ('-Action gamecfg -Exe "{0}" -NoPause' -f $path)
    Start-CliJob -ScriptPath (Join-Path $Script:RootDir 'FpsBoost.ps1') -Arguments $a -Box 'TxtFpsOut' -Label '写入游戏图形配置'
})
(N 'BtnFpsClear').Add_Click({ (N 'TxtFpsOut').Clear() })

# 录屏页
(N 'BtnRec').Add_Click({ Toggle-Recording })
(N 'BtnShot2').Add_Click({ Take-Shot })
(N 'BtnOpenDir').Add_Click({
    Sync-RecCfg
    if (-not (Test-Path -LiteralPath $Script:Cfg.Recorder.Dir)) { New-Item -ItemType Directory -Path $Script:Cfg.Recorder.Dir -Force | Out-Null }
    Start-Process explorer.exe $Script:Cfg.Recorder.Dir
})
(N 'BtnSaveReplay').Add_Click({
    $f = Save-ReplayBuffer
    if ($f) { Append-Cli 'TxtRecOut' ("`r`n 回放已保存：{0}`r`n" -f $f) } else { Append-Cli 'TxtRecOut' "`r`n[!] 没有回放数据（先勾选"开启回放缓冲"）`r`n" }
})
(N 'ChkReplay').Add_Click({
    Sync-RecCfg
    if ((N 'ChkReplay').IsChecked) {
        if (-not $Script:FfInfo) { Append-Cli 'TxtRecOut' "`r`n[!] 需要先安装录屏组件`r`n"; return }
        $ok = Start-ReplayBuffer -Cfg $Script:Cfg.Recorder -Info $Script:FfInfo
        Append-Cli 'TxtRecOut' $(if ($ok) { "`r`n● 回放缓冲已开启（每 $($Script:Cfg.Recorder.Replay.Seconds) 秒滚动，F9 保存刚才一段）`r`n" } else { "`r`n[×] 回放缓冲启动失败`r`n" })
    } else {
        Stop-ReplayBuffer
        Append-Cli 'TxtRecOut' "`r`n 回放缓冲已关闭`r`n"
    }
})
(N 'BtnGetFfmpeg').Add_Click({
    if ($Script:FfInfo) {
        Append-Cli 'TxtRecOut' ("`r`n录屏组件已就绪：{0}`r`n" -f $Script:FfInfo.Version)
        return
    }
    (N 'BtnGetFfmpeg').IsEnabled = $false
    Append-Cli 'TxtRecOut' "`r`n开始下载 ffmpeg（国内镜像，约 80MB）...`r`n"
    Set-Status '正在下载录屏组件...'
    Update-Ui
    try {
        $progress = {
            param($mb)
            if ($mb -ge 0) {
                $Script:DownloadMb = $mb
                Set-Status "正在下载录屏组件：$mb MB"
            }
        }
        $path = Install-Ffmpeg -OnProgress $progress
        Append-Cli 'TxtRecOut' ("`r`n 安装完成：{0}`r`n" -f $path)
        $Script:FfInfo = Get-FfmpegInfo
        (N 'TxtFfState').Text = '录屏组件：已就绪'
        (N 'TxtEnv').Text = ("ffmpeg : {0}`r`n可用硬件编码: {1}" -f $Script:FfInfo.Version, (Get-BestEncoder -Info $Script:FfInfo))
        Set-Status '录屏组件安装完成'
    } catch {
        Append-Cli 'TxtRecOut' ("`r`n[×] 安装失败：{0}`r`n" -f $_.Exception.Message)
        Set-Status '安装失败'
    } finally { (N 'BtnGetFfmpeg').IsEnabled = $true }
})
(N 'BtnRecOverhead').Add_Click({
    if (-not $Script:FfInfo) { Append-Cli 'TxtRecOut' "`r`n[!] 先安装录屏组件`r`n"; return }
    Sync-RecCfg
    Set-Status '正在实测录制开销（约 12 秒）...'
    Update-Ui
    $idle = (Get-Counter '\Processor(_Total)\% Processor Time' -SampleInterval 1 -MaxSamples 1).CounterSamples[0].CookedValue
    $ok = Start-Recording -Cfg $Script:Cfg.Recorder -Info $Script:FfInfo
    if (-not $ok) { Append-Cli 'TxtRecOut' "`r`n[×] 无法启动录制`r`n"; return }
    Start-Sleep -Seconds 6
    $during = (Get-Counter '\Processor(_Total)\% Processor Time' -SampleInterval 2 -MaxSamples 1).CounterSamples[0].CookedValue
    $f = Stop-Recording
    $mb = 0
    if ($f -and (Test-Path -LiteralPath $f)) { $mb = [math]::Round((Get-Item -LiteralPath $f).Length / 1MB, 1) }
    Append-Cli 'TxtRecOut' ("`r`n 实测：空闲 {0}%  录制中 {1}%  增加 {2}%`r`n   样例文件 {3} MB，可删除。`r`n" -f
        [int]$idle, [int]$during, [int]($during - $idle), $mb)
    Set-Status ("录制开销约 {0}%" -f [int]($during - $idle))
})
(N 'CmbEncoder').Add_SelectionChanged({ Sync-RecCfg })
(N 'CmbFps').Add_SelectionChanged({ Sync-RecCfg })
(N 'CmbQuality').Add_SelectionChanged({ Sync-RecCfg })
(N 'CmbScale').Add_SelectionChanged({ Sync-RecCfg })
(N 'CmbBitrate').Add_SelectionChanged({ Sync-RecCfg })

# 浮窗页
(N 'BtnOvApply').Add_Click({
    $Script:Cfg.Overlay.Enabled = [bool](N 'ChkOverlayOn').IsChecked
    $Script:Cfg.Overlay.ShowPing = [bool](N 'ChkOvPing').IsChecked
    $Script:Cfg.Overlay.ShowGpu = [bool](N 'ChkOvGpu').IsChecked
    $Script:Cfg.Overlay.ShowCpu = [bool](N 'ChkOvCpu').IsChecked
    $Script:Cfg.Overlay.ShowRam = [bool](N 'ChkOvRam').IsChecked
    $Script:Cfg.Overlay.ShowGame = [bool](N 'ChkOvGame').IsChecked
    $Script:Cfg.Overlay.ShowRec = [bool](N 'ChkOvRec').IsChecked
    $Script:Cfg.Overlay.ClickThrough = [bool](N 'ChkOvClick').IsChecked
    $Script:Cfg.Overlay.Opacity = [double](N 'SldOpacity').Value
    Save-Config $Script:Cfg
    if ($Script:Cfg.Overlay.Enabled) { Show-Overlay } else { Hide-Overlay }
    Apply-OverlayOptions
    Set-Status '浮窗设置已应用'
})
(N 'BtnOvShow').Add_Click({ Show-Overlay })
(N 'BtnOvReset').Add_Click({
    $Script:Cfg.Overlay.X = 24; $Script:Cfg.Overlay.Y = 140
    Save-Config $Script:Cfg
    if ($Script:Overlay) { $Script:Overlay.Left = 24; $Script:Overlay.Top = 140 }
    Set-Status '浮窗位置已重置'
})

# 设置页
(N 'BtnSaveHk').Add_Click({
    $Script:Cfg.Hotkeys.Record = (N 'TxtHkRec').Text.Trim().ToUpper()
    $Script:Cfg.Hotkeys.Replay = (N 'TxtHkReplay').Text.Trim().ToUpper()
    $Script:Cfg.Hotkeys.Overlay = (N 'TxtHkOverlay').Text.Trim().ToUpper()
    $Script:Cfg.Hotkeys.Screenshot = (N 'TxtHkShot').Text.Trim().ToUpper()
    $Script:Cfg.Hotkeys.Boost = (N 'TxtHkBoost').Text.Trim().ToUpper()
    Save-Config $Script:Cfg
    $r = Register-AllHotkeys
    (N 'TxtHkState').Text = "注册结果：$r"
    Set-Status '热键已重新注册'
})
(N 'BtnAutostart').Add_Click({
    try {
        $lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'GameBoost.lnk'
        $sh = New-Object -ComObject WScript.Shell
        $sc = $sh.CreateShortcut($lnk)
        $vbs = Join-Path $Script:AppDir '启动GameBoost.vbs'
        $sc.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
        $sc.Arguments = ('"{0}"' -f $vbs)
        $sc.WorkingDirectory = $Script:AppDir
        if ($ico) { $sc.IconLocation = $ico }
        $sc.Save()
        Set-Status '已加入开机启动'
    } catch { Set-Status "开机启动设置失败：$($_.Exception.Message)" }
})
(N 'BtnNoAutostart').Add_Click({
    $lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'GameBoost.lnk'
    if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force }
    Set-Status '已取消开机启动'
})
(N 'BtnOpenData').Add_Click({ Start-Process explorer.exe $Script:DataDir })
(N 'BtnOpenLog').Add_Click({
    $lf = Join-Path $Script:LogDir 'app.log'
    if (Test-Path -LiteralPath $lf) { Start-Process notepad.exe $lf } else { Set-Status '还没有日志' }
})
(N 'BtnElevate').Add_Click({ Start-ElevatedApp; $win.Close() })
(N 'BtnElevate2').Add_Click({ Start-ElevatedApp; $win.Close() })

# 浮窗按钮
# （在 Show-Overlay 之后绑定，见下）
function Bind-OverlayButtons {
    $ov = $Script:Overlay
    if (-not $ov) { return }
    $ov.FindName('OvBtnRec').Add_Click({ Toggle-Recording })
    $ov.FindName('OvBtnBoost').Add_Click({ Do-Boost })
    $ov.FindName('OvBtnHide').Add_Click({ Hide-Overlay })
}

# 窗口事件
$win.Add_SourceInitialized({
    if ($ico) { try { $win.Icon = New-Object System.Windows.Media.Imaging.BitmapImage (New-Object Uri $ico) } catch {} }
    $r = Register-AllHotkeys
    Write-AppLog "应用启动，热键：$r"
    try { [void](Set-TimerPrecision -Enable $true) } catch {}
})
$win.Add_Loaded({
    Set-Page -Key 'Dash'
    if ($Script:Cfg.Overlay.Enabled) { Show-Overlay }
    Setup-Tray
    Start-StatsSampler -PingTarget $Script:Cfg.Net.PingTarget
    $Script:UiTimer.Start()
    if ($Minimized) { $win.WindowState = 'Minimized' }
})
$win.Add_Closing({
    try { Stop-StatsSampler } catch {}
    try { if ($Script:RecProcess) { [void](Stop-Recording) } } catch {}
    try { Stop-ReplayBuffer } catch {}
    try { [void](Set-TimerPrecision -Enable $false) } catch {}
    if ($Script:Overlay) { try { $Script:Overlay.Close() } catch {} }
    if ($Script:Tray) { try { $Script:Tray.Visible = $false; $Script:Tray.Dispose() } catch {} }
    Save-Config $Script:Cfg
})

# 托盘
function Setup-Tray {
    try {
        $ni = New-Object System.Windows.Forms.NotifyIcon
        if ($ico) { $ni.Icon = New-Object System.Drawing.Icon($ico) } else { $ni.Icon = [System.Drawing.SystemIcons]::Application }
        $ni.Text = 'GameBoost 游戏助手'
        $ni.Visible = $true
        $menu = New-Object System.Windows.Forms.ContextMenuStrip
        $miShow = $menu.Items.Add('显示主界面')
        $miShow.Add_Click({ $win.Show(); $win.WindowState = 'Normal'; $win.Activate() })
        $miRec = $menu.Items.Add('开始 / 停止录制')
        $miRec.Add_Click({ Toggle-Recording })
        $miOv = $menu.Items.Add('显示 / 隐藏浮窗')
        $miOv.Add_Click({ Toggle-Overlay })
        $miBoost = $menu.Items.Add('一键提速')
        $miBoost.Add_Click({ Do-Boost })
        [void]$menu.Items.Add('-')
        $miExit = $menu.Items.Add('退出')
        $miExit.Add_Click({ $win.Close() })
        $ni.ContextMenuStrip = $menu
        $ni.Add_DoubleClick({ $win.Show(); $win.WindowState = 'Normal'; $win.Activate() })
        $Script:Tray = $ni
    } catch { Write-AppLog "托盘创建失败: $($_.Exception.Message)" 'WARN' }
}

# 启动
if ($SnapshotOverlay) {
    $ovs = [System.Windows.Markup.XamlReader]::Parse($xamlOverlay)
    $ovs.Left = -4000; $ovs.Top = -4000; $ovs.ShowInTaskbar = $false
    $ovs.Show()
    $ovs.UpdateLayout()
    $rt = $ovs.Content
    $ow = [int][math]::Ceiling($rt.ActualWidth); $oh = [int][math]::Ceiling($rt.ActualHeight)
    if ($ow -le 0) { $ow = 220 }
    if ($oh -le 0) { $oh = 190 }
    $rtb2 = New-Object System.Windows.Media.Imaging.RenderTargetBitmap $ow, $oh, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb2.Render($rt)
    $enc2 = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc2.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb2))
    $fs2 = [System.IO.File]::Create($SnapshotOverlay)
    $enc2.Save($fs2)
    $fs2.Close()
    Write-Host "overlay snapshot saved: $SnapshotOverlay ($ow x $oh)"
    return
}
if ($Snapshot) {
    # 渲染快照（无需真实桌面，用于自检/文档）
    Set-Page -Key $SnapshotPage
    $w = [double]$win.Width; $h = [double]$win.Height
    $root = $win.Content
    $root.Measure((New-Object System.Windows.Size $w, $h))
    $root.Arrange((New-Object System.Windows.Rect 0, 0, $w, $h))
    $root.UpdateLayout()
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap ([int]$w), ([int]$h), 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($root)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $fs = [System.IO.File]::Create($Snapshot)
    $enc.Save($fs)
    $fs.Close()
    Write-Host "snapshot saved: $Snapshot"
    return
}
[void]$win.ShowDialog()
