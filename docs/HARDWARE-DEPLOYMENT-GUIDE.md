# Rokid Glass3 + iPhone 真机配对与部署指南 / Physical Hardware Deployment Guide

本指南面向持有 **Rokid Glass3 企业版（Android `arm64-v8a`）** 与 **iPhone（iOS 18.0+，Apple A17 Pro / A18 / A19 Metal）** 的开发者，完整说明如何在真机上部署「眼镜端零大模型亚毫秒采集 + 手机端零重学接力推理」，全程**零明文出端、零原始密钥跨设备暴露**。

> 若手头暂无 Rokid 眼镜硬件，可直接返回主页 [`README.md`](../README.md) 运行 `./scripts/simulate_glasses_relay.sh` 一键体验完整的跨端 X25519 加密 Portable Bundle 接力问答闭环。

---

## 一、真机安全接力架构（Zero-Raw-Key Portable Bundle Relay）

1. **眼镜端无模型采集（`Plane A1` · `libchronos_learn.so v0.6.16`）**：
   - Rokid `CameraShareHelper` 输出 `640×480` NV21 帧，本机 CPU 4 线程运行 `ncnn` `YOLO11n`（或 `YOLO11m`）检测 80 类日常实体；
   - 原始图像帧仅存在于眼镜 RAM 中即刻释放，从不落盘、从不上传；
   - 检测结果以 `LOCAL_FOV`（局部视野，移出镜头不等于客体消失）+ `camera:rokid` + `vision` 模态写入 `ChronosLearnSession`（`chronos_learn_ingest_experience_v2`），由 `AndroidKeyStore` 硬件 `HmacSHA256` 主密钥保护 AEAD `V9HX` 热视图与 `16 KiB` 分页 `V9CX` 冷底账。
2. **零原始密钥设备间配对（`chrpk1_` X25519 公钥令牌）**：
   - iPhone 首次启动 `RokidPeer.app` 时，通过 `ChronosBrain.devicePublicKey` 在受保护的 `ApplicationSupport/ChronosKeystore` 生成本机 X25519 密钥对，仅将 **50 字符公开令牌 `chrpk1_<43-char-base64url>`** 导出至 `Documents/receiver.chrpk`（私钥永不离开 iPhone）；
   - USB 配对脚本 `./ios/pair.sh` 将该 `chrpk1_...` 公钥令牌打入眼镜安装包 `assets/rokid-iphone.chrpk`，并将眼镜 `AndroidKeyStore` 硬件 ECDSA（`secp256r1`）TLS 证书的 64 位 SHA-256 指纹写入 iPhone `Documents/rokid-peer.json`。
3. **低功耗 BLE 唤醒 + 证书钉扎本地热点 HTTPS 同步**：
   - 眼镜后台 `PeerSyncService` 在新记忆代际落盘或 Wi-Fi 地址变更时，通过低功耗蓝牙（BLE GATT，Service UUID 由 `SHA256("rokid.wifi.wake.v1" || chrpk1_token)` 派生）仅通知 4 字节本地局域网/热点地址（BLE 零记忆负载）；
   - iPhone 前台每 3 秒或后台收到 BLE 唤醒后，仅向 RFC1918 本地私有网段发起证书钉扎（Certificate Pinning）HTTPS 请求（端口 `47833`，携带 `HMAC-SHA256` `Bearer` 鉴权头）；
   - 眼镜端调用公开 C ABI `chronos_learn_export_portable_bundle` 将最新代际封装为仅配对 iPhone X25519 私钥可解封的 **`device_x25519_v1` Portable Bundle**（`/relay/bundle.v9b`）；
   - iPhone 调用 `ChronosBrain.importBundle` 验签解封后，利用本机 Metal LLM 的 `.v9rk` 流形桥自动执行 **`Plane A1 -> Plane A2` 懒重水化（`replayReembed`）**，即可离线回答「自由提问 / 当前视野 / 最近一小时 / 指定时段」四类带本地时区转换的空间记忆问题。

---

## 二、前置条件 / Prerequisites

