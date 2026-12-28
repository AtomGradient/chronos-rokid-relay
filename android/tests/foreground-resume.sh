#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
# Copyright (c) 2026 AtomGradient. All rights reserved.

set -euo pipefail
: "${ANDROID_SERIAL:?Select the paired Glass3 first}"
device() { adb -s "$ANDROID_SERIAL" shell "$@"; }
[[ "$(device getprop ro.rokid.product.model | tr -d '\r')" == "RG-Glass3" ]]
package="com.atomgradient.rokidvision"
activity="$package/.VisionActivity"
home_component=$(device cmd package resolve-activity --brief --user 0 -a android.intent.action.MAIN \
    -c android.intent.category.HOME | tail -n 1 | tr -d '\r')
home_package=${home_component%%/*}
[[ -n "$home_package" && "$home_package" != "$package" ]]

wait_for_activity() {
    local expected=$1 focus
    for _ in {1..20}; do
        focus=$(device dumpsys activity activities | awk '/topResumedActivity=/ && !seen {print; seen=1}')
        [[ "$focus" != *"$expected"* ]] || return 0
        sleep 0.3
    done
    echo "Timed out waiting for $expected" >&2
    return 1
}
open_memory() {
    device am start -W -a android.intent.action.MAIN -c android.intent.category.LAUNCHER \
        -n "$activity" >/dev/null
    wait_for_activity "$activity"
}
device input keyevent KEYCODE_WAKEUP
open_memory
initial_pid=$(device pidof "$package" | tr -d '\r')
[[ "$initial_pid" =~ ^[0-9]+$ ]]

for _ in {1..3}; do
    device input keyevent KEYCODE_SLEEP
    for _ in {1..15}; do
        power=$(device dumpsys power | awk '/mWakefulness=/ && !seen {print; seen=1}')
        [[ "$power" != *Asleep* ]] || break
        sleep 0.3
    done
    [[ "$power" == *Asleep* ]]
    device input keyevent KEYCODE_WAKEUP
    wait_for_activity "$activity"
    device input keyevent KEYCODE_BACK
    wait_for_activity "$home_package/"
    open_memory
done
sleep 20
device input keyevent KEYCODE_WAKEUP
wait_for_activity "$activity"
[[ "$(device pidof "$package" | tr -d '\r')" == "$initial_pid" ]]
service=$(device dumpsys activity services "$package/.PeerSyncService")
[[ "$service" == *"isForeground=true"* ]]
printf '%s\n' 'Three sleep/wake and exit/reopen cycles passed; process and foreground relay remained alive.'
