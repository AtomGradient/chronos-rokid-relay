#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
# Copyright (c) 2026 AtomGradient. All rights reserved.
"""Anonymous Hugging Face / ModelScope model fetch helper with verified local shard hard-linking (`os.link`).

Downloads `manifest.json`, config/tokenizer files, and companion files anonymously
from public endpoints (`https://huggingface.co/AtomGradient/<slug>/resolve/main/...` by default,
`https://modelscope.cn/models/AtomGradIent/<slug>/resolve/main/...` when `CHRONOS_MODEL_MIRROR=modelscope`,
or an explicit `CHRONOS_MODEL_BASE_URL`) while verifying every file's SHA-256 against `manifest.json`.
If local caches (`~/.cache/chronos/models`, `~/.cache/huggingface/hub`, `~/.cache/modelscope/hub`,
or `--reuse-weights-from <dir>`) already hold a `.safetensors` shard matching the remote manifest's
exact byte size and SHA-256, it creates an `os.link` hard-link (zero bandwidth waste, zero file
duplication, zero symlinks).
"""
from __future__ import annotations

import argparse
from collections.abc import Mapping
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import urllib.error
import urllib.parse
import urllib.request

HF_BASE_URL = "https://huggingface.co/AtomGradient"
HF_BASE = HF_BASE_URL
MODELSCOPE_BASE_URL = "https://modelscope.cn/models/AtomGradIent"
DEFAULT_RELEASE_BASE = "https://github.com/AtomGradient/chronos-kit/releases/download/v0.8.0"
V9EK_URL = f"{DEFAULT_RELEASE_BASE}/chronos_epistemic_fast_kernel.v9ek"
V9EK_FILENAME = "chronos_epistemic_fast_kernel.v9ek"
EXPECTED_V9EK_BYTES = 1733912
EXPECTED_V9EK_SHA256 = "b5df2e663a0bc0be5952cfc28a9c7ed97b693e4a79e329679174074bd1ccb2da"
V9EK_SHA256 = EXPECTED_V9EK_SHA256
V9EK_MAGIC = b"V9EK"

_SAFE_HOST_RE = re.compile(r"^[A-Za-z0-9.-]+(?::[1-9][0-9]{0,4})?$")
_LOOPBACK_HOST_RE = re.compile(r"^(?:127\.0\.0\.1|localhost)(?::[1-9][0-9]{0,4})?$")
_PRIVATE_IPV4_RE = re.compile(
    r"^(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}"
    r"|192\.168\.\d{1,3}\.\d{1,3}"
    r"|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3}"
    r"|169\.254\.\d{1,3}\.\d{1,3})$"
)


def validate_model_base_url(raw_url: str) -> str:
    trimmed = str(raw_url).strip().rstrip("/")
    if not trimmed or len(trimmed) > 512 or any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in trimmed):
        raise ValueError("CHRONOS_MODEL_BASE_URL must be a non-empty URL <= 512 chars")
    parsed = urllib.parse.urlsplit(trimmed)
    if parsed.username or parsed.password or "@" in parsed.netloc or parsed.query or parsed.fragment:
        raise ValueError("CHRONOS_MODEL_BASE_URL must not contain credentials, query, or fragment")
    hostname = (parsed.hostname or "").lower()
    if not hostname or _PRIVATE_IPV4_RE.match(hostname):
        raise ValueError("CHRONOS_MODEL_BASE_URL host is invalid or a private LAN IP")
    if parsed.scheme == "https":
        if not _SAFE_HOST_RE.match(parsed.netloc):
            raise ValueError("CHRONOS_MODEL_BASE_URL has an invalid https host")
        return trimmed
    if parsed.scheme == "http":
        if not _LOOPBACK_HOST_RE.match(parsed.netloc):
            raise ValueError("http:// CHRONOS_MODEL_BASE_URL is only allowed for loopback (127.0.0.1 / localhost)")
        return trimmed
    raise ValueError("CHRONOS_MODEL_BASE_URL must use https:// or loopback http://")


