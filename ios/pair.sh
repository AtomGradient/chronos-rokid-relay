#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
# Copyright (c) 2026 AtomGradient. All rights reserved.
#
# USB zero-raw-key pairing script between a physical Rokid Glass3 (`ANDROID_SERIAL`)
# and a physical iPhone (`IOS_DEVICE`).
#
# 1. Installs signed `RokidPeer.app` onto iPhone and optionally provisions the Chronos LLM directory.
# 2. Reads ONLY the iPhone's sovereign X25519 public key token (`Documents/receiver.chrpk`, `chrpk1_...`).
# 3. Builds & installs `rokid-vision.apk` embedding `rokid-iphone.chrpk` onto Rokid Glass3.
# 4. Reads Glass3's hardware-backed ECDSA TLS SHA-256 fingerprint & hotspot/LAN IPv4 address,
#    writes `Documents/rokid-peer.json` to iPhone, and relaunches `RokidPeer.app`.

set -euo pipefail

: "${ANDROID_SERIAL:?Set ANDROID_SERIAL to the USB-connected Rokid Glass3 serial (adb devices)}"
: "${IOS_DEVICE:?Set IOS_DEVICE to the connected iPhone identifier (xcrun devicectl list devices)}"

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
ANDROID_BUILD="${ROKID_BUILD_DIR:-$ROOT/.build-android}"
IOS_OUT="${ROKID_IOS_BUILD_DIR:-$ROOT/.build-ios}"
APP_ID="com.atomgradient.rokidpeer"

PHONE=(xcrun devicectl device)
GLASS=(adb -s "$ANDROID_SERIAL")
CONTAINER=(--device "$IOS_DEVICE" --domain-type appDataContainer --domain-identifier "$APP_ID")

MODEL_PROP="$("${GLASS[@]}" shell getprop ro.rokid.product.model | tr -d '\r')"
[[ "$MODEL_PROP" == "RG-Glass3" ]] || {
    echo "ERROR: Connected Android device ($MODEL_PROP) is not RG-Glass3" >&2
    exit 1
}

[[ -d "$IOS_OUT/RokidPeer.app" ]] || {
    echo "ERROR: Build signed iOS app first: IOS_PROFILE=/path/to/profile.mobileprovision ./ios/build_ios.sh" >&2
    exit 1
}

mkdir -p "$IOS_OUT"
"${PHONE[@]}" install app --device "$IOS_DEVICE" "$IOS_OUT/RokidPeer.app"
"${PHONE[@]}" process launch --terminate-existing --device "$IOS_DEVICE" "$APP_ID"

if [[ -n "${ROKID_IOS_MODEL_DIR:-}" ]]; then
    [[ -d "$ROKID_IOS_MODEL_DIR" ]] || {
        echo "ERROR: ROKID_IOS_MODEL_DIR does not exist: $ROKID_IOS_MODEL_DIR" >&2
        exit 1
    }
    MODEL_BASENAME="$(basename "$ROKID_IOS_MODEL_DIR")"
    "${PHONE[@]}" copy to "${CONTAINER[@]}" \
        --source "$ROKID_IOS_MODEL_DIR" \
        --destination "Documents/$MODEL_BASENAME"
    PARENT_V9EK="$(dirname "$ROKID_IOS_MODEL_DIR")/chronos_epistemic_fast_kernel.v9ek"
    if [[ ! -f "$ROKID_IOS_MODEL_DIR/chronos_epistemic_fast_kernel.v9ek" && -f "$PARENT_V9EK" ]]; then
        "${PHONE[@]}" copy to "${CONTAINER[@]}" \
            --source "$PARENT_V9EK" \
            --destination "Documents/chronos_epistemic_fast_kernel.v9ek"
    fi
fi

# Retrieve only the iPhone's 50-char `chrpk1_<43-char-base64url>` X25519 public key token.
PUBKEY_TMP="$(mktemp "$IOS_OUT/receiver_chrpk.XXXXXX")"
trap 'rm -f "$PUBKEY_TMP"' EXIT
RECEIVED=false
for _ in {1..10}; do
    if "${PHONE[@]}" copy from "${CONTAINER[@]}" \
        --source Documents/receiver.chrpk \
        --destination "$PUBKEY_TMP" >/dev/null 2>&1; then
        TOKEN="$(tr -d '[:space:]' < "$PUBKEY_TMP")"
        if [[ "$TOKEN" =~ ^chrpk1_[A-Za-z0-9_-]{43}$ ]]; then
            printf '%s' "$TOKEN" > "$PUBKEY_TMP"
            RECEIVED=true
            break
        fi
    fi
    sleep 1
done

[[ "$RECEIVED" == true ]] || {
    echo "ERROR: Unlock the iPhone and open RokidPeer once so Documents/receiver.chrpk is generated." >&2
    exit 1
}

ROKID_IPHONE_PUBLIC_KEY="$PUBKEY_TMP" ROKID_BUILD_DIR="$ANDROID_BUILD" bash "$ROOT/android/build.sh"
APK_PATH="$ANDROID_BUILD/out/rokid-vision.apk"
APK_BYTES="$(stat -f%z "$APK_PATH" 2>/dev/null || stat -c%s "$APK_PATH")"
cat "$APK_PATH" | "${GLASS[@]}" shell "pm install -r -S $APK_BYTES && pm grant com.atomgradient.rokidvision android.permission.BLUETOOTH_ADVERTISE && pm grant com.atomgradient.rokidvision android.permission.BLUETOOTH_CONNECT && cmd appops set com.atomgradient.rokidvision RUN_IN_BACKGROUND allow && cmd appops set com.atomgradient.rokidvision RUN_ANY_IN_BACKGROUND allow && (dumpsys deviceidle whitelist +com.atomgradient.rokidvision >/dev/null 2>&1 || true) && am start -W -n com.atomgradient.rokidvision/.SyncActivity"

PID="$("${GLASS[@]}" shell pidof -s com.atomgradient.rokidvision | tr -d '\r')"
PIN=""
for _ in {1..10}; do
    PIN="$("${GLASS[@]}" logcat -d --pid="$PID" -s FieldVisionPeer:I |
        sed -nE 's/.*tls_pin_sha256=([[:xdigit:]]{64}).*/\1/p' | tail -n 1)"
    [[ "${#PIN}" -eq 64 ]] && break
    sleep 1
done

HOST="$("${GLASS[@]}" shell ip -4 -o addr show wlan0 2>/dev/null | awk 'NR==1 {split($4,addr,"/"); print addr[1]}' | tr -d '\r')"
if [[ -n "$HOST" && "${#PIN}" -eq 64 ]]; then
    python3 - "$HOST" "$PIN" "$IOS_OUT/rokid-peer.json" <<'PY'
import json, sys
host, pin, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump({"host": host, "tlsPin": pin}, fh, indent=2)
PY
    "${PHONE[@]}" copy to "${CONTAINER[@]}" \
        --source "$IOS_OUT/rokid-peer.json" \
        --destination Documents/rokid-peer.json
    echo "[pair] Paired RG-Glass3 <-> iPhone ($IOS_DEVICE): BLE L2CAP automatic sync + Wi-Fi ($HOST) enabled."
else
    echo "[pair] Paired RG-Glass3 <-> iPhone ($IOS_DEVICE): Hotspot-free BLE L2CAP automatic sync enabled (Wi-Fi inactive)."
fi
"${PHONE[@]}" process launch --terminate-existing --device "$IOS_DEVICE" "$APP_ID"
