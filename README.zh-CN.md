# Chronos Rokid Relay

[English](README.md) | 简体中文

基于 [Chronos SDK 0.6.17](https://github.com/AtomGradient/chronos-kit) 构建的 Rokid Glass3（Android `arm64-v8a`）与 iPhone / Mac 跨设备空间记忆示例。眼镜端在不运行语言模型的情况下在内存中识别视野物体，并将记录加密打包发送给配对的 iPhone 或 Mac；接收端在本地离线回答“钥匙或工牌最后放在哪里”等问题。

## 真机运行实拍

| Rokid Glass3 光波导绿光视野 HUD | iPhone 接收端 X25519 加密接力与本地问答 |
| :---: | :---: |
| ![Rokid Glass3 光波导 HUD](assets/screenshots/01-rokid-ar-optical-hud.png) | ![iPhone 加密接力本地问答](assets/screenshots/02-iphone-air-x25519-relay-qa.png) |

## 环境要求

- **接力模拟与 iOS 编译**：macOS 14.0+（Apple M-series `arm64`）、Xcode 16.0+（`swift` 5.9+）、Python 3.10+
- **Android APK 编译**：Linux `x86_64` 或 macOS，具备 `cmake`、`ninja`、`javac`/`java`、`curl`、`unzip`、`tar`、`python3`（若未配置 `ANDROID_HOME`，构建脚本会自动拉取官方 Android NDK 与 SDK 工具链至 `android/.build-android/`）

## 快速开始（无需眼镜硬件）

### 1. 运行协议与加密单元测试

```bash
git clone https://github.com/AtomGradient/chronos-rokid-relay.git
cd chronos-rokid-relay
swift test
```

### 2. 运行跨端加密接力模拟

从 Hugging Face 下载轻量模型（无需配置 `HF_TOKEN`；中国大陆网络环境可先执行 `export CHRONOS_MODEL_MIRROR=modelscope` 切换至[魔搭 ModelScope 镜像](https://modelscope.cn/organization/AtomGradIent)），一键模拟眼镜端空间记录采集、X25519 公钥加密导出、非授权设备解封拒绝以及接收端本地模型空间问答：

```bash
# 中国大陆可选：export CHRONOS_MODEL_MIRROR=modelscope
./scripts/simulate_glasses_relay.sh \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models"
```

## 编译双端移动应用

```bash
# 编译眼镜端 rokid-vision.apk（Android arm64-v8a，链接 Chronos Android SDK 0.6.17）
./android/build.sh

# 编译手机端 RokidPeer.app（iOS 18.0 arm64，通过 SwiftPM 链接 ChronosKit 0.6.17）
./ios/build_ios.sh
```

## 扩展文档

- [真机配对部署与扩展指南](docs/HARDWARE-DEPLOYMENT-GUIDE.zh-CN.md) — 跨模型家族读取（`Qwen3.5` 与 `Gemma 4`）、双机 USB 配对（`./ios/pair.sh`）、免个人热点 BLE L2CAP 蓝牙自动加密同步（兼顾局域网 Wi‑Fi 加速）、真机测试脚本及目录结构。使用编程 Agent 二次开发时，可让其直接阅读 [`docs/HARDWARE-DEPLOYMENT-GUIDE.zh-CN.md`](docs/HARDWARE-DEPLOYMENT-GUIDE.zh-CN.md)、[`Package.swift`](Package.swift) 与 [`android/CMakeLists.txt`](android/CMakeLists.txt)。

## 开源协议

Apache License 2.0，详见 [LICENSE](LICENSE)。
