#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
# Copyright (c) 2026 AtomGradient. All rights reserved.
#
# Self-contained Android NDK + APK builder for Rokid Glass3 (`arm64-v8a`).
# 100% bound to public Chronos v0.8.0 `chronos-sdk-v0.8.0-android-arm64-v8a.tar.gz` (`chronos_learn.h`).
#
# If ANDROID_HOME / ANDROID_NDK_HOME are not pre-installed on the host (e.g. clean Linux CI or Colab VM),
# this script automatically bootstraps official Google Android NDK r25c (`25.2.9519653`), Build-Tools `34.0.0`,
# and Platform `android-34` directly inside `$ROKID_BUILD_DIR/android-sdk` with SHA-1 verification.

set -euo pipefail

APP="$(cd "$(dirname "$0")" && pwd)"
BUILD="${ROKID_BUILD_DIR:-$APP/.build-android}"
MODEL="${ROKID_YOLO_MODEL:-yolo11n}"
case "$MODEL" in
    yolo11n|yolo11m) ;;
    *) echo "ERROR: ROKID_YOLO_MODEL must be yolo11n or yolo11m" >&2; exit 2 ;;
esac

export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

sha1_file() {
    if command -v sha1sum >/dev/null 2>&1; then
        sha1sum "$1" | awk '{print $1}'
    else
        shasum -a 1 "$1" | awk '{print $1}'
    fi
}

mkdir -p "$BUILD"/{downloads,jars,assets,objects,dex,libs/lib/arm64-v8a,out}

# 1. Resolve or auto-bootstrap official Android SDK (Platform 34 + Build-Tools 34.0.0) & NDK 25.2.9519653
HOST_OS="$(uname -s)"
DEFAULT_SDK=""
if [[ -n "${ANDROID_HOME:-}" ]]; then
    DEFAULT_SDK="$ANDROID_HOME"
elif [[ -n "${ANDROID_SDK_ROOT:-}" ]]; then
    DEFAULT_SDK="$ANDROID_SDK_ROOT"
elif [[ "$HOST_OS" == "Darwin" && -d "$HOME/Library/Android/sdk" ]]; then
    DEFAULT_SDK="$HOME/Library/Android/sdk"
elif [[ -d "$HOME/Android/Sdk" ]]; then
    DEFAULT_SDK="$HOME/Android/Sdk"
elif [[ -d "/usr/lib/android-sdk" ]]; then
    DEFAULT_SDK="/usr/lib/android-sdk"
fi

SDK="${DEFAULT_SDK:-$BUILD/android-sdk}"
NDK="${ANDROID_NDK_HOME:-$SDK/ndk/25.2.9519653}"
if [[ ! -f "$NDK/build/cmake/android.toolchain.cmake" && -d "$SDK/ndk" ]]; then
    CAND_NDK="$(find "$SDK/ndk" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort | tail -n 1 || true)"
    [[ -n "$CAND_NDK" && -f "$CAND_NDK/build/cmake/android.toolchain.cmake" ]] && NDK="$CAND_NDK"
fi
BT="$SDK/build-tools/34.0.0"
if [[ ! -x "$BT/aapt2" && -d "$SDK/build-tools" ]]; then
    CAND_BT="$(find "$SDK/build-tools" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort | tail -n 1 || true)"
    [[ -n "$CAND_BT" && -x "$CAND_BT/aapt2" ]] && BT="$CAND_BT"
fi
PLATFORM_JAR="$SDK/platforms/android-34/android.jar"
if [[ ! -f "$PLATFORM_JAR" && -d "$SDK/platforms" ]]; then
    CAND_PLAT="$(find "$SDK/platforms" -mindepth 2 -maxdepth 2 -name android.jar 2>/dev/null | LC_ALL=C sort | tail -n 1 || true)"
    [[ -n "$CAND_PLAT" && -f "$CAND_PLAT" ]] && PLATFORM_JAR="$CAND_PLAT"
fi

bootstrap_google_zip() {
    local filename="$1"
    local expected_sha1="$2"
    local dst="$BUILD/downloads/$filename"
    if [[ ! -f "$dst" ]]; then
        echo "[toolchain] Downloading https://dl.google.com/android/repository/$filename ..."
        curl --fail --location --silent --show-error --retry 3 \
            "https://dl.google.com/android/repository/$filename" -o "$dst.part"
        mv "$dst.part" "$dst"
    fi
    local actual_sha1
    actual_sha1="$(sha1_file "$dst")"
    [[ "$actual_sha1" == "$expected_sha1" ]] || {
        echo "ERROR: SHA-1 mismatch on $filename (expected $expected_sha1, got $actual_sha1)" >&2
        exit 1
    }
}

