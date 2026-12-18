# Chronos Rokid Relay — 真机配对部署与扩展指南

[English](HARDWARE-DEPLOYMENT-GUIDE.md) | 简体中文

本文档介绍 [`chronos-rokid-relay`](../README.zh-CN.md) 的跨模型接力模拟、Rokid Glass3 + iPhone 真机配对流程、设备端回归测试脚本以及目录结构。

## 跨模型家族接力模拟（macOS）

眼镜端导出的加密数据包不绑定接收端使用的具体语言模型。以下命令在单台 Mac 上串行验证同一份眼镜数据包依次由 `Qwen3.5` 与 `Gemma 4` 读取并回答空间问题：

```bash
./scripts/simulate_glasses_relay.sh \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --second-model AtomGradient/Gemma-4-Chronos-E2B-4bit \
  --cache-dir "$PWD/.models"
```

## 真机接力工作流程

1. **眼镜端采集（`android/`）**：Rokid `CameraShareHelper` 在内存中输出 `640x480` NV21 图像帧，本机 CPU 4 线程运行 `ncnn` `YOLO11n`（或 `YOLO11m`）识别当前视野物体，并将结构化观测写入 `libchronos_learn.so`（`0.6.17`），由 `AndroidKeyStore` 硬件密钥加密保存。原始画面仅在内存中处理后即释放，不落盘、不外传。
2. **公钥配对（`ios/pair.sh`）**：iPhone 首次启动 `RokidPeer.app` 时生成 X25519 密钥对，仅将公开公钥令牌（`chrpk1_<43-char-base64url>`）写入 `Documents/receiver.chrpk`（私钥保留在 iPhone 本地）。USB 配对脚本将该公钥打入眼镜安装包 `assets/rokid-iphone.chrpk`，并将眼镜硬件 ECDSA TLS 证书的 SHA-256 指纹写入 iPhone `Documents/rokid-peer.json`。
3. **BLE 唤醒 + 证书钉扎本地同步**：眼镜保存新一批记录后，后台 `PeerSyncService` 通过 BLE GATT 广播 4 字节本地局域网/热点地址（BLE 不传输任何记忆内容）。iPhone 仅向私有网段发起证书钉扎 HTTPS 请求（端口 `47833`，带 HMAC `Bearer` 校验），拉取加密数据包并通过 `ChronosBrain.importBundle` 解封导入，随后即可离线使用本地 Metal 模型进行问答。

## 真机部署前置条件

1. **开发机**：macOS 14.0+（Apple M-series），安装 Xcode 16+、Python 3.10+、`adb`（Android Platform-Tools）。
2. **iPhone 真机**：iOS 18.0+，已开启开发者模式，并备有覆盖该设备 UDID 与 Bundle ID `com.atomgradient.rokidpeer` 的 Apple 开发描述文件（`.mobileprovision`）。
3. **Rokid Glass3 企业版**：通过 USB Type-C 连接开发机，`adb devices` 可见且 `adb shell getprop ro.rokid.product.model` 返回 `RG-Glass3`。
4. **本地无线连接**：打开 iPhone「设置 -> 个人热点 -> 允许其他人加入」，用眼镜连接一次该热点并保存（或让两台设备接入同一局域网 Wi-Fi）。

## 分步部署与配对

### 1. 下载手机端模型

