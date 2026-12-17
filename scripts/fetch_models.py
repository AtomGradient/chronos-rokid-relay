#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2026 AtomGradient. All rights reserved.
"""Anonymous Hugging Face model fetch helper with verified local shard hard-linking (`os.link`).

Downloads `manifest.json`, config/tokenizer files, `.v9rk`, and shared `.v9ek` anonymously
from public endpoints (`https://huggingface.co/AtomGradient/<slug>/resolve/main/...` and
`https://github.com/AtomGradient/chronos-kit/releases/download/v0.6.16/...`) while verifying
every file's SHA-256 against `manifest.json`. If local caches (`~/.cache/chronos/models`,
`~/.cache/huggingface/hub`, or `--reuse-weights-from <dir>`) already hold a `.safetensors`
shard matching the remote manifest's exact byte size and SHA-256, it creates an `os.link`
hard-link (zero bandwidth waste, zero file duplication, zero symlinks).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import urllib.request

HF_BASE = "https://huggingface.co/AtomGradient"
V9EK_URL = "https://github.com/AtomGradient/chronos-kit/releases/download/v0.6.16/chronos_epistemic_fast_kernel.v9ek"
V9EK_FILENAME = "chronos_epistemic_fast_kernel.v9ek"
V9EK_SHA256 = "0ee1ae50282c37e76560b8eeff2a2c7b8f4e5ee6c3c0e395403d272f5144113c"
V9EK_MAGIC = b"V9EK"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def download_url(url: str, dst: Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.is_symlink():
        dst.unlink()
    tmp = dst.with_name(f".{dst.name}.tmp.{os.getpid()}")
    req = urllib.request.Request(url, headers={"User-Agent": "chronos-rokid-relay-fetcher/0.6.16"})
    with urllib.request.urlopen(req, timeout=180) as resp, tmp.open("wb") as out:
        shutil.copyfileobj(resp, out)
    os.replace(tmp, dst)


def is_valid_v9ek_file(path: Path) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    try:
        if path.stat().st_size < 1024:
            return False
        with path.open("rb") as fh:
            if fh.read(4) != V9EK_MAGIC:
                return False
        return sha256_file(path) == V9EK_SHA256
    except OSError:
        return False


def find_local_matching_shard(
    roots: list[Path],
    slug: str,
    rel_name: str,
    expected_sha256: str,
    expected_bytes: int | None,
    dst_parent_dev: int,
) -> Path | None:
    filename = Path(rel_name).name
    slug_aliases = [slug]
    alt_slug = slug.replace("-Chronos-", "-")
    if alt_slug != slug:
        slug_aliases.append(alt_slug)

    fast_candidates: list[Path] = []
    for root in roots:
        if not root.exists():
            continue
        for alias in slug_aliases:
            fast_candidates.append(root / alias / rel_name)
            fast_candidates.append(root / alias / filename)
            fast_candidates.append(root / f"models--AtomGradient--{alias}" / "blobs" / expected_sha256)
        fast_candidates.append(root / "blobs" / expected_sha256)
        fast_candidates.extend(sorted(root.glob(f"models--*/blobs/{expected_sha256}")))

    checked: set[Path] = set()

    def _verify(cand: Path) -> Path | None:
        try:
            real = cand.resolve(strict=True)
        except OSError:
            return None
        if real in checked or not real.is_file():
            return None
        checked.add(real)
        try:
            st = real.stat()
        except OSError:
            return None
        if st.st_dev != dst_parent_dev:
            return None
        if expected_bytes is not None and expected_bytes > 0 and st.st_size != expected_bytes:
            return None
        if sha256_file(real) == expected_sha256:
            return real
        return None

    for fc in fast_candidates:
        hit = _verify(fc)
        if hit is not None:
            return hit

    for root in roots:
        if not root.exists():
            continue
        if root.name == "hub" and ((root / "blobs").is_dir() or any(root.glob("models--*"))):
            continue
        for cand in root.rglob(filename):
            hit = _verify(cand)
            if hit is not None:
                return hit
    return None


def resolve_safe_relpath(dest_dir: Path, rel_name: str) -> Path:
    rel_path = Path(rel_name)
    if rel_path.is_absolute() or ".." in rel_path.parts:
        raise ValueError(f"Unsafe relative path in manifest: {rel_name!r}")
    resolved_base = dest_dir.resolve()
    target = (resolved_base / rel_path).resolve(strict=False)
    if target != resolved_base and resolved_base not in target.parents:
        raise ValueError(f"Path escapes destination directory: {rel_name!r}")
    return dest_dir / rel_path


def fetch_model(slug_or_id: str, cache_root: Path, weight_donor_roots: list[Path]) -> None:
    slug = slug_or_id.split("/")[-1]
    if not slug or slug in (".", ".."):
        raise ValueError(f"Invalid model identifier: {slug_or_id!r}")
    dest_dir = cache_root / slug
    dest_dir.mkdir(parents=True, exist_ok=True)
    dst_dev = dest_dir.stat().st_dev

    mf_url = f"{HF_BASE}/{slug}/resolve/main/manifest.json"
    mf_dst = dest_dir / "manifest.json"
    print(f"[fetch] Anonymous GET {mf_url}")
    download_url(mf_url, mf_dst)
    manifest = json.loads(mf_dst.read_text(encoding="utf-8"))

    files = manifest.get("files", [])
    items: list[tuple[str, str, int | None]] = []
    if isinstance(files, list):
        for entry in files:
            name = entry.get("name") or entry.get("path") or entry.get("filename")
            sha = (entry.get("sha256") or "").strip().lower()
            raw_bytes = entry.get("bytes") if isinstance(entry.get("bytes"), int) else None
            if name and sha:
                items.append((str(name), sha, raw_bytes))
    elif isinstance(files, dict):
        for name, meta in files.items():
            sha = (meta.get("sha256") if isinstance(meta, dict) else str(meta)).strip().lower()
            raw_bytes = (meta.get("bytes") if isinstance(meta, dict) and isinstance(meta.get("bytes"), int) else None)
            if name and sha:
                items.append((str(name), sha, raw_bytes))

    if not items:
        raise RuntimeError(f"No verifiable files found in {mf_url}")

    for rel_name, expected_sha, expected_bytes in items:
        target = resolve_safe_relpath(dest_dir, rel_name)
        if target.is_file() and not target.is_symlink() and sha256_file(target) == expected_sha:
            print(f"  [hit]  {rel_name} (SHA-256 verified)")
            continue

        is_large_weight = rel_name.endswith(".safetensors") or rel_name.endswith(".bin")
        donor = (
            find_local_matching_shard(
                weight_donor_roots,
                slug,
                rel_name,
                expected_sha,
                expected_bytes,
                dst_dev,
            )
            if is_large_weight
            else None
        )
        if donor is not None and donor != target.resolve(strict=False):
            target.parent.mkdir(parents=True, exist_ok=True)
            if target.exists() or target.is_symlink():
                target.unlink()
            os.link(donor, target)
            assert sha256_file(target) == expected_sha
            print(f"  [link] {rel_name} <- os.link verified ({expected_sha[:12]}...)")
        else:
            f_url = f"{HF_BASE}/{slug}/resolve/main/{rel_name}"
            print(f"  [pull] {rel_name} <- {f_url}")
            download_url(f_url, target)
            actual = sha256_file(target)
            if actual != expected_sha:
                target.unlink(missing_ok=True)
                raise RuntimeError(f"SHA-256 mismatch on {rel_name}: expected {expected_sha}, got {actual}")

    v9ek_dst = cache_root / V9EK_FILENAME
    if not is_valid_v9ek_file(v9ek_dst):
        print(f"[fetch] Anonymous GET {V9EK_URL}")
        download_url(V9EK_URL, v9ek_dst)
        if not is_valid_v9ek_file(v9ek_dst):
            v9ek_dst.unlink(missing_ok=True)
            raise RuntimeError(f"Downloaded {V9EK_FILENAME} failed V9EK SHA-256 validation")
    model_v9ek = dest_dir / V9EK_FILENAME
    if not is_valid_v9ek_file(model_v9ek):
        if model_v9ek.exists() or model_v9ek.is_symlink():
            model_v9ek.unlink()
        try:
            os.link(v9ek_dst, model_v9ek)
        except OSError:
            shutil.copy2(v9ek_dst, model_v9ek)
    print(f"[ready] {slug} staged at {dest_dir} (v9ek={model_v9ek.stat().st_size} B)")


def main() -> int:
    ap = argparse.ArgumentParser(description="Anonymous Chronos v0.6.16 model fetcher")
    ap.add_argument("--model", action="append", required=True, help="Model ID or slug (repeatable)")
    ap.add_argument("--cache-dir", default=str(Path.home() / ".cache" / "chronos" / "models"))
    ap.add_argument(
        "--reuse-weights-from",
        action="append",
        default=[],
        help="Optional local cache directory to hard-link verified .safetensors shards from",
    )
    ap.add_argument(
        "--no-local-cache",
        action="store_true",
        help="Disable automatic ~/.cache weight shard hard-link reuse",
    )
    args = ap.parse_args()

    cache_root = Path(args.cache_dir).expanduser().resolve()
    donors = [Path(p).expanduser().resolve() for p in args.reuse_weights_from]
    if not args.no_local_cache:
        for std_cache in (
            Path.home() / ".cache" / "chronos" / "models",
            Path.home() / ".cache" / "huggingface" / "hub",
        ):
            resolved_std = std_cache.expanduser().resolve()
            if resolved_std != cache_root and resolved_std not in donors:
                donors.append(resolved_std)
    for m in args.model:
        fetch_model(m, cache_root, donors)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