def resolve_model_base_url(env: Mapping[str, str] | None = None) -> tuple[str, str, bool]:
    env_map = os.environ if env is None else env
    explicit_base = env_map.get("CHRONOS_MODEL_BASE_URL", "").strip()
    if explicit_base:
        return validate_model_base_url(explicit_base), "custom_base_url", True
    raw_mirror = env_map.get("CHRONOS_MODEL_MIRROR", "").strip()
    mirror = raw_mirror.lower() if raw_mirror else "huggingface"
    if mirror == "huggingface":
        return HF_BASE_URL, "huggingface", False
    if mirror == "modelscope":
        return MODELSCOPE_BASE_URL, "modelscope", False
    raise ValueError(
        f"Unsupported CHRONOS_MODEL_MIRROR={raw_mirror!r} (expected 'huggingface' or 'modelscope')"
    )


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
    req = urllib.request.Request(url, headers={"User-Agent": "chronos-rokid-relay-fetcher/0.8.0"})
    with urllib.request.urlopen(req, timeout=180) as resp, tmp.open("wb") as out:
        shutil.copyfileobj(resp, out)
    os.replace(tmp, dst)


def is_valid_v9ek_file(path: Path) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    try:
        if path.stat().st_size != EXPECTED_V9EK_BYTES:
            return False
        with path.open("rb") as fh:
            if fh.read(4) != V9EK_MAGIC:
                return False
        return sha256_file(path) == EXPECTED_V9EK_SHA256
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


def fetch_model(
    slug_or_id: str,
    cache_root: Path,
    weight_donor_roots: list[Path],
    *,
    env: Mapping[str, str] | None = None,
) -> None:
    env_map = os.environ if env is None else env
    base_url, _mirror_name, is_custom_base = resolve_model_base_url(env_map)
    slug = slug_or_id.split("/")[-1]
    if not slug or slug in (".", ".."):
        raise ValueError(f"Invalid model identifier: {slug_or_id!r}")
    dest_dir = cache_root / slug
    dest_dir.mkdir(parents=True, exist_ok=True)
    dst_dev = dest_dir.stat().st_dev

    file_url_template = f"{base_url}/{slug}/resolve/main/{{filename}}"
    mf_url = file_url_template.format(filename="manifest.json")
    mf_dst = dest_dir / "manifest.json"
    print(f"[fetch] Anonymous GET {mf_url}")
    try:
        download_url(mf_url, mf_dst)
    except urllib.error.HTTPError as err:
        err_code = err.code
        err.close()
        if is_custom_base and err_code == 404:
            file_url_template = f"{base_url}/{slug}/{{filename}}"
            mf_url = file_url_template.format(filename="manifest.json")
            print(f"[fetch] Anonymous GET {mf_url}")
            download_url(mf_url, mf_dst)
        else:
            raise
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

        is_large_weight = rel_name.endswith((".safetensors", ".bin", ".v9rk", ".v9pp"))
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
            f_url = file_url_template.format(filename=rel_name)
            print(f"  [pull] {rel_name} <- {f_url}")
            download_url(f_url, target)
            actual = sha256_file(target)
            if actual != expected_sha:
                target.unlink(missing_ok=True)
                raise RuntimeError(f"SHA-256 mismatch on {rel_name}: expected {expected_sha}, got {actual}")

    v9ek_dst = cache_root / V9EK_FILENAME
    if not is_valid_v9ek_file(v9ek_dst):
        rel_base = env_map.get("CHRONOS_RELEASE_BASE_URL", "").strip()
        eff_v9ek_url = f"{validate_model_base_url(rel_base)}/{V9EK_FILENAME}" if rel_base else V9EK_URL
        print(f"[fetch] Anonymous GET {eff_v9ek_url}")
        download_url(eff_v9ek_url, v9ek_dst)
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
    model_v9pp = dest_dir / "chronos_polarity_port.v9pp"
    v9pp_note = f", v9pp={model_v9pp.stat().st_size} B" if model_v9pp.is_file() else ""
    print(f"[ready] {slug} staged at {dest_dir} (v9ek={model_v9ek.stat().st_size} B{v9pp_note})")


def main() -> int:
    ap = argparse.ArgumentParser(description="Anonymous Chronos v0.8.0 model fetcher")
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
            Path.home() / ".cache" / "modelscope" / "hub",
        ):
            resolved_std = std_cache.expanduser().resolve()
            if resolved_std != cache_root and resolved_std not in donors:
                donors.append(resolved_std)
    for m in args.model:
        fetch_model(m, cache_root, donors)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
