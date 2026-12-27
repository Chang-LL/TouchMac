# TouchMac

[![CI](https://github.com/Chang-LL/TouchMac/actions/workflows/ci.yml/badge.svg)](https://github.com/Chang-LL/TouchMac/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/Chang-LL/TouchMac?label=Release)](https://github.com/Chang-LL/TouchMac/releases)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)](https://www.apple.com/macos/)
[![Swift 5.10+](https://img.shields.io/badge/Swift-5.10%2B-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![License: MIT](https://img.shields.io/badge/License-MIT-38bdf8.svg)](./LICENSE)

低延迟、纯局域网直连的 **iPad 触控远程控制 Mac** 工具——零第三方依赖、免 iOS 证书签名，专为《杀戮尖塔》等 PC 卡牌/策略/回合制游戏与桌面控制提供接近 RDP 的清晰画质与直觉触控手感。

> **Local-first & Zero Cloud**: All screen frames, system audio, and touch input stay strictly inside your local Wi-Fi network.

---

## 核心特性

- **零安装 / 免 7 天重签**：Mac 原生 Swift 服务端内置单端口 HTTP + WebSocket 服务，iPad 使用 Safari 扫码即连，添加到主屏幕即可全屏无边框运行（PWA）。
- **整屏 / 单窗口捕获 + 系统音频**：基于 macOS 原生 `ScreenCaptureKit`，支持整屏或单独捕获某个游戏/应用窗口，并实时同步 Mac 游戏音效。
- **双视频传输引擎（一键切换）**：
  - **锐利直出模式（Sharp JPEG，默认推荐）**：局域网高清帧直出 Canvas，无浏览器视频缓冲延迟（约 20~40ms），卡牌与界面小字锐利清晰，静止画面自动降帧省电。
  - **H.264 硬件流模式（fMP4）**：Apple Silicon `VideoToolbox` 硬件编码 + Safari `ManagedMediaSource` 硬件解码，动画更流畅、带宽更低，并直接复用于未来原生 iPadOS 客户端。
- **为纯手指触控优化的鼠标映射**：直点坐标映射、零延迟顺滑拖拽、双指轻点右键取消、双指滚轮，以及一键切换的「悬停查看模式」解决纯触屏无法 hover 看提示的痛点。
- **完整三层键盘支持**：
  - 点击右下角 `⌨️` 直接唤起 **iPad 原生虚拟键盘**（中英文拼音/手写通过 Unicode 直注上屏，不跟 Mac 输入法打架），键盘上方自动贴合 `⌘/⌃/⌥/⇧/Esc/Tab/方向键` 辅助组合键栏；
  - 支持**外接实体键盘（妙控键盘 / 蓝牙键盘）自动直通**与失焦防卡键；
  - 内置可自定义的**左下角游戏快捷按键条**（如 `E, M, D, S, Space, 1~5`），平时隐藏、按需展开。
- **独立音频体验**：基于 `ScreenCaptureKit` 硬件前置抓音，支持**连接时自动静音 Mac 扬声器（断开后自动恢复）**，只在 iPad 端播放游戏声音无回声。
- **Mac 端确认授权与设备信任**：新设备首次连接时 Mac 自动弹出置顶确认窗口（显示设备名、局域网 IP 和 4 位核对码），未批准前不传任何画面/音频且拒绝一切键鼠输入；支持「始终允许（记住设备）」「仅本次允许」「拒绝」及随时一键撤销信任。
- **零第三方 Swift 依赖**：纯 Apple 原生框架（`ScreenCaptureKit`、`VideoToolbox`、`Network.framework`、`CoreAudio`、`CoreImage`、`CoreGraphics`、`SwiftUI`）。

---

## 仓库结构

```text
TouchMac/
├── mac/          # macOS 原生 Swift 服务端与菜单栏应用（TouchMacCore + TouchMacApp）
├── pwa/          # iPad Safari 全屏 PWA 前端（HTML/CSS/JS，零构建步骤）
├── ios/          # （规划中）原生 iPadOS SwiftUI 客户端预留目录
├── docs/         # 通信协议规范（docs/protocol.md）
├── .github/      # GitHub Actions CI 工作流
├── LICENSE       # MIT 开源协议
└── SECURITY.md   # 局域网安全边界与权限说明
```

---

## 环境要求

- **Mac（被控端）**：macOS 14.0+（推荐 Apple Silicon），Swift 5.10+ / Xcode 15+
- **iPad（控制端）**：iPadOS Safari（支持全屏 PWA；H.264 模式建议 iPadOS 17+）
- **网络**：同一局域网（推荐 5GHz Wi-Fi）

---

## 快速开始

### 方式一：直接下载预编译安装包（GitHub Releases）

前往 [Releases 页面](https://github.com/Chang-LL/TouchMac/releases) 下载最新的 `TouchMac-v*-macos-arm64.dmg`（或 `.zip`），拖入「应用程序」文件夹即可。

> 首次打开如遇 macOS 常规未签名提示，可在终端执行一次 `xattr -cr /Applications/TouchMac.app` 后再双击打开。

### 方式二：从源码一键打包并启动

```bash
git clone https://github.com/Chang-LL/TouchMac.git
cd TouchMac
./mac/run-app.sh
```

该脚本会自动打包并启动标准的 `dist/TouchMac.app`（带应用图标、`Info.plist` 和 Bundle ID，macOS 系统权限弹窗与「屏幕录制 / 辅助功能」列表识别最稳定）。

> **免反复重新授权技巧**：在本机「钥匙串访问 → 证书助理 → 创建证书」建一张名为 `TouchMac Local Signing` 的自签名「代码签名」根证书并设为「始终信任」，`package-app.sh` / `run-app.sh` 会自动使用它签名，之后重新编译不再丢失系统权限（也可通过 `TOUCHMAC_CODESIGN_IDENTITY` 指定其他证书）。

> 也可以用于开发调试：`cd mac && swift run TouchMacApp`（注意通过终端运行时，部分系统权限可能归属到你的终端应用）。

### 2. 授予系统权限（首次运行）

点击菜单栏 **TouchMac** 图标，按提示在「**系统设置 → 隐私与安全性**」中授权：
1. **屏幕录制（Screen Recording）**：用于捕获显示器/游戏窗口画面及系统音频。
2. **辅助功能（Accessibility）**：用于将 iPad 触控手势注入为 Mac 鼠标和键盘事件。

*(注：若在终端通过 `swift run` 运行，授权后重启一次进程即可生效。)*

### 3. 在 iPad 上连接

1. 用 iPad 相机扫描菜单栏弹窗中的**二维码**，或在 Safari 打开显示的局域网地址（如 `http://192.168.x.x:8765`）。
2. 点击页面上的「**开始连接**」（同时解锁 Safari 音频播放）。
3. 推荐点击 Safari 分享按钮 → **添加到主屏幕**，后续即可像原生 App 一样全屏进入。

---

## 触控手势对照

| 手势 | 映射行为 | 典型用途 |
| --- | --- | --- |
| **单指轻点** | 鼠标左键点击 | 选牌、点地图节点、点击按钮 |
| **单指按住拖动** | 鼠标左键按住拖拽 | 直接把卡牌拖到目标身上打出 |
| **双指轻点** | 鼠标右键点击 | 瞬间取消选牌 / 打开右键菜单 |
| **双指上下滑动** | 鼠标滚轮 | 滚动地图、牌组、网页 |
| **悬停查看模式** | 仅移动鼠标不点击 | 查看怪物意图、遗物、药水、卡牌详情防误触 |
| **侧边栏切换** | 左上角按钮 / 快捷键 `[` | 随时展开或收起控制面板（状态自动记忆） |

---

## 开发与测试

```bash
# 运行 Swift 单元测试与构建
cd mac
swift test
swift build

# 检查 PWA 脚本语法
node --check ../pwa/app.js
```

详见 [CONTRIBUTING.md](./CONTRIBUTING.md) 与 [docs/protocol.md](./docs/protocol.md)。

---

## 路线图（Roadmap）

- [x] **v1（方案 A）**：Mac 原生 Swift 服务端 + iPad Safari 全屏 PWA（双视频模式、音频同步、纯触屏手势）
- [ ] **v1.x**：接入外接键盘 / 蓝牙鼠标 / 妙控键盘完整支持、可选 PIN 码局域网配对
- [ ] **v2（方案 B）**：`ios/` 原生 iPadOS SwiftUI 客户端（原生硬件解码、更低延迟、120Hz ProMotion、Apple Pencil）

---

## 安全提示

TouchMac 仅面向**受信任的局域网环境**设计，默认不开启公网鉴权与 TLS 加密。**请勿将 `8765` 端口直接暴露到公网**。更多说明见 [SECURITY.md](./SECURITY.md)。

## License

[MIT](./LICENSE)
