#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
# Copyright (c) 2026 AtomGradient. All rights reserved.
#
# Builds the RokidPeer iOS 18.0+ companion app (`arm64-apple-ios18.0`) against public SwiftPM
# `https://github.com/AtomGradient/chronos-kit.git` (`0.8.0`).
#
# Uses `xcrun --sdk iphoneos` + SwiftPM cross-compilation directly against the `ios-arm64` slices
# of `ChronosLearnKit.xcframework` and `ChronosInferKit.xcframework` (works cleanly on headless CI
# and Macs without iOS Simulator runtimes installed).
#
# - Cleanroom / CI verification mode (default when IOS_PROFILE is unset):
#   Compiles & links `RokidPeer.app` (`Mach-O 64-bit executable arm64`, platform `IOS`) unsigned.
# - Physical iPhone deployment mode (when IOS_PROFILE=/path/to/dev.mobileprovision is set):
#   Embeds the provisioning profile and signs `RokidPeer.app` with `codesign --verify --strict`.

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
OUT="${ROKID_IOS_BUILD_DIR:-$ROOT/.build-ios}"
SPM_SCRATCH="$OUT/spm"
IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
mkdir -p "$OUT"

SWIFT_BUILD_FLAGS=()
if swift build --help 2>&1 | grep -q -- '--build-system'; then
    SWIFT_BUILD_FLAGS+=(--build-system native)
fi
if [[ -n "${CHRONOS_SPM_CACHE_PATH:-}" ]]; then
    SWIFT_BUILD_FLAGS+=(--cache-path "$CHRONOS_SPM_CACHE_PATH")
fi

swift build \
    "${SWIFT_BUILD_FLAGS[@]+"${SWIFT_BUILD_FLAGS[@]}"}" \
    --package-path "$ROOT" \
    --scratch-path "$SPM_SCRATCH" \
    -c release \
    --triple arm64-apple-ios18.0 \
    --sdk "$IOS_SDK" \
    -Xswiftc -sdk -Xswiftc "$IOS_SDK" \
    -Xcc -isysroot -Xcc "$IOS_SDK" \
    -Xlinker -syslibroot -Xlinker "$IOS_SDK" \
    --product RokidPeer

BIN_DIR="$(swift build \
    "${SWIFT_BUILD_FLAGS[@]+"${SWIFT_BUILD_FLAGS[@]}"}" \
    --package-path "$ROOT" \
    --scratch-path "$SPM_SCRATCH" \
    -c release \
    --triple arm64-apple-ios18.0 \
    --sdk "$IOS_SDK" \
    --show-bin-path)"

BUILT_BIN="$BIN_DIR/RokidPeer"
[[ -f "$BUILT_BIN" ]] || { echo "ERROR: Built iOS binary missing at $BUILT_BIN" >&2; exit 1; }

DEST_APP="$OUT/RokidPeer.app"
rm -rf "$DEST_APP"
mkdir -p "$DEST_APP"
cp "$BUILT_BIN" "$DEST_APP/RokidPeer"
chmod +x "$DEST_APP/RokidPeer"

sed -e 's/\$(EXECUTABLE_NAME)/RokidPeer/g' \
    -e 's/\$(PRODUCT_BUNDLE_IDENTIFIER)/com.atomgradient.rokidpeer/g' \
    "$HERE/Info.plist" > "$DEST_APP/Info.plist"
plutil -lint "$DEST_APP/Info.plist" >/dev/null

# Verify Mach-O platform is iOS arm64
OTOOL_INFO="$(xcrun vtool -show-build "$DEST_APP/RokidPeer" 2>/dev/null || file "$DEST_APP/RokidPeer")"
echo "$OTOOL_INFO" | grep -qi "IOS\|arm64" || {
    echo "ERROR: Built binary is not iOS arm64: $OTOOL_INFO" >&2
    exit 1
}

if [[ -n "${IOS_PROFILE:-}" ]]; then
    [[ -f "$IOS_PROFILE" ]] || { echo "ERROR: IOS_PROFILE not found: $IOS_PROFILE" >&2; exit 1; }
    cp "$IOS_PROFILE" "$DEST_APP/embedded.mobileprovision"
    security cms -D -i "$IOS_PROFILE" > "$OUT/profile.plist"
    TEAM="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$OUT/profile.plist")"
    ENT="$OUT/peer-entitlements.plist"
    plutil -create xml1 "$ENT"
    plutil -insert application-identifier -string "$TEAM.com.atomgradient.rokidpeer" "$ENT"
    /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $TEAM" "$ENT"
    plutil -insert get-task-allow -bool YES "$ENT"
    plutil -insert keychain-access-groups -array "$ENT"
    plutil -insert keychain-access-groups.0 -string "$TEAM.com.atomgradient.rokidpeer" "$ENT"
    codesign --force --sign "${IOS_SIGN_IDENTITY:-Apple Development}" \
        --timestamp=none --entitlements "$ENT" --generate-entitlement-der "$DEST_APP"
    codesign --verify --strict "$DEST_APP"
    echo "[ios] Signed physical-device bundle ready: $DEST_APP"
else
    ARCH_INFO="$(file "$DEST_APP/RokidPeer")"
    echo "[ios] Cleanroom iOS 18.0 arm64 Release app bundle verified: $DEST_APP"
    echo "      $ARCH_INFO"
fi
