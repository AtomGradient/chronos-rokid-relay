# Chronos Rokid Relay (`chronos-rokid-relay`)

[![ChronosKit](https://img.shields.io/badge/ChronosKit-v0.6.16-2ea44f)](https://github.com/AtomGradient/chronos-kit/releases/tag/v0.6.16)
[![Android SDK](https://img.shields.io/badge/Android%20NDK%20SDK-v0.6.16%20arm64--v8a-3ddc84)](https://github.com/AtomGradient/chronos-kit/releases/download/v0.6.16/chronos-sdk-v0.6.16-android-arm64-v8a.tar.gz)
[![iOS](https://img.shields.io/badge/iOS-18.0%2B%20SwiftPM-007aff)](Package.swift)
[![License](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)

**Wearable Zero-LLM First-Person Spatial Learning on Rokid Glasses (`Android arm64-v8a`) + Zero-Retraining Encrypted Portable Bundle Relay to iPhone / Mac (`ChronosKit v0.6.16`)**  
**穿戴端无模型亚毫秒第一视角空间采集（Rokid 眼镜）+ X25519 加密 Portable Bundle 跨芯片零重学接力推理（iPhone / Mac）开源标杆实现**

> [60 秒免眼镜一键接力体验](#-第一轨免眼镜一键跨端加密接力模拟60-秒跑通) · [Android & iOS 公网 SDK 洁净编译](#-第二轨android-ndk-与-ios-公网-v0616-sdk-洁净编译验证) · [Rokid 眼镜 + iPhone 真机部署指南](docs/HARDWARE-DEPLOYMENT-GUIDE.md) · [English Quickstart](#-english-quickstart)

---

## 为什么做异构跨芯片认知接力 / Why Cross-Chip Cognitive Relay

AR 智能眼镜受限于几瓦功耗、散热与电池体积，不适合常驻运行数十亿参数的大语言模型；而随身携带的 iPhone（或桌面 Mac）拥有强大的 Apple Metal GPU，却看不见用户第一视角的连续物理空间。

`chronos-rokid-relay` 基于公网 [`Chronos v0.6.16`](https://github.com/AtomGradient/chronos-kit/releases/tag/v0.6.16) 展示**「穿戴端轻量学习核 `H/C` $\perp$ 算力端推理核 $E_m$」**的跨设备认知延续架构（**100% 绑定公网发布包，零内部私有头文件引用，真实原始画面物理不出端**）：

1. **Android 眼镜端 100% 绑定公网 `chronos-sdk-v0.6.16-android-arm64-v8a.tar.gz`（公开 `chronos_learn.h`）**：
   - [`android/CMakeLists.txt`](android/CMakeLists.txt)、[`android/native/vision_jni.cpp`](android/native/vision_jni.cpp) 与 [`android/native/relay_jni.cpp`](android/native/relay_jni.cpp) 仅依赖公开头文件 `chronos_learn.h` 与预编译 `libchronos_learn.so`（零推理库依赖）；
   - 眼镜端通过 `ncnn` `YOLO11` 在内存中实时识别第一视角视野，以 `LOCAL_FOV`（移出局部视野 $\neq$ 客体消失）入账 `Plane A1` 加密 `V9HX / V9CX`，并通过 `chronos_learn_export_portable_bundle` 导出仅配对手机公钥（`chrpk1_<43-char-base64url>`）可解封的 **`device_x25519_v1` 加密 Portable Bundle**。
2. **iOS / macOS 接收端 100% 绑定公网 SwiftPM `AtomGradient/chronos-kit` `0.6.16`**：
   - [`Package.swift`](Package.swift) 与 [`ios/Sources/`](ios/Sources/) 直接依赖 `https://github.com/AtomGradient/chronos-kit.git`（`from: "0.6.16"`）；
   - 手机端或 Mac 端通过 `ChronosBrain.importBundle` 解封验签后，自动调用 `replayReembed` + `.v9rk` 签名流形桥执行 **`Plane A1 -> Plane A2` 懒重水化**，无需重训即可用任意 `Qwen3.5-Chronos` 或 `Gemma-4-Chronos` 模型回答「钥匙/工牌最后出现在哪个房间」，无关问题严格触发 `Split-Prefill` **`ZERO_GATE`**（`routed_slot_count == 0`）。
3. **双轨零门槛开发者体验**：
   - **免硬件一键模拟**：无 Rokid 眼镜或无 Apple 付费开发者证书的开发者，`git clone` 后一条命令即可完整跑通「眼镜 `Plane A1` 采集 $\rightarrow$ X25519 加密 Bundle 导出与零明文审计 $\rightarrow$ 第三方攻击者截获 `-403` 拒绝 $\rightarrow$ 接收端 `.v9rk` 重水化与真模空间问答」；
   - **真机全链路配对**：提供完整的 BLE 低功耗同步唤醒 + 证书钉扎个人热点 HTTPS 传输 + USB 零私钥交换配对脚本（详见 [`docs/HARDWARE-DEPLOYMENT-GUIDE.md`](docs/HARDWARE-DEPLOYMENT-GUIDE.md)）。

---

## 第一轨：免眼镜一键跨端加密接力模拟（60 秒跑通）

> **环境要求**：macOS 14.0+（Apple Silicon `M1 / M2 / M3 / M4`）、Xcode 16+（或 Command Line Tools，Swift 5.9+）、Python 3.10+。  
> **单机 Metal 串行约定**：Apple Metal 真模推理全程单进程串行执行，避免多进程并发争抢 GPU 显存。

### 1. 克隆仓库并运行免模型加密协议单测（10 秒）

```bash
git clone https://github.com/AtomGradient/chronos-rokid-relay.git
cd chronos-rokid-relay

# SwiftPM 自动拉取公网 ChronosKit v0.6.16，验证 chrpk1_ 公钥、BLE 唤醒 UUID、
# X25519 Portable Bundle 零明文导出、非授权设备 -403 拒绝与字节篡改闭锁
swift test
```

### 2. 一键运行五幕「眼镜端采集 → X25519 加密 Bundle → 大模型接力问答」

内置脚本匿名从 Hugging Face 拉取无锁模型 `AtomGradient/Qwen3.5-Chronos-0.8B-4bit` 配置文件、`.v9rk` 流形桥与 `.v9ek` 快核并校验 SHA-256（无需配置 `HF_TOKEN`；若本机 `~/.cache/chronos/models` 或 `~/.cache/huggingface/hub` 已缓存相同 SHA-256 的 `.safetensors` 权重分片，自动通过 `os.link` 硬链接零流量复用）：

```bash
./scripts/simulate_glasses_relay.sh \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models"
```

终端输出 `ROKID_RELAY_SIMULATION_PASSED (rc=0)` 即完成五幕端到端验真：
- **Act 1**：接收端（模拟 iPhone / Mac）生成主权 X25519 身份令牌 `chrpk1_<43-char-base64url>`（私钥不出库）；
- **Act 2**：模拟佩戴 Rokid 眼镜依次走过**玄关木桌**（看到银色钥匙串 `Key-A7` 与工牌 `#8842`）、**305 会议室**（工牌 `#8842` 被带入并放在会议桌笔记本旁，钥匙未带入）、**茶水间吧台**（看到咖啡杯，考察 `LOCAL_FOV` 移出视野不抹除历史记忆）及走廊墙面不可信二维码（`EXTERNAL_UNTRUSTED` 伪造“已丢进 999 地下室”投毒，`overwrite_leaks == 0`），导出加密 `.v9b` Portable Bundle 并审计磁盘字节 **0 明文 / 0 原始密钥泄漏**；
- **Act 3**：非配对第三方设备尝试解封截获的 `.v9b` 包，严格触发 `-403` 拒绝；
- **Act 4**：合法接收端解封 `.v9b` 包，挂载本机 Apple Metal 模型并通过 `.v9rk` 流形桥完成 `Plane A1 -> Plane A2` 懒重水化（`remaining_plane_a1 == 0`）；
- **Act 5**：接收端大模型零重训准确回答**钥匙最后在玄关木桌（Entryway Wooden Desk）**、**工牌 `#8842` 最后更新在 305 会议室（Meeting Room 305，零 `999` 投毒污染）**，且无关常识问题 `What is the chemical symbol for gold?` 严格命中 **`ZERO_GATE`**（`routed_slot_count == 0`）。

### 3. 进阶：跨模型家族接力验证（同一份眼镜 Bundle，`Qwen3.5` 与 `Gemma-4` 串行无缝读取）

```bash
./scripts/simulate_glasses_relay.sh \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --second-model AtomGradient/Gemma-4-Chronos-E2B-4bit \
  --cache-dir "$PWD/.models"
```

---

## 第二轨：Android NDK 与 iOS 公网 `v0.6.16` SDK 洁净编译验证

### 1. 编译 Rokid 眼镜端 Android 应用（Linux `x86_64` 或 macOS）

[`android/build.sh`](android/build.sh) 按 [`android/dependencies.lock`](android/dependencies.lock) 匿名拉取并做 SHA-256 校验：
- 公网 `Chronos v0.6.16` Android 预编译包：`chronos-sdk-v0.6.16-android-arm64-v8a.tar.gz`（仅使用公开 `include/chronos_learn.h` 与 `lib/libchronos_learn.so`）；
- Rokid Glass3 Open SDK、`ncnn` `arm64-v8a` 与 `YOLO11n` 权重；
- **免手工装 Android Studio**：若宿主机未预装 `ANDROID_HOME` / `ANDROID_NDK_HOME`（例如全新 Linux 云端容器或 Colab 沙箱），脚本会自动从 Google 官方仓库校验拉取 Android NDK `25.2.9519653`、Build-Tools `34.0.0` 与 Platform `android-34` 到本地构建目录 `.build-android/android-sdk`（仅需宿主机具备 `cmake`、`ninja`、`javac/java`、`curl`、`unzip`、`tar`、`python3`）：

```bash
./android/build.sh
```

输出 `[android] Verified APK (Chronos v0.6.16 arm64-v8a): .../rokid-vision.apk`（退出码 `0`）即表示 C++17 NDK JNI 动态库 `librokid_vision.so`（动态链接 `libchronos_learn.so`）与签名 APK 均已通过 `apksigner verify` 校验。

### 2. 编译 iPhone 伴侣端 iOS `arm64` 应用（macOS + Xcode 16+）

[`ios/build_ios.sh`](ios/build_ios.sh) 直接基于公网 SwiftPM `AtomGradient/chronos-kit` `0.6.16`（`ChronosLearnKit.xcframework` + `ChronosInferKit.xcframework` `ios-arm64` 切片）交叉编译 iOS 18.0 `arm64` 应用包 `RokidPeer.app`（默认免开发者签名即可验证完整 iOS 编译与链接；传入 `IOS_PROFILE` 时自动嵌入描述文件并执行严格 `codesign` 供真机安装）：

```bash
./ios/build_ios.sh
```

---

## 第三轨：Rokid Glass3 + iPhone 真机配对与无线接力

拥有 Rokid Glass3 企业版与 iPhone 真机的开发者，请查阅完整真机操作手册：
- **[`docs/HARDWARE-DEPLOYMENT-GUIDE.md`](docs/HARDWARE-DEPLOYMENT-GUIDE.md)**（涵盖 iPhone 开发者证书签名、`./ios/pair.sh` USB 零私钥 `chrpk1_` 配对、个人热点证书钉扎 HTTPS 同步、BLE 后台唤醒、开机直达设置以及 `smoke.sh` / `foreground-resume.sh` 真机回归测试）。

---

## English Quickstart

### 1. Glasses-Free 60-Second Encrypted Portable Bundle Relay Simulation (macOS Apple Silicon)

```bash
git clone https://github.com/AtomGradient/chronos-rokid-relay.git
cd chronos-rokid-relay

# 1) Fast cryptographic & Portable Bundle unit tests (no LLM download needed)
swift test

# 2) End-to-end 5-Act wearable Plane A1 capture -> X25519 Portable Bundle -> Metal Plane A2 Q&A
./scripts/simulate_glasses_relay.sh \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models"
```

### 2. Cleanroom Android NDK (`arm64-v8a`) & iOS (`arm64`) Builds (`v0.6.16` Public SDKs)

```bash
# Works on both Linux x86_64 and macOS (auto-bootstraps official Android NDK r25c into .build-android/ if absent)
./android/build.sh

# Builds RokidPeer.app (arm64-apple-ios18.0) on macOS against public SwiftPM AtomGradient/chronos-kit 0.6.16
./ios/build_ios.sh
```

For physical Rokid Glass3 Enterprise + iPhone USB pairing, BLE background wake, and pinned-TLS hotspot sync, see **[`docs/HARDWARE-DEPLOYMENT-GUIDE.md`](docs/HARDWARE-DEPLOYMENT-GUIDE.md)**.

---

## Repository Layout / 目录结构

```text
chronos-rokid-relay/
├── Package.swift                            # SwiftPM manifest (ChronosKit v0.6.16, macOS 14+ & iOS 18+)
├── project.yml                              # Optional XcodeGen spec for Xcode IDE inspection
├── Sources/
│   ├── RokidRelayCore/                      # Shared X25519 Portable Bundle protocol, Plane A1 simulator & ChronosBrain receiver
│   └── RokidRelayCLI/                       # CLI driver for 5-Act cross-device relay simulation & standalone bundle tools
├── Tests/RokidRelayCoreTests/               # Zero-LLM cryptographic, anti-tamper & Portable Bundle unit tests
├── android/                                 # Rokid Glass3 Android app (100% public chronos-sdk-v0.6.16-android-arm64-v8a.tar.gz)
│   ├── CMakeLists.txt                       # Links public chronos_learn.h + libchronos_learn.so + ncnn YOLO11
│   ├── build.sh                             # Self-contained NDK + APK builder (macOS & headless Linux)
│   ├── native/{vision_jni,relay_jni,detector}.*
│   ├── src/com/atomgradient/rokidvision/    # AR HUD, CameraShareHelper, BLE GATT wake & pinned-TLS Portable Bundle server
│   └── tests/                               # Two-process on-device instrumentation smoke & sleep/wake resilience scripts
├── ios/                                     # iPhone iOS 18+ SwiftUI companion app (100% public SwiftPM ChronosKit v0.6.16)
│   ├── Sources/                             # BLE wake central, pinned-TLS client, lazy Plane A1->A2 rehydration & 4-scope Q&A UI
│   ├── build_ios.sh                         # Cleanroom arm64-apple-ios18.0 builder & optional physical-device codesigner
│   └── pair.sh                              # USB zero-raw-key chrpk1_ & TLS-pin pairing script
├── scripts/
│   ├── fetch_models.py                      # Anonymous HF model + .v9rk + .v9ek fetcher with SHA-256 & os.link cache reuse
│   └── simulate_glasses_relay.sh            # One-click single-process serial cross-device relay simulation
└── docs/HARDWARE-DEPLOYMENT-GUIDE.md        # Physical Rokid Glass3 + iPhone deployment manual
```

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
