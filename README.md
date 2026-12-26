# Orca Watch（纯原生 SwiftUI · iPhone 伴侣 + Apple Watch App）

无需在 Mac 上安装任何额外 Bridge 或插件，通过 **Orca 原生 Mobile E2EE v2（X25519 + HSalsa20 + HKDF-SHA256 + AES-256-GCM）** 协议在 **iPhone + Apple Watch 端纯闭环** 运行，支持 **免费个人 Apple ID** 编译安装到真机（专为 GPS 版 Apple Watch 优化，手表端零网络代码，全走原生 `WatchConnectivity`）。

---

## 架构概览

```text
[Mac 端原本运行的 Orca Desktop]      ← 零额外安装，使用原生 Settings → Mobile 二维码
              ▲
              │  Orca 原生 E2EE v2 WebSocket RPC（LAN / Tailscale 直连）
              ▼
[OrcaCompanion (iOS 17+)]            ← 免费个人 Apple ID 可装，无付费权限
  • 扫描原生二维码 / 粘贴 orca://pair 链接
  • 凭据存 Keychain (AFTER_FIRST_UNLOCK)，锁屏也能被手表唤醒代查
  • 聚合 Agent、工作区、Bots 与账号用量，裁剪为 ≤56KB 有界快照，详情按需拉取
              ▲
              │  Apple 原生 WatchConnectivity (WCSession)
              ▼
[OrcaWatch (watchOS 10+)]            ← 零网络代码，针对 42mm 小屏精调的纯 SwiftUI 界面
  • Agents 页：支持「会话 | 工作区」双视角切换、待处理置顶、工作区下钻与多主机切换
  • Bots 页：独立 Bots 列表（彩色头像/模型/对话数）与 Bot 详情（一键打开 Home 对话、近期活动与历史对话）
  • 详情与交互：精简进展流、双列一键审批/问答（防误触确认）、语音/快捷回复（支持实时插话）、中断运行
  • Usage 页：去重配额环形仪表（5h/周/月 + 3P 子配额芯片 + 重置倒计时）、今日 API 消耗、累计战绩
```

---

## 目录结构

- `Packages/OrcaCore/` — 零第三方依赖纯 Swift Package（iOS / watchOS / macOS 共享）
  - `Crypto/`：`HSalsa20`（匹配 `nacl.box.before`）、`CanonicalJSON`（匹配 `payloadFingerprint`）、`OrcaE2EEv2Session`（完整 E2EE v2 握手与 AES-256-GCM 帧加解密）
  - `Pairing/`：`PairingOffer`（`orca://pair?code=...` 解析与主机公钥校验）
  - `RPC/`：`OrcaRPCClient`、`OrcaCompressedFrame`（gzip 解压）、`OrcaMobileService`
  - `Models/` & `WatchSync/`：手表有界快照（≤56KB）与 `WatchConnectivity` 编解码协议
- `Apple/OrcaCompanion/` — iOS 伴侣 App（扫码配对、Keychain 持久化、`WCSession` 网关）
- `Apple/OrcaWatch/` — watchOS 主 App（嵌入 `OrcaCompanion.app/Watch/`）
- `Apple/Config.xcconfig` — 一行修改 Bundle ID 前缀与可选 `DEVELOPMENT_TEAM`
- `scripts/generate_xcodeproj.py` — 可复现重新生成 `Apple/OrcaWatch.xcodeproj`
- `scripts/redeploy.sh` — 免费个人 Apple ID 每 7 天无线一键重签续期脚本

---

## 使用免费个人 Apple ID 安装到 iPhone + Apple Watch 真机

### 前置准备
1. **iPhone 与 Apple Watch 开启开发者模式**：
   - iPhone：「设置 → 隐私与安全性 → 开发者模式」开启并重启；
   - Apple Watch：「设置 → 隐私与安全性 → 开发者模式」开启并重启。
2. **确认 Xcode 平台组件**：
   - 若 Xcode 提示未安装 watchOS 平台组件，可在 **Xcode → Settings → Components**（或命令行 `xcodebuild -downloadPlatform watchOS`）下载安装。
   - 若你的 Apple Watch Series 12 / iPhone 系统为 **watchOS 27 / iOS 27**，请确保 Xcode 也同步升级至支持对应系统版本的版本。

### 首次安装步骤
1. 打开工程：
   ```bash
   open Apple/OrcaWatch.xcodeproj
   ```
2. （可选）在 `Apple/Config.xcconfig` 中把 `ORCA_BUNDLE_PREFIX` 改成你自己的唯一前缀（如 `com.yourname.orcawatch`），避免免费账号 Bundle ID 冲突。
3. 在 Xcode 左侧点击顶层 `OrcaWatch` 项目，分别选中 **`OrcaCompanion`** 和 **`OrcaWatch`** 两个 Target → **Signing & Capabilities** → **Team** 选择你的免费个人 Apple ID（Personal Team）。
4. 顶部设备栏选择你的真机 iPhone，Scheme 选 **`OrcaCompanion`**，按 **`Cmd + R`** 编译安装（会自动连同内嵌的 `OrcaWatch` 一起装到你的 Apple Watch）。
5. 首次打开 App 若提示「未受信任的开发者」，在 iPhone「设置 → 通用 → VPN 与设备管理」中信任你的个人 Apple ID。

### 绑定 Mac 端 Orca（仅需一次，不影响官方 Orca App）
1. 在 Mac 上打开 Orca Desktop → **Settings → Mobile**（或在终端执行 `orca pair --mobile`）。
2. 在 iPhone 上打开刚装好的 **Orca Watch** 伴侣 App → 点击右上角扫码图标 → 扫描二维码（或切换「粘贴链接」）。
3. 配对成功后会自动把最新 Agent 与用量同步到 Apple Watch，之后平时手机放兜里，直接抬腕打开手表上的 **Orca** 即可。

### 7 天无线续期（免费账号专用）
在 `Apple/Config.xcconfig` 中填好你的 `DEVELOPMENT_TEAM` 后，每 7 天在同 Wi-Fi 下执行一次即可几秒完成无线重签续期：
```bash
./scripts/redeploy.sh
```

---

## 本地测试与验证

运行纯 Swift 单元测试（覆盖 NaCl HSalsa20 测试向量、E2EE v2 双向握手加解密、防重放、CanonicalJSON 指纹、配对链接解析、56KB 有界快照裁剪）：
```bash
swift test --package-path Packages/OrcaCore
```
