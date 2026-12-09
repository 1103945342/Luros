#!/usr/bin/env python3
from __future__ import annotations

"""Fetch and unpack a minimal official Google AOSP arm64-v8a userspace rootfs
(Android 9 / API 28 or Android 15 / API 35) into Luros's optional developer tools directory.

Design constraints:
- Stores no files inside the Luros app bundle; targets runtime/rootfs-android{api}.
- Deletes intermediate archives stage-by-stage to stay within device storage.
- Extracts CLI + Bionic + APEX (on API >= 29) + ART + Framework runtime subsets
  and converts absolute guest symlinks to relative symlinks so Darwin `--sysroot`
  opens resolve cleanly.
"""

import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import time
import zipfile

API_URLS = {
    28: "https://dl.google.com/android/repository/sys-img/android/arm64-v8a-28_r02.zip",
    35: "https://dl.google.com/android/repository/sys-img/android/arm64-v8a-35_r02.zip",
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


def default_dest_dir(api: int) -> str:
    home = os.environ.get("HOME") or os.path.expanduser("~")
    return os.path.join(home, "Documents", "com.fluoxetine.luros", "Android", "runtime", f"rootfs-android{api}")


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
    if len(hdr) >= EXT4_MAGIC_OFFSET + 2:
        ext_magic = struct.unpack_from("<H", hdr, EXT4_MAGIC_OFFSET)[0]
        if ext_magic == EXT4_MAGIC:
            return "ext4"
    if len(hdr) >= EROFS_MAGIC_OFFSET + 4:
        erofs_magic = struct.unpack_from("<I", hdr, EROFS_MAGIC_OFFSET)[0]
        if erofs_magic == EROFS_MAGIC:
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
        print(
            f"[unsparse] v{major}.{minor} blk_sz={blk_sz} total_blks={total_blks} chunks={total_chunks}",
            flush=True,
        )
        if file_hdr_sz > 28:
            fin.seek(file_hdr_sz - 28, os.SEEK_CUR)

        with open(raw_path, "wb") as fout:
            for _ in range(total_chunks):
                ch = fin.read(12)
                if len(ch) < 12:
                    raise RuntimeError("truncated sparse chunk header")
                ctype, _reserved, chunk_sz, total_sz = struct.unpack("<HHII", ch)
                if chunk_hdr_sz > 12:
                    fin.seek(chunk_hdr_sz - 12, os.SEEK_CUR)
                payload_sz = total_sz - chunk_hdr_sz
                if ctype == 0xCAC1:  # RAW
                    rem = payload_sz
                    while rem > 0:
                        buf = fin.read(min(rem, 4 * 1024 * 1024))
                        if not buf:
                            raise RuntimeError("truncated RAW sparse chunk")
                        fout.write(buf)
                        rem -= len(buf)
                elif ctype == 0xCAC2:  # FILL
                    pattern = fin.read(4)
                    if payload_sz > 4:
                        fin.seek(payload_sz - 4, os.SEEK_CUR)
                    fill_blk = pattern * (blk_sz // 4)
                    for _ in range(chunk_sz):
                        fout.write(fill_blk)
                elif ctype == 0xCAC3:  # DONT_CARE
                    if payload_sz > 0:
                        fin.seek(payload_sz, os.SEEK_CUR)
                    fout.seek(chunk_sz * blk_sz, os.SEEK_CUR)
                elif ctype == 0xCAC4:  # CRC32
                    if payload_sz > 0:
                        fin.seek(payload_sz, os.SEEK_CUR)
                    continue
                else:
                    raise RuntimeError(f"unknown sparse chunk type 0x{ctype:x}")
            expected_bytes = total_blks * blk_sz
            fout.truncate(expected_bytes)
    return True


def find_ext4_partition(image_path: str, staging_dir: str) -> str:
    fs = detect_fs_type(image_path)
    if fs == "ext4":
        return image_path
    if fs == "erofs":
        raise RuntimeError(f"Unsupported EROFS filesystem in {image_path}")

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
        print(f"[gpt] extracting partition {part}", flush=True)
        run(["7z", "x", "-y", f"-o{staging_dir}", image_path, part])
        os.unlink(image_path)
        extracted = os.path.join(staging_dir, part)
        fs2 = detect_fs_type(extracted)
        if fs2 == "erofs":
            raise RuntimeError(f"Unsupported EROFS partition {part} in {image_path}")
        return extracted
    return image_path


def parse_7z_slt(image_path: str) -> tuple[bool, dict[str, str]]:
    """Returns (has_system_prefix, {archive_path: symlink_target})."""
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


def resolve_guest_target(ext4_root: str, sys_dir: str, guest_target: str) -> str:
    if guest_target == "/system" or guest_target.startswith("/system/"):
        return os.path.join(sys_dir, guest_target[len("/system"):].lstrip("/"))
    return os.path.join(ext4_root, guest_target.lstrip("/"))


def normalize_symlinks_tree(search_dirs: list[str], sys_dir: str, ext4_root: str, has_system_prefix: bool, archive_symlinks: dict[str, str]) -> int:
    fixed = 0
    for arch_path, raw_target in archive_symlinks.items():
        if has_system_prefix and not arch_path.startswith("system/"):
            continue
        rel_inside_sys = arch_path[len("system/"):] if has_system_prefix and arch_path.startswith("system/") else arch_path
        if not any(rel_inside_sys == p or rel_inside_sys.startswith(p + "/") for p in ("bin", "lib64", "framework", "apex", "etc", "usr", "build.prop")):
            continue
        host_link = os.path.join(sys_dir, rel_inside_sys)
        if not os.path.lexists(host_link) or os.path.isdir(host_link):
            continue
        if raw_target.startswith("/"):
            target_abs = resolve_guest_target(ext4_root, sys_dir, raw_target)
            rel_target = os.path.relpath(target_abs, os.path.dirname(host_link))
        else:
            rel_target = raw_target
        needs_replace = not os.path.islink(host_link) or os.readlink(host_link) != rel_target
        if needs_replace:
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
                        target_abs = resolve_guest_target(ext4_root, sys_dir, tgt)
                        rel_tgt = os.path.relpath(target_abs, os.path.dirname(fp))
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
                            if "/" in txt or txt.endswith(("toybox", "toolbox", "64", "sh", "grep", "iptables", "ip6tables", "logpersist.start")):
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
                            else:
                                target_abs = os.path.join(os.path.dirname(fp), txt)
                                if os.path.lexists(target_abs):
                                    os.unlink(fp)
                                    os.symlink(txt, fp)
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
                        print(f"[apex] skipping {name} (no original_apex)", flush=True)
                        continue
                    inner_path = os.path.join(work_dir, "original_apex")
                    with czf.open("original_apex") as zin, open(inner_path, "wb") as zout:
                        shutil.copyfileobj(zin, zout)
                apex_zip_path = inner_path
                cleanup_inner = True

            with zipfile.ZipFile(apex_zip_path, "r") as azf:
                mod_name = read_apex_module_name(azf, stem)
                if "apex_payload.img" not in azf.namelist():
                    print(f"[apex] skipping {name} (no apex_payload.img)", flush=True)
                    continue
                payload_path = os.path.join(work_dir, "apex_payload.img")
                with azf.open("apex_payload.img") as pin, open(payload_path, "wb") as pout:
                    shutil.copyfileobj(pin, pout)

            if cleanup_inner and os.path.exists(apex_zip_path):
                os.unlink(apex_zip_path)

            fs = detect_fs_type(payload_path)
            if fs == "erofs":
                raise RuntimeError(f"APEX {name} payload uses EROFS filesystem (needs EROFS extractor)")

            mod_out = os.path.join(apex_dst_root, mod_name)
            if os.path.exists(mod_out):
                shutil.rmtree(mod_out)
            os.makedirs(mod_out, exist_ok=True)

            print(f"[apex] unpacking {name} -> apex/{mod_name} ({fs})", flush=True)
            _apex_has_sys, apex_symlinks = parse_7z_slt(payload_path)
            run(["7z", "x", "-y", "-snl", f"-o{mod_out}", payload_path])
            os.unlink(payload_path)

            normalize_symlinks_tree([mod_out], sys_dir, dest, False, apex_symlinks)
            ensure_executable_bits(os.path.join(mod_out, "bin"))

            if mod_name != stem:
                alias_path = os.path.join(apex_dst_root, stem)
                if not os.path.lexists(alias_path):
                    os.symlink(mod_name, alias_path)
            for base_prefix in CORE_APEX_PREFIXES:
                if mod_name.startswith(base_prefix + ".") and not os.path.lexists(os.path.join(apex_dst_root, base_prefix)):
                    os.symlink(mod_name, os.path.join(apex_dst_root, base_prefix))

            unpacked.append(mod_name)
        finally:
            shutil.rmtree(work_dir, ignore_errors=True)

    # Delete raw APEX archives after unpacking into /apex to save device storage
    for name in entries:
        if name.endswith((".apex", ".capex")):
            p = os.path.join(apex_src_dir, name)
            if os.path.isfile(p):
                os.unlink(p)
    return unpacked


def ensure_executable_bits(bin_dir: str) -> None:
    if not os.path.isdir(bin_dir):
        return
    for dirpath, _dirnames, filenames in os.walk(bin_dir):
        for name in filenames:
            fp = os.path.join(dirpath, name)
            if os.path.islink(fp) or not os.path.isfile(fp):
                continue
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


def main() -> int:
    parser = argparse.ArgumentParser(description="Fetch minimal AOSP arm64 rootfs")
    parser.add_argument("--api", type=int, choices=sorted(API_URLS.keys()), default=28)
    parser.add_argument("--dest", default=None)
    parser.add_argument("--mirror", default=None)
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--finalize-only", action="store_true")
    args = parser.parse_args()

    api = args.api
    default_url = API_URLS[api]
    dest = os.path.abspath(args.dest or default_dest_dir(api))
    required = [
        os.path.join(dest, "manifest.json"),
        os.path.join(dest, "system", "bin", "linker64"),
        os.path.join(dest, "system", "lib64", "libc.so"),
        os.path.join(dest, "system", "bin", "toybox"),
    ]
    if args.finalize_only:
        sys_dir = os.path.join(dest, "system")
        staging = os.path.join(os.path.dirname(dest), f".staging-android{api}")
        os.makedirs(staging, exist_ok=True)
        try:
            apex_mods = unpack_apex_modules(sys_dir, dest, staging) if api >= 29 else []
            fixed_links = normalize_symlinks_tree([sys_dir, os.path.join(dest, "apex")], sys_dir, dest, True, {})
        finally:
            shutil.rmtree(staging, ignore_errors=True)
        ensure_executable_bits(os.path.join(sys_dir, "bin"))
        make_rel_symlink(os.path.join(dest, "bin"), "system/bin")
        make_rel_symlink(os.path.join(dest, "etc"), "system/etc")
        make_rel_symlink(os.path.join(dest, "lib64"), "system/lib64")
        for rel in ("data/local/tmp", "data/dalvik-cache/arm64", "tmp", "dev", "proc", "sdcard", "vendor/lib64"):
            os.makedirs(os.path.join(dest, rel), exist_ok=True)
        missing = [p for p in required[1:] if not os.path.exists(p)]
        if missing:
            raise RuntimeError(f"missing expected AOSP binaries: {missing}")
        total_bytes = dir_size_bytes(dest)
        manifest = {
            "id": f"android-runtime-rootfs-{api}",
            "apiLevel": api,
            "abi": "arm64-v8a",
            "sourceURL": resolve_url(default_url, args.mirror),
            "installedAtEpoch": int(time.time()),
            "bytes": total_bytes,
            "normalizedSymlinks": fixed_links,
            "apexModules": apex_mods,
        }
        with open(os.path.join(dest, "manifest.json"), "w", encoding="utf-8") as mf:
            json.dump(manifest, mf, indent=2)
            mf.write("\n")
        print(
            f"[fetch-aosp-rootfs] finalized API {api} at {dest} ({total_bytes / (1024 * 1024):.1f} MiB, {fixed_links} symlinks)",
            flush=True,
        )
        return 0

    if not args.force and all(os.path.exists(p) for p in required):
        print(f"[fetch-aosp-rootfs] already installed at {dest}")
        return 0

    parent = os.path.dirname(dest)
    staging = os.path.join(parent, f".staging-android{api}")
    os.makedirs(parent, exist_ok=True)
    if os.path.exists(staging):
        shutil.rmtree(staging)
    os.makedirs(staging, exist_ok=True)

    try:
        zip_url = resolve_url(default_url, args.mirror)
        zip_name = os.path.basename(default_url)
        zip_path = os.path.join(staging, zip_name)
        run(["curl", "-fL", "-C", "-", "--retry", "3", "-o", zip_path, zip_url])

        with zipfile.ZipFile(zip_path, "r") as zf:
            members = zf.namelist()
        sys_img_member = next((m for m in members if os.path.basename(m) == "system.img"), None)
        bp_member = next((m for m in members if os.path.basename(m) == "build.prop"), None)
        if not sys_img_member:
            raise RuntimeError(f"no system.img found in {zip_path}")
        want_members = [sys_img_member] + ([bp_member] if bp_member else [])
        run(["unzip", "-o", zip_path] + want_members + ["-d", staging])
        os.unlink(zip_path)

        sys_img = os.path.join(staging, sys_img_member)
        raw_img = os.path.join(staging, "system.raw.img")
        if unsparse_image(sys_img, raw_img):
            os.unlink(sys_img)
            img_path = raw_img
        else:
            img_path = sys_img

        img_path = find_ext4_partition(img_path, staging)
        has_system_prefix, symlinks = parse_7z_slt(img_path)
        print(f"[ext4] has_system_prefix={has_system_prefix} symlinks={len(symlinks)}", flush=True)

        if os.path.exists(dest):
            shutil.rmtree(dest)
        sys_dir = os.path.join(dest, "system")
        os.makedirs(sys_dir, exist_ok=True)

        sub_dirs = ["bin", "lib64", "framework", "etc", "usr", "build.prop"]
        if api >= 29:
            sub_dirs.append("apex")
        if has_system_prefix:
            patterns = [f"system/{s}" for s in sub_dirs]
            extract_target = dest
        else:
            patterns = sub_dirs
            extract_target = sys_dir

        run(["7z", "x", "-y", "-snl", f"-o{extract_target}", img_path] + patterns)
        if os.path.exists(img_path):
            os.unlink(img_path)

        if bp_member:
            zip_bp = os.path.join(staging, bp_member)
            sys_bp = os.path.join(sys_dir, "build.prop")
            if os.path.exists(zip_bp) and not os.path.exists(sys_bp):
                shutil.copy2(zip_bp, sys_bp)

        apex_mods = unpack_apex_modules(sys_dir, dest, staging) if api >= 29 else []
        fixed_links = normalize_symlinks_tree(
            [sys_dir, os.path.join(dest, "apex")], sys_dir, dest, has_system_prefix, symlinks
        )
        ensure_executable_bits(os.path.join(sys_dir, "bin"))

        make_rel_symlink(os.path.join(dest, "bin"), "system/bin")
        make_rel_symlink(os.path.join(dest, "etc"), "system/etc")
        make_rel_symlink(os.path.join(dest, "lib64"), "system/lib64")

        for rel in (
            "data/local/tmp",
            "data/dalvik-cache/arm64",
            "tmp",
            "dev",
            "proc",
            "sdcard",
            "vendor/lib64",
        ):
            os.makedirs(os.path.join(dest, rel), exist_ok=True)

        missing = [p for p in required[1:] if not os.path.exists(p)]
        if missing:
            raise RuntimeError(f"missing expected AOSP binaries after extraction: {missing}")

        total_bytes = dir_size_bytes(dest)
        manifest = {
            "id": f"android-runtime-rootfs-{api}",
            "apiLevel": api,
            "abi": "arm64-v8a",
            "sourceURL": zip_url,
            "installedAtEpoch": int(time.time()),
            "bytes": total_bytes,
            "normalizedSymlinks": fixed_links,
            "apexModules": apex_mods,
        }
        with open(os.path.join(dest, "manifest.json"), "w", encoding="utf-8") as mf:
            json.dump(manifest, mf, indent=2)
            mf.write("\n")

        print(
            f"[fetch-aosp-rootfs] installed API {api} cleanly to {dest} ({total_bytes / (1024 * 1024):.1f} MiB, {fixed_links} symlinks)",
            flush=True,
        )
        return 0
    finally:
        if os.path.exists(staging):
            shutil.rmtree(staging, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
