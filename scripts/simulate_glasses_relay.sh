#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2026 AtomGradient. All rights reserved.
#
# One-click glasses-free cross-device encrypted Portable Bundle relay simulation:
#   1. Anonymously fetches the specified Chronos v0.6.17 LLM + `.v9rk` + `.v9ek`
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

CLI_CMD=(swift run --package-path "$ROOT" -c release chronos-rokid-relay-cli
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