1. **开发机**：macOS 14.0+（Apple Silicon），安装 Xcode 16+、Python 3.10+、`adb`（Android Platform-Tools）。
2. **iPhone 真机**：iOS 18.0+，已开启开发者模式，且拥有覆盖该设备 UDID 与 Bundle ID `com.atomgradient.rokidpeer` 的 Apple 开发描述文件（`.mobileprovision`）。
3. **Rokid Glass3 企业版**：通过 USB Type-C 连接开发机，`adb devices` 可见且 `adb shell getprop ro.rokid.product.model` 返回 `RG-Glass3`。
4. **本地无线连接**：打开 iPhone「设置 -> 个人热点 -> 允许其他人加入」，在 Rokid Glass3 上连接一次该热点并保存（或让两台设备连接同一无外网隔离局域网 Wi-Fi）。

---

## 三、一步步部署与配对 / Step-by-Step Deployment

### 第 1 步：准备手机端无锁 Chronos 模型（推荐 `Qwen3.5-Chronos-2B-4bit` 或 `0.8B-4bit`）

```bash
python3 scripts/fetch_models.py \
  --model AtomGradient/Qwen3.5-Chronos-2B-4bit \
  --cache-dir "$PWD/.models"
```

### 第 2 步：使用开发证书编译签名 `RokidPeer.app`

```bash
IOS_PROFILE="/path/to/your_rokidpeer_dev.mobileprovision" \
IOS_SIGN_IDENTITY="Apple Development" \
./ios/build_ios.sh
```

### 第 3 步：连接双端 USB 执行一键零私钥配对

先查询眼镜序列号与 iPhone `devicectl` 设备标识：

```bash
adb devices
xcrun devicectl list devices
```

解锁 iPhone 屏幕并保持亮屏，运行一键配对脚本（首次部署传入 `ROKID_IOS_MODEL_DIR` 将模型目录拷入 iPhone 应用沙箱，后续重装无需重复拷贝）：

```bash
ANDROID_SERIAL="<your-glass3-serial>" \
IOS_DEVICE="<your-iphone-devicectl-id>" \
ROKID_IOS_MODEL_DIR="$PWD/.models/Qwen3.5-Chronos-2B-4bit" \
./ios/pair.sh
```

配对完成后即可**拔掉两根 USB 线**无线独立使用：
- 在眼镜端允许蓝牙权限，在 iPhone 端允许「视野记忆」使用**蓝牙**与**本地网络**。
- 可选切换中型检测器：设置 `ROKID_YOLO_MODEL=yolo11m` 重新执行 `./android/build.sh` 并覆盖安装，相同签名下已有眼镜端加密记忆完整保留。

---

## 四、眼镜端开机自启与日常交互 / Glasses Operation & Boot Auto-Start

- **日常佩戴**：戴上眼镜打开「视野记忆」，镜片绿色 HUD 实时显示当前视野识别到的中文实体计数，后台以 `1 Hz` 采样入账且每 `10 秒` 自动落盘检查点；双击右镜腿触控板返回桌面即停止相机并保存状态，后台 `PeerSyncService` 继续向配对 iPhone 提供最后一代加密 Portable Bundle。
- **可选设置开机直达「视野记忆」**：

```bash
# 先记录眼镜原默认启动包名以便随时恢复
adb -s "$ANDROID_SERIAL" shell getprop persist.vendor.boot.pkg

# 设置开机直达视野记忆并立即拉起界面
adb -s "$ANDROID_SERIAL" shell setprop persist.vendor.boot.pkg com.atomgradient.rokidvision
adb -s "$ANDROID_SERIAL" shell am start -n com.atomgradient.rokidvision/.VisionActivity
```

---

## 五、真机自动化回归测试 / On-Device Hardware Regression

在已安装 `rokid-vision.apk` 的 Rokid Glass3 真机上（需本机安装 `ffmpeg` 用于将公开测试图像转为 `NV21` 测试帧），可运行双进程持久化与 X25519 Portable Bundle 完整性冒烟测试（使用独立测试缓存目录，绝不触碰真机在役 `vision-hc` 记忆）：

```bash
ANDROID_SERIAL="<your-glass3-serial>" ./android/tests/smoke.sh
ANDROID_SERIAL="<your-glass3-serial>" ./android/tests/foreground-resume.sh
```

- `smoke.sh` 验证：畸形 NV21 尺寸拒绝、公开咖啡杯与街景图检测入账、跨进程重启 `H/C` 恢复、错误 `owner_key` 拒绝、`device_x25519_v1` Portable Bundle 导出/导入往返、非授权接收方解封拒绝以及冷底账字节篡改拒绝。
- `foreground-resume.sh` 验证：连续 3 轮熄屏休眠/唤醒与返回桌面/重入应用后，主进程 PID 与前台 `PeerSyncService` 稳定存活。