if [[ ! -f "$PLATFORM_JAR" || ! -x "$BT/aapt2" || ! -f "$NDK/build/cmake/android.toolchain.cmake" ]]; then
    SDK="$BUILD/android-sdk"
    mkdir -p "$SDK"/{platforms,build-tools,ndk}
    if [[ "$HOST_OS" == "Linux" ]]; then
        NDK_ZIP="android-ndk-r25c-linux.zip"
        NDK_SHA1="53af80a1cce9144025b81c78c8cd556bff42bd0e"
        BT_ZIP="build-tools_r34-linux.zip"
        BT_SHA1="d6d58e0c6925a9e4d9a541e84cd1f405c2f9d2a9"
    elif [[ "$HOST_OS" == "Darwin" ]]; then
        NDK_ZIP="android-ndk-r25c-darwin.zip"
        NDK_SHA1="75717f3473973c3630e772ec916de380157a593a"
        BT_ZIP="build-tools_r34-macosx.zip"
        BT_SHA1="00e1301387028f33753e38274401694e1a27c62f"
    else
        echo "ERROR: Unsupported host OS $HOST_OS for auto Android toolchain bootstrap" >&2
        exit 1
    fi

    if [[ ! -f "$SDK/platforms/android-34/android.jar" ]]; then
        bootstrap_google_zip "platform-34-ext7_r03.zip" "1f2e9478d6a7601425ceaa553311dc43191f103d"
        unzip -qo "$BUILD/downloads/platform-34-ext7_r03.zip" -d "$SDK/platforms"
    fi
    if [[ ! -x "$SDK/build-tools/34.0.0/aapt2" ]]; then
        bootstrap_google_zip "$BT_ZIP" "$BT_SHA1"
        rm -rf "$SDK/build-tools/_stage" "$SDK/build-tools/34.0.0"
        mkdir -p "$SDK/build-tools/_stage"
        unzip -qo "$BUILD/downloads/$BT_ZIP" -d "$SDK/build-tools/_stage"
        STAGE_SUB="$(find "$SDK/build-tools/_stage" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
        mv "$STAGE_SUB" "$SDK/build-tools/34.0.0"
        rm -rf "$SDK/build-tools/_stage"
    fi
    if [[ ! -f "$SDK/ndk/25.2.9519653/build/cmake/android.toolchain.cmake" ]]; then
        bootstrap_google_zip "$NDK_ZIP" "$NDK_SHA1"
        rm -rf "$SDK/ndk/_stage" "$SDK/ndk/25.2.9519653"
        mkdir -p "$SDK/ndk/_stage"
        unzip -qo "$BUILD/downloads/$NDK_ZIP" -d "$SDK/ndk/_stage"
        STAGE_NDK="$(find "$SDK/ndk/_stage" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
        mv "$STAGE_NDK" "$SDK/ndk/25.2.9519653"
        rm -rf "$SDK/ndk/_stage"
    fi
    NDK="$SDK/ndk/25.2.9519653"
    BT="$SDK/build-tools/34.0.0"
    PLATFORM_JAR="$SDK/platforms/android-34/android.jar"
fi

# 2. Optional paired iPhone `chrpk1_<43-char-base64url>` X25519 public key token (file path or literal token)
if [[ -n "${ROKID_IPHONE_PUBLIC_KEY:-}" ]]; then
    if [[ -f "$ROKID_IPHONE_PUBLIC_KEY" ]]; then
        TOKEN="$(tr -d '[:space:]' < "$ROKID_IPHONE_PUBLIC_KEY")"
    elif [[ "$ROKID_IPHONE_PUBLIC_KEY" == chrpk1_* ]]; then
        TOKEN="$(printf '%s' "$ROKID_IPHONE_PUBLIC_KEY" | tr -d '[:space:]')"
    else
        echo "ERROR: ROKID_IPHONE_PUBLIC_KEY file not found and not a chrpk1_ token: $ROKID_IPHONE_PUBLIC_KEY" >&2
        exit 1
    fi
    if ! python3 - "$TOKEN" <<'PY'
