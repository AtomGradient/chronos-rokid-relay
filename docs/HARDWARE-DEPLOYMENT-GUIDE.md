# Chronos Rokid Relay — Hardware Deployment & Extended Guide

English | [简体中文](HARDWARE-DEPLOYMENT-GUIDE.zh-CN.md)

This guide covers cross-model simulation options, physical Rokid Glass3 + iPhone deployment, on-device regression scripts, and repository structure for [`chronos-rokid-relay`](../README.md).

## Cross-Model Bundle Simulation (macOS)

A memory bundle exported by the glasses is independent of the language model used on the phone or Mac. To verify opening the same glasses bundle sequentially with `Qwen3.5` and `Gemma 4` (single-process serial on Apple Metal):

```bash
./scripts/simulate_glasses_relay.sh \
  --model AtomGradient/Qwen3.5-Chronos-0.8B-4bit \
  --second-model AtomGradient/Gemma-4-Chronos-E2B-4bit \
  --cache-dir "$PWD/.models"
```

## How the Physical Device Relay Works

1. **On-glasses capture (`android/`)**: Rokid `CameraShareHelper` delivers `640x480` NV21 frames in RAM. A 4-thread CPU `ncnn` `YOLO11n` (or `YOLO11m`) detector identifies objects in the current field of view and writes structured observations to `libchronos_learn.so` (`0.6.17`), encrypted with an `AndroidKeyStore`-backed key. Raw camera frames are never written to disk or transmitted.
2. **Public-key pairing (`ios/pair.sh`)**: On first launch, `RokidPeer.app` generates an X25519 keypair in the iOS Keychain/App Support store and writes only its public token (`chrpk1_<43-char-base64url>`) to `Documents/receiver.chrpk`. The USB pairing script embeds that public token into the glasses APK (`assets/rokid-iphone.chrpk`) and writes the glasses' hardware ECDSA TLS certificate SHA-256 fingerprint into iPhone `Documents/rokid-peer.json`.
3. **BLE wake + pinned-TLS local sync**: When a new memory generation is saved, the glasses' `PeerSyncService` advertises a 4-byte private LAN/hotspot IPv4 address over BLE GATT (carrying no memory payload over BLE). The iPhone connects over local HTTPS (port `47833`, RFC1918 local network only, certificate-pinned with an HMAC `Bearer` token), downloads the encrypted portable bundle, imports it with `ChronosBrain.importBundle`, and answers spatial questions offline on Apple Metal.

## Physical Hardware Prerequisites

1. **Host Mac**: macOS 14.0+ on Apple M-series with Xcode 16+, Python 3.10+, and `adb` (Android Platform-Tools).
2. **iPhone**: iOS 18.0+ with Developer Mode enabled and an Apple development provisioning profile (`.mobileprovision`) matching your device UDID and `com.atomgradient.rokidpeer`.
3. **Rokid Glass3 Enterprise**: Connected over USB-C (`adb devices` visible, `adb shell getprop ro.rokid.product.model` returning `RG-Glass3`).
4. **Local Wi-Fi / Hotspot**: Enable **Settings -> Personal Hotspot -> Allow Others to Join** on the iPhone and connect the Rokid Glass3 to that hotspot once (or join both devices to the same isolated local Wi-Fi network).

## Step-by-Step Deployment

### 1. Download a Model for iPhone

Mainland China users can set `export CHRONOS_MODEL_MIRROR=modelscope` before fetching to pull from [ModelScope](https://modelscope.cn/organization/AtomGradIent) (or set `CHRONOS_MODEL_BASE_URL` for a custom endpoint):

```bash
python3 scripts/fetch_models.py \
  --model AtomGradient/Qwen3.5-Chronos-2B-4bit \
  --cache-dir "$PWD/.models"
```

### 2. Build and Sign `RokidPeer.app`

```bash
IOS_PROFILE="/path/to/your_rokidpeer_dev.mobileprovision" \
IOS_SIGN_IDENTITY="Apple Development" \
./ios/build_ios.sh
```

### 3. Pair Both Devices Over USB

Look up the glasses serial and iPhone `devicectl` identifier:

```bash
adb devices
xcrun devicectl list devices
```

Unlock the iPhone screen and run `ios/pair.sh` (pass `ROKID_IOS_MODEL_DIR` on first install to copy the model directory into the app container):

```bash
ANDROID_SERIAL="<your-glass3-serial>" \
IOS_DEVICE="<your-iphone-devicectl-id>" \
ROKID_IOS_MODEL_DIR="$PWD/.models/Qwen3.5-Chronos-2B-4bit" \
./ios/pair.sh
```

Disconnect both USB cables after pairing finishes. Grant Bluetooth permission on the glasses and Bluetooth + Local Network permissions on the iPhone. To build with the larger detector instead of `yolo11n`, set `ROKID_YOLO_MODEL=yolo11m ./android/build.sh` and reinstall with the same signing key.

### Optional: Launch Directly on Glasses Boot

```bash
# Record the current boot package so you can restore it later
adb -s "$ANDROID_SERIAL" shell getprop persist.vendor.boot.pkg

# Boot directly into Rokid Vision and start it now
adb -s "$ANDROID_SERIAL" shell setprop persist.vendor.boot.pkg com.atomgradient.rokidvision
adb -s "$ANDROID_SERIAL" shell am start -n com.atomgradient.rokidvision/.VisionActivity
```

## On-Device Android Regression Scripts

With `rokid-vision.apk` installed on a USB-connected Rokid Glass3 (requires `ffmpeg` locally to convert test images to `NV21` frames; runs in an isolated cache directory without touching live app state):

```bash
ANDROID_SERIAL="<your-glass3-serial>" ./android/tests/smoke.sh
ANDROID_SERIAL="<your-glass3-serial>" ./android/tests/foreground-resume.sh
ANDROID_SERIAL="<your-glass3-serial>" ROKID_IPHONE_PUBLIC_KEY="chrpk1_..." ./android/tests/smoke.sh --field-export
```

For USB or offline bundle transfer without Wi-Fi, copy the exported X25519 bundle to `Documents/incoming-portable.v9b` in the `RokidPeer` app container (and optionally place `{"question":"..."}` in `Documents/peer-query.json` to emit `Documents/peer-answer.json` on launch).

## Repository Layout

- `Package.swift` — SwiftPM manifest depending on `AtomGradient/chronos-kit` (`0.6.17`).
- `project.yml` — optional XcodeGen specification for opening `RokidPeer` in Xcode.
- `Sources/RokidRelayCore/` — portable bundle protocol helpers, wearable spatial simulator, and `ChronosBrain` receiver engine.
- `Sources/RokidRelayCLI/` — CLI driver for the glasses-free relay simulation and bundle inspection commands.
- `Tests/RokidRelayCoreTests/` — unit tests for `chrpk1_` public keys, encrypted bundle round-trips, unauthorized recipient rejection, and stale rollback protection.
- `android/` — Rokid Glass3 Android app (`CMakeLists.txt`, `build.sh`, JNI bridge against `chronos_learn.h`, `ncnn` YOLO11 detector, BLE wake, and TLS server).
- `ios/` — iPhone SwiftUI app (`build_ios.sh`, `pair.sh`, CoreBluetooth wake central, pinned-TLS client, and local Q&A views).
- `scripts/` — `fetch_models.py` (SHA-256 verified model fetcher) and `simulate_glasses_relay.sh`.
