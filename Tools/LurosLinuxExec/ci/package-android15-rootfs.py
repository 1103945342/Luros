#!/usr/bin/env python3
from __future__ import annotations

"""CI packager for compact Android 15 (API 35, arm64-v8a) Luros runtime rootfs.

Produces `luros-android15-rootfs-arm64.tar.zst` (or `.tar.gz` if zstd absent),
`manifest.json`, and `SHA256SUMS`. Supports sparse images, GPT partitions,
ext4 (`7z`), EROFS (`fsck.erofs`), `.apex` / `.capex` core APEX extraction,
absolute-to-relative guest symlink normalization, High-VA ART overlay, and
zero-network `--self-test`.
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import zipfile

FLAVOR_URLS = {
    "aosp-35": "https://dl.google.com/android/repository/sys-img/android/arm64-v8a-35_r02.zip",
    "google-apis-ps16k-35": "https://dl.google.com/android/repository/sys-img/google_apis/arm64-v8a-ps16k-35_r05.zip",
}

CORE_APEX_PREFIXES = (
    "com.android.runtime",
    "com.android.art",
    "com.android.i18n",
    "com.android.tzdata",
    "com.android.conscrypt",
    "com.android.resolv",
    "com.android.os.statsd",
    "com.android.vndk",
    "com.android.adbd",
)

SPARSE_MAGIC = 0xED26FF3A
EROFS_MAGIC_OFFSET = 1024
EROFS_MAGIC = 0xE0F5E1E2
EXT4_MAGIC_OFFSET = 1080
EXT4_MAGIC = 0xEF53


def resolve_url(url: str, mirror: str | None) -> str:
    prefix = "https://dl.google.com/android/repository/"
    if mirror:
        m = mirror.strip().rstrip("/")
        if m and url.startswith(prefix):
            return f"{m}/{url[len(prefix):]}"
    return url


def run(cmd: list[str], cwd: str | None = None) -> None:
    print(f"+ {' '.join(cmd)}", flush=True)
    subprocess.run(cmd, cwd=cwd, check=True)


def run_capture(cmd: list[str]) -> str:
    return subprocess.check_output(cmd, text=True, errors="replace")


def detect_fs_type(img_path: str) -> str:
    with open(img_path, "rb") as f:
        hdr = f.read(2048)
    if len(hdr) >= EXT4_MAGIC_OFFSET + 2 and struct.unpack_from("<H", hdr, EXT4_MAGIC_OFFSET)[0] == EXT4_MAGIC:
        return "ext4"
    if len(hdr) >= EROFS_MAGIC_OFFSET + 4 and struct.unpack_from("<I", hdr, EROFS_MAGIC_OFFSET)[0] == EROFS_MAGIC:
        return "erofs"
    return "unknown"


def unsparse_image(sparse_path: str, raw_path: str) -> bool:
    with open(sparse_path, "rb") as fin:
        hdr = fin.read(28)
        if len(hdr) < 28:
            return False
        magic, major, minor, file_hdr_sz, chunk_hdr_sz, blk_sz, total_blks, total_chunks, _ = struct.unpack(
            "<IHHHHIIII", hdr
        )
        if magic != SPARSE_MAGIC:
            return False
        print(f"[unsparse] v{major}.{minor} blk_sz={blk_sz} total_blks={total_blks} chunks={total_chunks}", flush=True)
        if file_hdr_sz > 28:
            fin.seek(file_hdr_sz - 28, os.SEEK_CUR)
        with open(raw_path, "wb") as fout:
            for _ in range(total_chunks):
                ch = fin.read(12)
                if len(ch) < 12:
                    raise RuntimeError("truncated sparse chunk header")
                ctype, _res, chunk_sz, total_sz = struct.unpack("<HHII", ch)
                if chunk_hdr_sz > 12:
                    fin.seek(chunk_hdr_sz - 12, os.SEEK_CUR)
                payload_sz = total_sz - chunk_hdr_sz
                if ctype == 0xCAC1:
                    rem = payload_sz
                    while rem > 0:
                        buf = fin.read(min(rem, 4 * 1024 * 1024))
                        if not buf:
                            raise RuntimeError("truncated RAW sparse chunk")
                        fout.write(buf)
                        rem -= len(buf)
                elif ctype == 0xCAC2:
                    pattern = fin.read(4)
                    if payload_sz > 4:
                        fin.seek(payload_sz - 4, os.SEEK_CUR)
                    fill_blk = pattern * (blk_sz // 4)
                    for _ in range(chunk_sz):
                        fout.write(fill_blk)
                elif ctype == 0xCAC3:
                    if payload_sz > 0:
                        fin.seek(payload_sz, os.SEEK_CUR)
                    fout.seek(chunk_sz * blk_sz, os.SEEK_CUR)
                elif ctype == 0xCAC4:
                    if payload_sz > 0:
                        fin.seek(payload_sz, os.SEEK_CUR)
                else:
                    raise RuntimeError(f"unknown sparse chunk 0x{ctype:x}")
            fout.truncate(total_blks * blk_sz)
    return True


def resolve_partition_image(image_path: str, staging_dir: str) -> str:
    fs = detect_fs_type(image_path)
    if fs in ("ext4", "erofs"):
        return image_path
    listing = run_capture(["7z", "l", "-slt", image_path])
    entries: list[str] = []
    for line in listing.splitlines():
        if line.startswith("Path = "):
            p = line[len("Path = "):].strip()
            if p and p != image_path and not p.endswith(".img/") and os.path.basename(p) != os.path.basename(image_path):
                entries.append(p)
    img_parts = [e for e in entries if e.endswith(".img")]
    if img_parts and ("system/bin" not in listing and "\nPath = bin\n" not in listing):
        part = img_parts[0]
        run(["7z", "x", "-y", f"-o{staging_dir}", image_path, part])
        os.unlink(image_path)
        return os.path.join(staging_dir, part)
    return image_path


def parse_7z_slt(image_path: str) -> tuple[bool, dict[str, str]]:
    raw = run_capture(["7z", "l", "-slt", image_path])
    has_system_prefix = False
    symlinks: dict[str, str] = {}
    cur: dict[str, str] = {}

    def flush_entry() -> None:
        nonlocal has_system_prefix
        p = cur.get("Path", "")
        if not p or p == image_path:
            return
        if p == "system" or p.startswith("system/"):
            has_system_prefix = True
        link = cur.get("Symbolic Link", "")
        if link:
            symlinks[p] = link

    for line in raw.splitlines():
        line = line.rstrip("\r\n")
        if not line:
            flush_entry()
            cur = {}
            continue
        if " = " in line:
            k, v = line.split(" = ", 1)
            cur[k.strip()] = v.strip()
    flush_entry()
    return has_system_prefix, symlinks


def extract_fs_subset(img_path: str, dest: str, staging_dir: str) -> tuple[bool, dict[str, str]]:
    sys_dir = os.path.join(dest, "system")
    os.makedirs(sys_dir, exist_ok=True)
    sub_dirs = ("bin", "lib64", "framework", "apex", "etc", "usr", "build.prop")
    fs = detect_fs_type(img_path)

    if fs == "erofs":
        fsck = shutil.which("fsck.erofs")
        if not fsck:
            raise RuntimeError("EROFS image requires fsck.erofs (install erofs-utils)")
        erofs_out = os.path.join(staging_dir, "erofs_root")
        os.makedirs(erofs_out, exist_ok=True)
        run([fsck, f"--extract={erofs_out}", "--force", img_path])
        has_sys = os.path.isdir(os.path.join(erofs_out, "system", "bin"))
        src_sys = os.path.join(erofs_out, "system") if has_sys else erofs_out
        for item in sub_dirs:
            sp = os.path.join(src_sys, item)
            dp = os.path.join(sys_dir, item)
            if os.path.lexists(sp):
                if os.path.exists(dp):
                    shutil.rmtree(dp) if os.path.isdir(dp) else os.unlink(dp)
                shutil.move(sp, dp)
        shutil.rmtree(erofs_out, ignore_errors=True)
        return has_sys, {}

    has_sys, symlinks = parse_7z_slt(img_path)
    if has_sys:
        patterns = [f"system/{s}" for s in sub_dirs]
        target = dest
    else:
        patterns = list(sub_dirs)
        target = sys_dir
    run(["7z", "x", "-y", "-snl", f"-o{target}", img_path] + patterns)
    return has_sys, symlinks


def resolve_guest_target(ext4_root: str, sys_dir: str, guest_target: str) -> str:
    if guest_target == "/system" or guest_target.startswith("/system/"):
        return os.path.join(sys_dir, guest_target[len("/system"):].lstrip("/"))
    return os.path.join(ext4_root, guest_target.lstrip("/"))


def normalize_symlinks_tree(
    search_dirs: list[str],
    sys_dir: str,
    ext4_root: str,
    has_system_prefix: bool,
    archive_symlinks: dict[str, str],
) -> int:
    fixed = 0
    for arch_path, raw_target in archive_symlinks.items():
        if has_system_prefix and not arch_path.startswith("system/"):
            continue
        rel_inside = arch_path[len("system/"):] if has_system_prefix and arch_path.startswith("system/") else arch_path
        if not any(rel_inside == p or rel_inside.startswith(p + "/") for p in ("bin", "lib64", "framework", "apex", "etc", "usr", "build.prop")):
            continue
        host_link = os.path.join(sys_dir, rel_inside)
        if not os.path.lexists(host_link) or os.path.isdir(host_link):
            continue
        rel_target = (
            os.path.relpath(resolve_guest_target(ext4_root, sys_dir, raw_target), os.path.dirname(host_link))
            if raw_target.startswith("/")
            else raw_target
        )
        if not os.path.islink(host_link) or os.readlink(host_link) != rel_target:
            if os.path.islink(host_link) or os.path.isfile(host_link):
                os.unlink(host_link)
            os.symlink(rel_target, host_link)
            fixed += 1

    for base_dir in search_dirs:
        if not os.path.isdir(base_dir):
            continue
        for dirpath, _dirnames, filenames in os.walk(base_dir):
            for fname in filenames:
                fp = os.path.join(dirpath, fname)
                if os.path.islink(fp):
                    tgt = os.readlink(fp)
                    if tgt.startswith("/"):
                        rel_tgt = os.path.relpath(resolve_guest_target(ext4_root, sys_dir, tgt), os.path.dirname(fp))
                        os.unlink(fp)
                        os.symlink(rel_tgt, fp)
                        fixed += 1
                elif os.path.isfile(fp):
                    sz = os.path.getsize(fp)
                    if 1 <= sz <= 200:
                        with open(fp, "rb") as fin:
                            data = fin.read(200)
                        if (not data.startswith(b"\x7fELF") and not data.startswith(b"#!") and
                                b"\x00" not in data and b"\n" not in data and b"\r" not in data):
                            txt = data.decode("utf-8", "ignore")
                            if txt.startswith("/"):
                                target_abs = resolve_guest_target(ext4_root, sys_dir, txt)
                                rel_tgt = os.path.relpath(target_abs, os.path.dirname(fp))
                            else:
                                target_abs = os.path.join(os.path.dirname(fp), txt)
                                rel_tgt = txt
                            if os.path.lexists(target_abs):
                                os.unlink(fp)
                                os.symlink(rel_tgt, fp)
                                fixed += 1
    return fixed


def read_apex_module_name(zf: zipfile.ZipFile, fallback_stem: str) -> str:
    if "apex_manifest.json" in zf.namelist():
        try:
            obj = json.loads(zf.read("apex_manifest.json").decode("utf-8"))
            if obj.get("name"):
                return str(obj["name"])
        except Exception:
            pass
    if "apex_manifest.pb" in zf.namelist():
        raw = zf.read("apex_manifest.pb")
        m = re.search(rb"(com\.android\.[a-zA-Z0-9_.-]+)", raw)
        if m:
            return m.group(1).decode("ascii", "ignore")
    stem = fallback_stem
    for suf in (".release", ".debug", ".testing"):
        if stem.endswith(suf):
            stem = stem[: -len(suf)]
    return stem


def extract_payload_dir(payload_path: str, mod_out: str, staging_dir: str) -> dict[str, str]:
    fs = detect_fs_type(payload_path)
    if fs == "erofs":
        fsck = shutil.which("fsck.erofs")
        if not fsck:
            raise RuntimeError("EROFS APEX payload requires fsck.erofs")
        run([fsck, f"--extract={mod_out}", "--force", payload_path])
        return {}
    if zipfile.is_zipfile(payload_path):
        # Supports synthetic `--self-test` ZIP payloads or raw ZIP-wrapped assets
        with zipfile.ZipFile(payload_path, "r") as zf:
            zf.extractall(mod_out)
        return {}
    _has_sys, apex_links = parse_7z_slt(payload_path)
    run(["7z", "x", "-y", "-snl", f"-o{mod_out}", payload_path])
    return apex_links


def unpack_apex_modules(sys_dir: str, dest: str, staging_dir: str) -> list[str]:
    apex_src_dir = os.path.join(sys_dir, "apex")
    apex_dst_root = os.path.join(dest, "apex")
    os.makedirs(apex_dst_root, exist_ok=True)
    if not os.path.isdir(apex_src_dir):
        return []

    unpacked: list[str] = []
    entries = sorted(os.listdir(apex_src_dir))
    for name in entries:
        src_path = os.path.join(apex_src_dir, name)
        if not (name.endswith(".apex") or name.endswith(".capex")) or not os.path.isfile(src_path):
            continue
        stem = name.rsplit(".", 1)[0]
        if not any(stem == p or stem.startswith(p + ".") for p in CORE_APEX_PREFIXES):
            continue

        work_dir = os.path.join(staging_dir, f"apex_{stem}")
        os.makedirs(work_dir, exist_ok=True)
        try:
            apex_zip_path = src_path
            cleanup_inner = False
            if name.endswith(".capex"):
                with zipfile.ZipFile(src_path, "r") as czf:
                    if "original_apex" not in czf.namelist():
                        continue
                    inner_path = os.path.join(work_dir, "original_apex")
                    with czf.open("original_apex") as zin, open(inner_path, "wb") as zout:
                        shutil.copyfileobj(zin, zout)
                apex_zip_path = inner_path
                cleanup_inner = True

            with zipfile.ZipFile(apex_zip_path, "r") as azf:
                mod_name = read_apex_module_name(azf, stem)
                if "apex_payload.img" not in azf.namelist():
                    continue
                payload_path = os.path.join(work_dir, "apex_payload.img")
                with azf.open("apex_payload.img") as pin, open(payload_path, "wb") as pout:
                    shutil.copyfileobj(pin, pout)

            if cleanup_inner and os.path.exists(apex_zip_path):
                os.unlink(apex_zip_path)

            mod_out = os.path.join(apex_dst_root, mod_name)
            if os.path.exists(mod_out):
                shutil.rmtree(mod_out)
            os.makedirs(mod_out, exist_ok=True)

            apex_links = extract_payload_dir(payload_path, mod_out, staging_dir)
            os.unlink(payload_path)
            normalize_symlinks_tree([mod_out], sys_dir, dest, False, apex_links)
            ensure_executable_bits(os.path.join(mod_out, "bin"))

            if mod_name != stem and not os.path.lexists(os.path.join(apex_dst_root, stem)):
                os.symlink(mod_name, os.path.join(apex_dst_root, stem))
            for prefix in CORE_APEX_PREFIXES:
                if mod_name.startswith(prefix + ".") and not os.path.lexists(os.path.join(apex_dst_root, prefix)):
                    os.symlink(mod_name, os.path.join(apex_dst_root, prefix))
            unpacked.append(mod_name)
        finally:
            shutil.rmtree(work_dir, ignore_errors=True)

    for name in entries:
        if name.endswith((".apex", ".capex")):
            p = os.path.join(apex_src_dir, name)
            if os.path.isfile(p):
                os.unlink(p)
    return unpacked


def apply_art_overlay(dest: str, overlay_dir: str) -> list[str]:
    art_root = os.path.join(dest, "apex", "com.android.art")
    os.makedirs(art_root, exist_ok=True)
    copied: list[str] = []
    for root, _dirs, files in os.walk(overlay_dir):
        for fname in files:
            src = os.path.join(root, fname)
            rel = os.path.relpath(src, overlay_dir)
            dst = os.path.join(art_root, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copy2(src, dst)
            copied.append(rel)
    return sorted(copied)


def ensure_executable_bits(bin_dir: str) -> None:
    if not os.path.isdir(bin_dir):
        return
    for dirpath, _dirnames, filenames in os.walk(bin_dir):
        for name in filenames:
            fp = os.path.join(dirpath, name)
            if not os.path.islink(fp) and os.path.isfile(fp):
                st = os.stat(fp)
                if (st.st_mode & 0o111) == 0:
                    os.chmod(fp, st.st_mode | 0o755)


def make_rel_symlink(link_path: str, target_rel: str) -> None:
    if os.path.islink(link_path):
        if os.readlink(link_path) == target_rel:
            return
        os.unlink(link_path)
    elif os.path.exists(link_path):
        return
    os.symlink(target_rel, link_path)


def dir_size_bytes(path: str) -> int:
    total = 0
    for dirpath, _dirnames, filenames in os.walk(path):
        for f in filenames:
            fp = os.path.join(dirpath, f)
            if not os.path.islink(fp) and os.path.isfile(fp):
                total += os.path.getsize(fp)
    return total


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def finalize_and_archive(
    dest: str,
    out_dir: str,
    flavor: str,
    source_url: str,
    art_overlay: str | None,
    has_sys_prefix: bool,
    symlinks: dict[str, str],
    apex_mods: list[str],
) -> tuple[str, str, str]:
    sys_dir = os.path.join(dest, "system")
    overlaid = apply_art_overlay(dest, art_overlay) if art_overlay else []
    fixed_links = normalize_symlinks_tree([sys_dir, os.path.join(dest, "apex")], sys_dir, dest, has_sys_prefix, symlinks)
    ensure_executable_bits(os.path.join(sys_dir, "bin"))
    make_rel_symlink(os.path.join(dest, "bin"), "system/bin")
    make_rel_symlink(os.path.join(dest, "etc"), "system/etc")
    make_rel_symlink(os.path.join(dest, "lib64"), "system/lib64")
    for rel in ("data/local/tmp", "data/dalvik-cache/arm64", "tmp", "dev", "proc", "sdcard", "vendor/lib64"):
        os.makedirs(os.path.join(dest, rel), exist_ok=True)

    required = [
        os.path.join(dest, "system", "bin", "linker64"),
        os.path.join(dest, "system", "lib64", "libc.so"),
        os.path.join(dest, "system", "bin", "toybox"),
    ]
    missing = [p for p in required if not os.path.exists(p)]
    if missing:
        raise RuntimeError(f"missing required Android 15 runtime files: {missing}")

    total_bytes = dir_size_bytes(dest)
    manifest = {
        "id": "android-runtime-rootfs-35",
        "flavor": flavor,
        "apiLevel": 35,
        "abi": "arm64-v8a",
        "sourceURL": source_url,
        "installedAtEpoch": int(time.time()),
        "bytes": total_bytes,
        "normalizedSymlinks": fixed_links,
        "apexModules": apex_mods,
        "highVaArtOverlay": overlaid,
    }
    manifest_path = os.path.join(dest, "manifest.json")
    with open(manifest_path, "w", encoding="utf-8") as mf:
        json.dump(manifest, mf, indent=2)
        mf.write("\n")

    os.makedirs(out_dir, exist_ok=True)
    out_manifest = os.path.join(out_dir, "manifest.json")
    shutil.copy2(manifest_path, out_manifest)

    zstd = shutil.which("zstd")
    if zstd:
        archive_name = "luros-android15-rootfs-arm64.tar.zst"
        archive_path = os.path.join(out_dir, archive_name)
        tar_cmd = ["tar", "-C", dest, "-cf", "-", "."]
        p_tar = subprocess.Popen(tar_cmd, stdout=subprocess.PIPE)
        assert p_tar.stdout is not None
        p_zst = subprocess.run([zstd, "-19", "-T0", "-f", "-o", archive_path], stdin=p_tar.stdout, check=True)
        p_tar.stdout.close()
        if p_tar.wait() != 0:
            raise RuntimeError("tar failed")
        _ = p_zst
    else:
        archive_name = "luros-android15-rootfs-arm64.tar.gz"
        archive_path = os.path.join(out_dir, archive_name)
        run(["tar", "-C", dest, "-czf", archive_path, "."])

    sums_path = os.path.join(out_dir, "SHA256SUMS")
    with open(sums_path, "w", encoding="utf-8") as sf:
        for fn in (archive_name, "manifest.json"):
            sf.write(f"{sha256_file(os.path.join(out_dir, fn))}  {fn}\n")
    return archive_path, out_manifest, sums_path


def run_self_test() -> int:
    tmp = tempfile.mkdtemp(prefix="luros_pkg15_test_")
    try:
        dest = os.path.join(tmp, "rootfs")
        staging = os.path.join(tmp, "staging")
        out_dir = os.path.join(tmp, "out")
        overlay = os.path.join(tmp, "overlay")
        os.makedirs(os.path.join(dest, "system", "bin"), exist_ok=True)
        os.makedirs(os.path.join(dest, "system", "lib64"), exist_ok=True)
        os.makedirs(os.path.join(dest, "system", "apex"), exist_ok=True)
        os.makedirs(os.path.join(overlay, "lib64"), exist_ok=True)
        with open(os.path.join(overlay, "lib64", "libart.so"), "wb") as f:
            f.write(b"\x7fELFLIBART_HIGHVA")

        # Create synthetic .apex (ZIP containing apex_manifest.json + synthetic payload ZIP)
        inner_payload = os.path.join(tmp, "runtime_payload.zip")
        with zipfile.ZipFile(inner_payload, "w") as pf:
            pf.writestr("bin/linker64", b"\x7fELFLINKER64")
            pf.writestr("lib64/bionic/libc.so", b"\x7fELFLIBC")
        rt_apex = os.path.join(dest, "system", "apex", "com.android.runtime.apex")
        with zipfile.ZipFile(rt_apex, "w") as af:
            af.writestr("apex_manifest.json", json.dumps({"name": "com.android.runtime", "version": 35}))
            af.write(inner_payload, "apex_payload.img")

        # Wrap synthetic .capex (ZIP -> original_apex -> apex_manifest.pb + payload ZIP)
        art_payload = os.path.join(tmp, "art_payload.zip")
        with zipfile.ZipFile(art_payload, "w") as pf:
            pf.writestr("bin/dalvikvm64", b"\x7fELFDALVIK")
        orig_apex = os.path.join(tmp, "original_apex")
        with zipfile.ZipFile(orig_apex, "w") as af:
            af.writestr("apex_manifest.pb", b"\x0a\x0fcom.android.art")
            af.write(art_payload, "apex_payload.img")
        capex_path = os.path.join(dest, "system", "apex", "com.android.art.release.capex")
        with zipfile.ZipFile(capex_path, "w") as cf:
            cf.write(orig_apex, "original_apex")

        # Toybox + absolute guest symlinks matching real Android 15 layout
        with open(os.path.join(dest, "system", "bin", "toybox"), "wb") as f:
            f.write(b"\x7fELFTOYBOX")
        os.symlink("/apex/com.android.runtime/bin/linker64", os.path.join(dest, "system", "bin", "linker64"))
        os.symlink("/apex/com.android.runtime/lib64/bionic/libc.so", os.path.join(dest, "system", "lib64", "libc.so"))

        sys_dir = os.path.join(dest, "system")
        os.makedirs(staging, exist_ok=True)
        mods = unpack_apex_modules(sys_dir, dest, staging)
        assert "com.android.runtime" in mods and "com.android.art" in mods, f"missing apex: {mods}"

        archive_path, out_manifest, sums_path = finalize_and_archive(
            dest, out_dir, "aosp-35", FLAVOR_URLS["aosp-35"], overlay, True, {}, mods
        )
        assert os.path.isfile(archive_path) and os.path.getsize(archive_path) > 0
        assert os.path.isfile(out_manifest) and os.path.isfile(sums_path)
        linker_tgt = os.readlink(os.path.join(dest, "system", "bin", "linker64"))
        assert not linker_tgt.startswith("/"), f"symlink remained absolute: {linker_tgt}"
        assert os.path.exists(os.path.join(dest, "system", "bin", "linker64")), "broken linker64 symlink"
        assert os.path.exists(os.path.join(dest, "system", "lib64", "libc.so")), "broken libc.so symlink"
        with open(sums_path, "r", encoding="utf-8") as sf:
            lines = sf.read().strip().splitlines()
        assert len(lines) == 2
        print(f"[package-android15-rootfs] SELF_TEST PASSED ({os.path.basename(archive_path)}, apex={mods})", flush=True)
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Package Android 15 arm64 runtime rootfs in CI")
    parser.add_argument("--flavor", choices=sorted(FLAVOR_URLS.keys()), default="aosp-35")
    parser.add_argument("--mirror", default=None)
    parser.add_argument("--art-overlay", default=None)
    parser.add_argument("--out-dir", default="build/android15-dist")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    work = tempfile.mkdtemp(prefix="luros_ci_pkg15_")
    staging = os.path.join(work, "staging")
    dest = os.path.join(work, "rootfs")
    os.makedirs(staging, exist_ok=True)
    os.makedirs(dest, exist_ok=True)
    try:
        src_url = resolve_url(FLAVOR_URLS[args.flavor], args.mirror)
        zip_path = os.path.join(staging, os.path.basename(src_url))
        run(["curl", "-fL", "-C", "-", "--retry", "3", "-o", zip_path, src_url])
        with zipfile.ZipFile(zip_path, "r") as zf:
            members = zf.namelist()
        sys_img_member = next((m for m in members if os.path.basename(m) == "system.img"), None)
        bp_member = next((m for m in members if os.path.basename(m) == "build.prop"), None)
        if not sys_img_member:
            raise RuntimeError(f"system.img not found inside {zip_path}")
        run(["unzip", "-o", zip_path, sys_img_member] + ([bp_member] if bp_member else []) + ["-d", staging])
        os.unlink(zip_path)

        sys_img = os.path.join(staging, sys_img_member)
        raw_img = os.path.join(staging, "system.raw.img")
        if unsparse_image(sys_img, raw_img):
            os.unlink(sys_img)
            img_path = raw_img
        else:
            img_path = sys_img

        img_path = resolve_partition_image(img_path, staging)
        has_sys, symlinks = extract_fs_subset(img_path, dest, staging)
        if os.path.exists(img_path):
            os.unlink(img_path)

        sys_dir = os.path.join(dest, "system")
        if bp_member:
            zip_bp = os.path.join(staging, bp_member)
            sys_bp = os.path.join(sys_dir, "build.prop")
            if os.path.exists(zip_bp) and not os.path.exists(sys_bp):
                shutil.copy2(zip_bp, sys_bp)

        apex_mods = unpack_apex_modules(sys_dir, dest, staging)
        archive_path, out_manifest, sums_path = finalize_and_archive(
            dest, os.path.abspath(args.out_dir), args.flavor, src_url, args.art_overlay, has_sys, symlinks, apex_mods
        )
        print(f"[package-android15-rootfs] packaged {archive_path} + {sums_path}", flush=True)
        return 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