import base64, re, sys
tok = sys.argv[1]
if not re.fullmatch(r"chrpk1_[A-Za-z0-9_-]{43}", tok):
    sys.exit(1)
try:
    raw = base64.urlsafe_b64decode(tok[7:] + "=")
except Exception:
    sys.exit(1)
if len(raw) != 32 or not any(b != 0 for b in raw):
    sys.exit(1)
if base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=") != tok[7:]:
    sys.exit(1)
PY
    then
        echo "ERROR: ROKID_IPHONE_PUBLIC_KEY must contain a valid non-zero 32-byte X25519 chrpk1_<43-char-base64url> token" >&2
        exit 1
    fi
    printf '%s' "$TOKEN" > "$BUILD/assets/rokid-iphone.chrpk"
else
    rm -f "$BUILD/assets/rokid-iphone.chrpk"
fi

for candidate in yolo11n yolo11m; do
    if [[ "$candidate" != "$MODEL" ]]; then
        rm -f "$BUILD/assets/$candidate.ncnn.param" "$BUILD/assets/$candidate.ncnn.bin"
    fi
done

# 3. Fetch & SHA-256 verify public Chronos v0.8.0 Android SDK + Rokid Glass3 SDK + ncnn + YOLO11
rm -f "$BUILD"/jars/*.jar
while read -r digest url; do
    [[ -n "${digest:-}" && -n "${url:-}" ]] || continue
    fname="${url##*/}"
    dst="$BUILD/downloads/$fname"
    case "$fname" in
        yolo11*.ncnn.*)
            [[ "$fname" == "$MODEL".ncnn.* ]] || continue
            ;;
    esac
    if [[ ! -f "$dst" ]]; then
        echo "[fetch] $url"
        curl --fail --location --silent --show-error --retry 3 "$url" -o "$dst.part"
        mv "$dst.part" "$dst"
    fi
    actual="$(sha256_file "$dst")"
    [[ "$actual" == "$digest" ]] || {
        echo "ERROR: SHA-256 mismatch on $fname (expected $digest, got $actual)" >&2
        exit 1
    }
    case "$fname" in
        chronos-sdk-v0.8.0-android-arm64-v8a.tar.gz)
            rm -rf "$BUILD/chronos-sdk"
            mkdir -p "$BUILD/chronos-sdk"
            tar -xzf "$dst" -C "$BUILD/chronos-sdk"
            ;;
        r8-*.jar)
            ;; # host dex compiler only
        *.aar)
            name="$(basename "$dst" .aar)"
            unzip -p "$dst" classes.jar > "$BUILD/jars/$name.jar"
            ;;
        *.jar)
            cp "$dst" "$BUILD/jars/"
            ;;
        *.param|*.bin)
            cp "$dst" "$BUILD/assets/"
            ;;
        *.zip)
            unzip -qo "$dst" '*/arm64-v8a/*' -d "$BUILD/ncnn"
            ;;
    esac
done < <(cat "$APP/dependencies.lock" "$APP/yolo11m.lock")

CHRONOS_SDK="$BUILD/chronos-sdk/chronos-sdk-v0.8.0-android-arm64-v8a"
[[ -f "$CHRONOS_SDK/include/chronos_learn.h" && -f "$CHRONOS_SDK/lib/libchronos_learn.so" ]] || {
    echo "ERROR: Public Chronos v0.8.0 Android SDK missing chronos_learn.h or libchronos_learn.so" >&2
    exit 1
}

NCNN="$BUILD/ncnn/ncnn-20261020-android-shared/arm64-v8a"

# 4. Native C++17 NDK compilation against public `chronos_learn.h` + `libchronos_learn.so`
cmake -S "$APP" -B "$BUILD/cmake" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
    -DANDROID_STL=c++_static \
    -DANDROID_ABI=arm64-v8a \
    -DANDROID_PLATFORM=android-29 \
    -DCHRONOS_ANDROID_SDK="$CHRONOS_SDK" \
    -DNCNN_ANDROID="$NCNN" \
    -DROKID_YOLO_MODEL="$MODEL"

cmake --build "$BUILD/cmake" --target rokid_vision --parallel 8

