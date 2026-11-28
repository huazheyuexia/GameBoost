# GameBoost · 游戏网络与体验优化助手

> 一个纯 PowerShell + WPF 的 Windows 游戏工具箱：**网络延迟治理 · 帧数优化 · 低开销录屏 · 游戏浮窗**。
> 免安装、无第三方运行时、所有改动可一键回滚。

![platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-22d3c4)
![powershell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE)
![license](https://img.shields.io/badge/license-MIT-green)
![version](https://img.shields.io/badge/version-1.2.0-22d3c4)

---

## 截图

| 主界面（实时监控 + 一键提速） | 游戏浮窗（不抢焦点） |
|---|---|
| ![dashboard](app/docs/app-dashboard.png) | ![overlay](app/docs/app-overlay.png) |

---

## 亮点

- **真·桌面应用**：WPF 主窗口 + 托盘常驻 + 全局热键，不是一堆命令行脚本拼起来的外壳。
- **游戏浮窗不抢焦点**：`WS_EX_NOACTIVATE` 让点击浮窗不会把游戏切到后台；支持鼠标穿透、任意拖拽、录制计时。
- **低开销录屏**：优先硬件编码（Intel QSV / NVENC / AMF），ffmpeg 进程自动降到 `BelowNormal`，界面里能**实测录制开销**；支持回放缓冲（按 F9 保存刚才一段）。
- **网络优化有据可依**：内置体检评分（网关 / 公网 / 游戏服务器三段延迟、抖动、丢包、路径 MTU）+ DNS 实测择优，不是拍脑袋写死 8.8.8.8。
- **帧数优化分层**：硬件与设置体检 → 现场瓶颈诊断（GPU 3D 占用 vs 进程 CPU）→ 按需套用，并明确告诉你"这台机器该降画质还是该关后台"。
- **全量可回滚**：注册表导出 `.reg` 备份 + 状态 JSON，DNS/电源/MTU/启动项/服务都能还原。

---

## 快速开始

### 1. 下载

```powershell
git clone https://github.com/huazheyuexia/GameBoost.git
cd GameBoost
```

### 2. 一键安装（推荐）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

安装脚本会：下载录屏组件 ffmpeg（国内镜像，约 80MB，几秒）→ 校验版本 → 创建桌面快捷方式「游戏助手 GameBoost」。

> 不想联网下载 ffmpeg？应用内点「检测/安装录屏组件」同样会拉取；只要网络与帧数功能则完全不需要 ffmpeg。

### 3. 打开

双击桌面**「游戏助手 GameBoost」**（或 `app\启动GameBoost.vbs`）。

- 普通权限：仪表盘、浮窗、录屏、内存整理、定时器、瓶颈诊断
- 点左下角**「以管理员身份重启」**后才能做系统级优化（网络协议栈、网卡、VBS、服务、启动项）

### 4. 命令行版（可选）

```powershell
.\启动游戏助手.bat        # 网络优化菜单（1 一键优化 / 2 体检 / 3 DNS / 5 延迟监控 / 8 MTU）
.\启动帧数优化.bat        # 帧数菜单（3 一键帧数优化 / 4 定时器守护 / 6 内存整理）
.\启动单个游戏加速.bat     # 把游戏 exe 拖上去：绑物理核 + 清后台 + 写图形配置 + 定时器 0.5ms
```

---

## 全局热键

| 热键 | 动作 |
|---|---|
| `F8` | 开始 / 停止录制 |
| `F9` | 保存回放（合成刚才一段 mp4） |
| `F10` | 显示 / 隐藏浮窗 |
| `F11` | 截图（PNG） |
| `F7` | 一键提速：清内存 + 定时器 0.5ms + 游戏进程提到 High |

热键在「设置」页可改（F1–F24 或字母），被占用时会提示注册失败。

---

## 优化了什么

### 网络（`netsh int tcp` + 网卡）

| 项目 | 值 | 作用 |
|---|---|---|
| Nagle 算法 | `TcpAckFrequency=1` `TCPNoDelay=1` | 小包立即发送，动作类游戏输入延迟下降 |
| 接收窗口自动调优 | normal | 高带宽下吞吐不掉底 |
| RSS 多核收包 | enabled | 单核不再成瓶颈 |
| ECN | disabled | 规避老光猫/路由对 ECN 标记的丢包 |
| 初始 RTO / non-SACK 弹性 | 2000ms / disabled | 弱网丢包后恢复更快 |
| 拥塞控制 | C-TCP | 增窗更平滑，抖动更小 |
| QoS 预留带宽 | 0 | 不再给系统留 20% |
| 网卡 | 关节能 / 关中断裁决 / 关 EEE·绿色以太网·流控 | 降低输入延迟、防掉电重连 |
| MTU | DF 位 ICMP 自动探测（PPPoE 常见 1492） | 减少分片与重传 |
| DNS | 14 个公共 DNS × 5 个游戏域名实测择优 | 解析更快、劫持更少 |

### 帧数

- `PowerThrottlingOff=1`：进程不再被系统按"省电"降频（移动端 CPU 收益明显）
- `HwSchMode=2`：硬件加速 GPU 计划，降渲染排队延迟（需重启）
- Win11 窗口化游戏优化 + VRR 优化：窗口/无边框也能走独立翻转
- `NetworkThrottlingIndex=0xFFFFFFFF`、`SystemResponsiveness=0`、Games 任务模板 GPU 优先级 8
- `Win32PrioritySeparation=38`：前台时间片更长更稳
- 关 Game DVR 后台录制、强制游戏模式、独占全屏优化、关鼠标指针加速
- **系统定时器 0.5ms**（守护模式，进程退出自动还原）：改善 1% Low 帧时间抖动
- 可选：关 VBS / 内存完整性（2 核机器实测 5~10% 帧数，需重启，可还原）
- 可选：关内核动态节拍 `disabledynamictick`（调度更准，待机功耗略升）
- 内存整理：清后台进程闲置工作集（核显机器实测可释放 1~2 GB）

### 录屏

- 编码器择优：`h264_qsv` → `h264_nvenc` → `h264_amf` → `libx264`
- 抓屏：优先 `ddagrab`（DXGI 桌面复制，GPU 侧抓取），不可用则 `gdigrab`；失败自动降级重试
- 录制进程 `BelowNormal`，游戏永远优先
- 帧率 / 缩放 / 质量 / 码率可调；回放缓冲按 1/4 窗口滚动、只保留 4 段
- 系统声音需虚拟声卡（VB-Audio / Stereo Mix），检测不到则只录画面且不报错

---

## 目录结构

```
GameBoost/
├─ install.ps1              一键安装：拉 ffmpeg + 建桌面快捷方式
├─ app/
│  ├─ 启动GameBoost.vbs     ← 双击打开应用（静默，无黑框）
│  ├─ GameBoostApp.ps1      WPF 界面：主窗口 / 浮窗 / 录屏 / 热键 / 托盘
│  ├─ Core.ps1              内核：配置 / 日志 / 图标 / 无焦点窗口 / 采样 / ffmpeg / 录屏
│  ├─ app.ico
│  ├─ docs/                 界面截图
│  └─ tools/                ffmpeg.exe 放这里（install.ps1 自动下载）
├─ GameBoost.ps1            网络与体验优化内核（CLI）
├─ FpsBoost.ps1             帧数优化内核（CLI，支持 -Silent 供 GUI 调用）
├─ Boost-Game.ps1           单游戏启动器（-Affinity -Clean -Fps -Keep）
├─ 启动游戏助手.bat / 启动帧数优化.bat / 启动单个游戏加速.bat
└─ README.md · LICENSE · .gitignore
```

数据与日志：`%LOCALAPPDATA%\GameBoost\`（`app-config.json` / `logs\app.log` / `replay\` / `backup\`）

---

## 命令行参数

```powershell
GameBoost.ps1 -Action status                 # 当前配置状态
GameBoost.ps1 -Action report -Target 1.2.3.4 # 网络体检（含游戏服务器）
GameBoost.ps1 -Action dns                    # DNS 实测
GameBoost.ps1 -Action mtu                    # MTU 自适应
GameBoost.ps1 -Action boost                  # 一键网络优化（需管理员）
GameBoost.ps1 -Action monitor -Target "1.2.3.4,game.example.com"
GameBoost.ps1 -Action restore                # 还原网络改动
GameBoost.ps1 -Action selftest               # 8 项自检

FpsBoost.ps1 -Action profile                 # 硬件与帧数潜力体检
FpsBoost.ps1 -Action diagnose -Proc game     # 瓶颈诊断
FpsBoost.ps1 -Action apply -Silent -Vbs      # 帧数优化（静默，附带关 VBS）
FpsBoost.ps1 -Action timer -Proc game        # 0.5ms 定时器守护
FpsBoost.ps1 -Action gamecfg -Exe "D:\game\game.exe"
FpsBoost.ps1 -Action cleanmem / selftest / restore
```

---

## 兼容性与已知限制

- Windows 10 1809+ / Windows 11；依赖系统自带 .NET Framework 4.8 与 Windows PowerShell 5.1，**免安装运行时**。
- 网络/帧数/服务类优化需要管理员权限；浮窗、录屏、监控不需要。
- **独占全屏**（真 DirectX 全屏）下桌面复制可能抓不到画面，游戏改「无边框窗口 / 窗口化全屏」最稳（这也是降低输入延迟的常规做法）。
- 部分反作弊游戏会拒绝外部修改进程优先级/亲和性，其它功能不受影响。
- 个别老显卡驱动不提供 `GPU Engine` 性能计数器，浮窗的 GPU 数值会显示 `--`。
- 提权后会启动新实例并由它接管浮窗与热键，原普通权限实例自动退出（单实例互斥）。

## 常见问题

**Q：开了加速器还需要这个吗？**
需要。加速器解决公网路由绕路，本工具解决"本机 → 路由器这段 + 系统调度 + 发包延迟"，两者叠加效果最好。

**Q：优化后没变化？**
先看「仪表盘」的 GPU 占用：GPU 长期 90%+ 说明是显卡瓶颈，只能降画质/分辨率；GPU 空闲而 CPU 忙才是系统层能帮上忙的场景。

**Q：会不会影响正常上网？**
全部是 Windows 官方支持参数，方向偏保守（关 ECN/时间戳属于"减少不确定性"）。真出问题：主菜单 `7` 或 `-Action restore` 一键还原。

**Q：为什么仓库里没有 ffmpeg.exe？**
77MB 二进制不适合进 Git。`install.ps1` 会从国内镜像（npmmirror，实测 20MB/s+）下载，失败自动退回官网压缩包；也可以自己把 ffmpeg.exe 放进 `app\tools\`。

## 免责声明

本项目通过公开的 Windows API 与注册表调整系统参数，**所有改动均可回滚**，但仍建议先创建系统还原点。使用本工具造成的任何问题由使用者自行承担。

## 致谢与许可

- [FFmpeg](https://ffmpeg.org/)：录屏编码（按需下载，不随仓库分发）
- [shields.io](https://shields.io/)：徽章
- 本项目基于 [MIT License](LICENSE) 开源