中国大陆网络环境可先执行 `export CHRONOS_MODEL_MIRROR=modelscope` 切换至[魔搭 ModelScope 组织空间](https://modelscope.cn/organization/AtomGradIent)下载（亦支持通过 `CHRONOS_MODEL_BASE_URL` 指定自定义源）：

```bash
# 中国大陆可选：export CHRONOS_MODEL_MIRROR=modelscope
python3 scripts/fetch_models.py \
  --model AtomGradient/Qwen3.5-Chronos-2B-4bit \
  --cache-dir "$PWD/.models"
```

### 2. 编译并签名 `RokidPeer.app`

```bash
IOS_PROFILE="/path/to/your_rokidpeer_dev.mobileprovision" \
IOS_SIGN_IDENTITY="Apple Development" \
./ios/build_ios.sh
```

### 3. 连接双端 USB 执行配对

查询眼镜序列号与 iPhone `devicectl` 标识：

```bash
adb devices
xcrun devicectl list devices
```

保持 iPhone 解锁亮屏，运行配对脚本（首次部署传入 `ROKID_IOS_MODEL_DIR` 将模型目录拷入应用沙箱）：

```bash
ANDROID_SERIAL="<your-glass3-serial>" \
IOS_DEVICE="<your-iphone-devicectl-id>" \
ROKID_IOS_MODEL_DIR="$PWD/.models/Qwen3.5-Chronos-2B-4bit" \
./ios/pair.sh
```

配对完成后即可拔掉两根 USB 线。在眼镜端授予蓝牙权限，在 iPhone 端授予蓝牙与本地网络权限。如需换用中型检测模型，可执行 `ROKID_YOLO_MODEL=yolo11m ./android/build.sh` 并以同一签名覆盖安装。

### 可选：设置眼镜开机直达应用

```bash
# 先记录原默认启动包名以便恢复
adb -s "$ANDROID_SERIAL" shell getprop persist.vendor.boot.pkg

# 设置开机直达并立即启动
adb -s "$ANDROID_SERIAL" shell setprop persist.vendor.boot.pkg com.atomgradient.rokidvision
adb -s "$ANDROID_SERIAL" shell am start -n com.atomgradient.rokidvision/.VisionActivity
```

## 眼镜端真机回归测试

在已安装 `rokid-vision.apk` 的 Rokid Glass3 上（需开发机安装 `ffmpeg` 用于生成 `NV21` 测试帧，测试使用独立缓存目录，不影响应用正式数据）：

```bash
ANDROID_SERIAL="<your-glass3-serial>" ./android/tests/smoke.sh
ANDROID_SERIAL="<your-glass3-serial>" ./android/tests/foreground-resume.sh
ANDROID_SERIAL="<your-glass3-serial>" ROKID_IPHONE_PUBLIC_KEY="chrpk1_..." ./android/tests/smoke.sh --field-export
```

若在无无线网络环境下通过数据线离线同步，可将导出的 X25519 加密数据包拷入 `RokidPeer` 应用沙箱 `Documents/incoming-portable.v9b`（亦可在 `Documents/peer-query.json` 写入 `{"question":"..."}`，启动后自动将本地推理结果输出至 `Documents/peer-answer.json`）。

## 目录结构

- `Package.swift` — SwiftPM 包配置，依赖 `AtomGradient/chronos-kit`（`0.6.17`）。
- `project.yml` — 可选 XcodeGen 工程文件，便于在 Xcode 中浏览 `RokidPeer`。
- `Sources/RokidRelayCore/` — 便携加密包协议、眼镜空间模拟器与 `ChronosBrain` 接收引擎。
- `Sources/RokidRelayCLI/` — 免眼镜接力模拟与命令行工具入口。
- `Tests/RokidRelayCoreTests/` — `chrpk1_` 公钥、加密包往返、非授权接收方拒绝与旧代际回滚保护单测。
- `android/` — Rokid Glass3 Android 工程（`CMakeLists.txt`、`build.sh`、`chronos_learn.h` JNI 桥接、`ncnn` YOLO11 检测、BLE 广播与 TLS 服务）。
- `ios/` — iPhone SwiftUI 应用（`build_ios.sh`、`pair.sh`、CoreBluetooth 唤醒客户端、证书钉扎 HTTPS 客户端与本地问答界面）。
- `scripts/` — `fetch_models.py`（带 SHA-256 校验的模型下载脚本）与 `simulate_glasses_relay.sh`。
