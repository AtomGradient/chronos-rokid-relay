#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
# Copyright (c) 2026 AtomGradient. All rights reserved.

set -euo pipefail
: "${ANDROID_SERIAL:?Set ANDROID_SERIAL to the USB-connected Rokid Glass3 serial}"
[[ "$(adb -s "$ANDROID_SERIAL" shell getprop ro.rokid.product.model | tr -d '\r')" == "RG-Glass3" ]]

HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$(cd "$HERE/.." && pwd)"
BUILD="${ROKID_BUILD_DIR:-$APP/.build-android}"
T="$BUILD/smoke"

SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
[[ -d "$SDK/build-tools/34.0.0" ]] || SDK="$BUILD/android-sdk"
BT="$SDK/build-tools/34.0.0"
PLATFORM="$SDK/platforms/android-34/android.jar"
KEYS="${ANDROID_DEBUG_KEYSTORE:-$HOME/.android/debug.keystore}"
[[ -f "$KEYS" ]] || KEYS="$BUILD/debug.keystore"

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

mkdir -p "$T"/{assets,objects,dex}

fixture() {
    local name=$1 sha=$2 url=$3 width=$4 height=$5
    local img="$T/${url##*/}"
    [[ -f "$img" ]] || curl -fsSL --retry 2 "$url" -o "$img"
    [[ "$(sha256_file "$img")" == "$sha" ]]
    ffmpeg -loglevel error -y -i "$img" \
        -vf "scale=$width:$height:force_original_aspect_ratio=decrease,pad=$width:$height:(ow-iw)/2:(oh-ih)/2" \
        -frames:v 1 -pix_fmt nv21 -f rawvideo "$T/assets/$name.nv21"
}

fixture coffee cc02f8ca188b167c775a7101b5d767d1e71792cf762c33d6fa15a4599b5a8de7 \
    https://raw.githubusercontent.com/scikit-image/scikit-image/v0.23.2/skimage/data/coffee.png 640 480
fixture bus c02019c4979c191eb739ddd944445ef408dad5679acab6fd520ef9d434bfbc63 \
    https://raw.githubusercontent.com/ultralytics/assets/f87be446817321d32d1b6c0d4fec6d0ae1792f71/im/bus.jpg 480 640

javac -encoding UTF-8 -source 8 -target 8 -Xlint:-options \
    -cp "$PLATFORM:$BUILD/app.jar" -d "$T/objects" \
    "$HERE/VisionSmoke.java" "$HERE/FieldProbe.java"
jar cf "$T/test.jar" -C "$T/objects" .
java -cp "$BUILD/downloads/r8-8.7.18.jar" com.android.tools.r8.D8 \
    --min-api 29 --lib "$PLATFORM" --classpath "$BUILD/app.jar" \
    --output "$T/dex" "$T/test.jar"
"$BT/aapt2" link -I "$PLATFORM" --manifest "$HERE/AndroidManifest.xml" -A "$T/assets" \
    --min-sdk-version 29 --target-sdk-version 32 -o "$T/base.apk"

python3 - "$T/base.apk" "$T/dex" <<'PY'
from pathlib import Path
import sys, zipfile
with zipfile.ZipFile(Path(sys.argv[1]), "a") as zf:
    for dex in sorted(Path(sys.argv[2]).glob("classes*.dex")):
        zf.write(dex, dex.name, compress_type=zipfile.ZIP_STORED)
PY

"$BT/zipalign" -f 4 "$T/base.apk" "$T/aligned.apk"
"$BT/apksigner" sign --ks "$KEYS" --ks-pass pass:android --out "$T/test.apk" "$T/aligned.apk"
adb -s "$ANDROID_SERIAL" install -r "$T/test.apk"

RUNNER="com.atomgradient.rokidvision.test/com.atomgradient.rokidvision.VisionSmoke"
if [[ "${1:-}" == "--field-probe" ]]; then
    adb -s "$ANDROID_SERIAL" shell am instrument -w -e phase field-probe "$RUNNER" | tee "$T/field-probe.txt"
    grep -q '^INSTRUMENTATION_RESULT: result=pass' "$T/field-probe.txt"
    exit 0
fi
if [[ "${1:-}" == "--field-read" ]]; then
    adb -s "$ANDROID_SERIAL" shell am instrument -w -e phase field-read "$RUNNER" | tee "$T/field-read.txt"
    grep -q '^INSTRUMENTATION_RESULT: field_observation_restored=true' "$T/field-read.txt"
    exit 0
fi
if [[ "${1:-}" == "--field-export" ]]; then
    EXTRA_ARGS=(-e phase field-export)
    if [[ -n "${ROKID_IPHONE_PUBLIC_KEY:-}" ]]; then
        if [[ -f "$ROKID_IPHONE_PUBLIC_KEY" ]]; then
            EXTRA_ARGS+=(-e recipient_pubkey "$(tr -d '[:space:]' < "$ROKID_IPHONE_PUBLIC_KEY")")
        else
            EXTRA_ARGS+=(-e recipient_pubkey "$ROKID_IPHONE_PUBLIC_KEY")
        fi
    fi
    adb -s "$ANDROID_SERIAL" shell am instrument -w "${EXTRA_ARGS[@]}" "$RUNNER" | tee "$T/field-export.txt"
    grep -q '^INSTRUMENTATION_RESULT: result=pass' "$T/field-export.txt"
    exit 0
fi

RUN_ID="$(python3 -c 'import uuid; print(uuid.uuid4())')"
for phase in write read; do
    adb -s "$ANDROID_SERIAL" shell am instrument -w -e run "$RUN_ID" -e phase "$phase" \
        "$RUNNER" | tee "$T/$phase.txt"
    grep -q '^INSTRUMENTATION_RESULT: result=pass' "$T/$phase.txt"
done
