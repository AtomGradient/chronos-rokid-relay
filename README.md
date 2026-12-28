# Chronos Rokid Relay

English | [简体中文](README.zh-CN.md) · [![License: MITNC-1.1 + No Claude](https://img.shields.io/badge/License-MITNC--1.1%20%2B%20No%20Claude-red.svg)](LICENSE)

A cross-device spatial memory sample for Rokid Glass3 (Android `arm64-v8a`) and iPhone or Mac, built on [Chronos SDK 0.7.0](https://github.com/AtomGradient/chronos-kit). The glasses detect nearby objects in memory without running a language model and export an encrypted bundle to a paired iPhone or Mac, which answers questions such as "where did I leave my keys?" locally on-device.

## Live Hardware Relay

| Rokid Glass3 Optical Waveguide HUD | iPhone Companion Encrypted Relay Q&A |
| :---: | :---: |
| ![Rokid Glass3 Optical HUD](assets/screenshots/01-rokid-ar-optical-hud.png) | ![iPhone Encrypted Relay Q&A](assets/screenshots/02-iphone-air-x25519-relay-qa.png) |

## Requirements

- **Relay simulation & iOS build**: macOS 14.0+ on Apple M-series (`arm64`), Xcode 16.0+ (`swift` 5.9+), Python 3.10+
- **Android APK build**: Linux `x86_64` or macOS with `cmake`, `ninja`, `javac`/`java`, `curl`, `unzip`, `tar`, and `python3` (downloads the official Android NDK/SDK into `android/.build-android/` automatically if `ANDROID_HOME` is not set)

## Quickstart (No Glasses Required)

### 1. Run Protocol and Encryption Unit Tests

```bash
git clone https://github.com/AtomGradient/chronos-rokid-relay.git
cd chronos-rokid-relay
swift test
```

### 2. Run the Cross-Device Relay Simulation

Download a small Chronos model from Hugging Face (no `HF_TOKEN` needed; Mainland China users can set `export CHRONOS_MODEL_MIRROR=modelscope` to pull from [ModelScope](https://modelscope.cn/organization/AtomGradIent)) and simulate wearable object observations, X25519 public-key encrypted bundle export, unauthorized recipient rejection, and local Metal Q&A:

```bash
./scripts/simulate_glasses_relay.sh \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --cache-dir "$PWD/.models"
```

## Build Mobile Apps

```bash
# Build rokid-vision.apk (Android arm64-v8a, links Chronos Android SDK 0.7.0)
./android/build.sh

# Build RokidPeer.app (iOS 18.0 arm64, links ChronosKit 0.7.0 via SwiftPM)
./ios/build_ios.sh
```

## Documentation

- [Hardware Deployment & Extended Guide](docs/HARDWARE-DEPLOYMENT-GUIDE.md) — cross-model bundle reload (`Qwen3.5` and `Gemma 4`), USB pairing (`./ios/pair.sh`), automatic hotspot-free BLE L2CAP encrypted sync (with optional LAN Wi-Fi acceleration), on-device tests, and repository layout. Point your coding agent at [`docs/HARDWARE-DEPLOYMENT-GUIDE.md`](docs/HARDWARE-DEPLOYMENT-GUIDE.md), [`Package.swift`](Package.swift), and [`android/CMakeLists.txt`](android/CMakeLists.txt) for integration details.

## License

[MIT + No Capture & No Claude License (`MITNC-1.1` + No-Anthropic Addendum)](LICENSE) — Source-Available (Not OSI Open Source). Free for personal and commercial use by everyone except Excluded Parties (explicitly prohibiting **Anthropic, PBC**, **Claude**, **Claude Code**, **ClaudeBot**, and any AI lab practicing asymmetric research restriction or VIP gating).
