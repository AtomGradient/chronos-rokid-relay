#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
# Copyright (c) 2026 AtomGradient. All rights reserved.
#
# One-click glasses-free cross-device encrypted Portable Bundle relay simulation:
#   1. Anonymously fetches the specified Chronos v0.8.0 LLM + `.v9rk` + `.v9ek` (+ optional `.v9pp`)
#      (automatically reusing verified local `.safetensors` shards via `os.link`).
#   2. Runs the 5-Act Lightweight Wearable Capture -> X25519 Portable Bundle -> Apple Metal Semantic Memory Indexing
#      spatial memory relay & No personal memory used (Privacy Protected) verification strictly single-process serial.

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

MODEL="AtomGradient/Qwen3.5-Chronos-0.8B-4bit"
SECOND_MODEL=""
CACHE_DIR="$ROOT/.models"
WORK_DIR=""
EXTRA_FETCH_ARGS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --model)
            MODEL="$2"
            shift 2
            ;;
        --second-model)
            SECOND_MODEL="$2"
            shift 2
            ;;
        --cache-dir)
            CACHE_DIR="$2"
            shift 2
            ;;
        --work-dir)
            WORK_DIR="$2"
            shift 2
            ;;
        --reuse-weights-from)
            EXTRA_FETCH_ARGS+=("--reuse-weights-from" "$2")
            shift 2
            ;;
        --no-local-cache)
            EXTRA_FETCH_ARGS+=("--no-local-cache")
            shift
            ;;
        -h|--help)
            echo "Usage: ./scripts/simulate_glasses_relay.sh [--model <id>] [--second-model <id>] [--cache-dir <dir>] [--work-dir <dir>] [--reuse-weights-from <dir>]"
            exit 0
            ;;
        *)
            echo "ERROR: Unknown option $1" >&2
            exit 2
            ;;
    esac
done

FETCH_CMD=(python3 "$ROOT/scripts/fetch_models.py" --model "$MODEL" --cache-dir "$CACHE_DIR")
if [[ -n "$SECOND_MODEL" ]]; then
    FETCH_CMD+=(--model "$SECOND_MODEL")
fi
if [[ ${#EXTRA_FETCH_ARGS[@]} -gt 0 ]]; then
    FETCH_CMD+=("${EXTRA_FETCH_ARGS[@]}")
fi
"${FETCH_CMD[@]}"

EXPECTED_V9EK_SHA256="b5df2e663a0bc0be5952cfc28a9c7ed97b693e4a79e329679174074bd1ccb2da"
V9EK_PATH="$CACHE_DIR/chronos_epistemic_fast_kernel.v9ek"
if [[ ! -f "$V9EK_PATH" ]]; then
    echo "ERROR: Missing expected v9ek kernel at $V9EK_PATH" >&2
    exit 1
fi
ACTUAL_V9EK_SHA256="$(shasum -a 256 "$V9EK_PATH" | awk '{print $1}')"
if [[ "$ACTUAL_V9EK_SHA256" != "$EXPECTED_V9EK_SHA256" ]]; then
    echo "ERROR: v9ek SHA-256 mismatch at $V9EK_PATH (expected $EXPECTED_V9EK_SHA256, got $ACTUAL_V9EK_SHA256)" >&2
    exit 1
fi

SWIFT_RUN_FLAGS=()
if swift run --help 2>&1 | grep -q -- '--build-system'; then
    SWIFT_RUN_FLAGS+=(--build-system native)
fi

CLI_CMD=(swift run "${SWIFT_RUN_FLAGS[@]+"${SWIFT_RUN_FLAGS[@]}"}" --package-path "$ROOT" -c release chronos-rokid-relay-cli
    --simulate-relay
    --model "$MODEL"
    --cache-dir "$CACHE_DIR")
if [[ -n "$SECOND_MODEL" ]]; then
    CLI_CMD+=(--second-model "$SECOND_MODEL")
fi
if [[ -n "$WORK_DIR" ]]; then
    CLI_CMD+=(--work-dir "$WORK_DIR")
fi

"${CLI_CMD[@]}"