rm -f "$BUILD"/libs/lib/arm64-v8a/*.so
cp "$CHRONOS_SDK/lib/libchronos_learn.so" \
   "$NCNN/lib/libncnn.so" \
   "$BUILD/cmake/librokid_vision.so" \
   "$BUILD/libs/lib/arm64-v8a/"

STRIP_BIN="$(find "$NDK/toolchains/llvm/prebuilt" -name llvm-strip | head -n 1)"
"$STRIP_BIN" --strip-unneeded "$BUILD/libs/lib/arm64-v8a/librokid_vision.so"

READOBJ_BIN="$(find "$NDK/toolchains/llvm/prebuilt" -name llvm-readobj | head -n 1)"
if [[ -n "$READOBJ_BIN" ]]; then
    DYN_DEPS="$("$READOBJ_BIN" --dynamic-table "$BUILD/libs/lib/arm64-v8a/librokid_vision.so")"
    echo "$DYN_DEPS" | grep -q "libchronos_learn.so" || {
        echo "ERROR: librokid_vision.so did not link public libchronos_learn.so" >&2
        exit 1
    }
fi

# 5. Java + D8 + aapt2 + zipalign + apksigner APK packaging
rm -rf "$BUILD/objects" "$BUILD/dex"
mkdir -p "$BUILD/objects" "$BUILD/dex"

javac -encoding UTF-8 -source 8 -target 8 -Xlint:-options \
    -cp "$PLATFORM_JAR:$BUILD/jars/*" \
    -d "$BUILD/objects" \
    "$APP"/src/com/atomgradient/rokidvision/*.java

jar cf "$BUILD/app.jar" -C "$BUILD/objects" .

java -cp "$BUILD/downloads/r8-8.7.18.jar" com.android.tools.r8.D8 \
    --release --min-api 29 --lib "$PLATFORM_JAR" \
    --output "$BUILD/dex" \
    "$BUILD/app.jar" "$BUILD"/jars/*.jar \
    > "$BUILD/d8.log" 2>&1 || { head -n 24 "$BUILD/d8.log" >&2; exit 1; }

"$BT/aapt2" link -I "$PLATFORM_JAR" \
    --manifest "$APP/AndroidManifest.xml" \
    -A "$BUILD/assets" \
    --min-sdk-version 29 --target-sdk-version 32 \
    --version-code 800 --version-name 0.8.0 \
    -o "$BUILD/out/base.apk"

python3 - "$BUILD/out/base.apk" "$BUILD/dex" "$BUILD/libs" <<'PY'
from pathlib import Path
import sys, zipfile

apk_path = Path(sys.argv[1])
dex_dir = Path(sys.argv[2])
libs_dir = Path(sys.argv[3])

with zipfile.ZipFile(apk_path, "a") as zf:
    for dex in sorted(dex_dir.glob("classes*.dex")):
        zf.write(dex, dex.name, compress_type=zipfile.ZIP_STORED)
    for so in sorted(libs_dir.rglob("*.so")):
        rel = so.relative_to(libs_dir).as_posix()
        zf.write(so, rel, compress_type=zipfile.ZIP_DEFLATED)
PY

"$BT/zipalign" -f -p 4 "$BUILD/out/base.apk" "$BUILD/out/aligned.apk"

if [[ -n "${ANDROID_DEBUG_KEYSTORE:-}" ]]; then
    KEYS="$ANDROID_DEBUG_KEYSTORE"
elif [[ -f "$HOME/.android/debug.keystore" ]]; then
    KEYS="$HOME/.android/debug.keystore"
else
    KEYS="$BUILD/debug.keystore"
    if [[ ! -f "$KEYS" ]]; then
        keytool -genkeypair -noprompt \
            -keystore "$KEYS" -storepass android \
            -alias androiddebugkey -keypass android \
            -keyalg RSA -keysize 2048 -validity 10000 \
            -dname "CN=Android Debug,O=Android,C=US" >/dev/null 2>&1
    fi
fi

"$BT/apksigner" sign \
    --ks "$KEYS" --ks-key-alias androiddebugkey --ks-pass pass:android \
    --out "$BUILD/out/rokid-vision.apk" "$BUILD/out/aligned.apk"
"$BT/apksigner" verify "$BUILD/out/rokid-vision.apk"

echo "[android] Verified APK (Chronos v0.8.0 arm64-v8a): $BUILD/out/rokid-vision.apk"
