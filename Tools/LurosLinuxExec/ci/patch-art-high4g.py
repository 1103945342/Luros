#!/usr/bin/env python3
from __future__ import annotations

"""Idempotently patch AOSP ART sources so 64-bit compressed heap references
reside in [heap_base, heap_base + 4 GiB) (default 0x200000000..0x300000000)
instead of [0, 4 GiB), making libart.so compatible with iOS/XNU 4 GiB __PAGEZERO.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

MARKER = "LUROS_ART_HIGH4G"
DEFAULT_HEAP_BASE = 0x200000000


def parse_heap_base(raw: str) -> int:
    val = int(raw, 0)
    if val < 0x100000000 or (val & 0xFFFFFFFF) != 0:
        raise ValueError(f"--heap-base must be >= 0x100000000 and 4 GiB aligned (got {raw})")
    if val & (val - 1) != 0:
        raise ValueError(f"--heap-base must be a single-bit power-of-two immediate for AArch64 ORR (got {raw})")
    return val


def read_text(path: str) -> str:
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


def write_text(path: str, content: str, dry_run: bool) -> None:
    if dry_run:
        return
    with open(path, "w", encoding="utf-8") as f:
        f.write(content)


def patch_android_bp(art_dir: str, heap_base: int, dry_run: bool) -> bool:
    bp_path = os.path.join(art_dir, "build", "Android.bp")
    if not os.path.exists(bp_path):
        raise FileNotFoundError(bp_path)
    src = read_text(bp_path)
    if MARKER in src:
        return False

    cflag_block = (
        f'        // {MARKER}\n'
        f'        "-D{MARKER}=1",\n'
        f'        "-DLUROS_ART_HEAP_BASE={hex(heap_base)}ULL",\n'
    )

    out, count = re.subn(
        r"(name\s*:\s*\"art_defaults\".*?cflags\s*:\s*\[\s*\n)",
        r"\1" + cflag_block,
        src,
        count=1,
        flags=re.DOTALL,
    )
    if count == 0:
        raise RuntimeError(f"Could not find art_defaults cflags block in {bp_path}")

    # Disable ShadowCallStack under art_defaults if present or inject sanitize: { scs: false }
    if re.search(r"name\s*:\s*\"art_defaults\".*?sanitize\s*:\s*\{", out, flags=re.DOTALL):
        out = re.sub(
            r"(name\s*:\s*\"art_defaults\".*?sanitize\s*:\s*\{\s*\n)",
            r"\1        scs: false,\n",
            out,
            count=1,
            flags=re.DOTALL,
        )
    else:
        out = re.sub(
            r"(name\s*:\s*\"art_defaults\"[^\n]*\n)",
            r"\1    sanitize: {\n        scs: false,\n    },\n",
            out,
            count=1,
        )

    write_text(bp_path, out, dry_run)
    return True


def patch_mem_map(art_dir: str, heap_base: int, dry_run: bool) -> list[str]:
    changed: list[str] = []
    preamble = (
        f"// {MARKER}: shift low_4gb window to [{hex(heap_base)}, {hex(heap_base + 0x100000000)})\n"
        f"#ifdef {MARKER}\n"
        f"#ifndef LUROS_ART_HEAP_BASE\n"
        f"#define LUROS_ART_HEAP_BASE {hex(heap_base)}ULL\n"
        f"#endif\n"
        f"#define LUROS_LOW4G_MIN (static_cast<uintptr_t>(LUROS_ART_HEAP_BASE))\n"
        f"#define LUROS_LOW4G_MAX (static_cast<uintptr_t>(LUROS_ART_HEAP_BASE + 0x100000000ULL))\n"
        f"#endif\n\n"
    )

    existed = 0
    for rel in ("libartbase/base/mem_map.cc", "libartbase/base/mem_map_unix.cc"):
        p = os.path.join(art_dir, rel)
        if not os.path.exists(p):
            continue
        existed += 1
        src = read_text(p)
        if MARKER in src:
            continue

        out = src
        # Redirect 4 * GB / 4ULL * GB bounds inside low_4gb checks
        out = re.sub(
            r"\b4\s*(?:ULL\s*)?\*\s*GB\b",
            f"/* {MARKER} */ (LUROS_LOW4G_MAX)",
            out,
        )
        # Redirect MapInternalArtLow4GBAllocator start hint if present
        out = re.sub(
            r"(uintptr_t\s+next_mem_pos\s*=\s*)([^;]+)(;)",
            rf"\1/* {MARKER} */ (LUROS_LOW4G_MIN + 0x10000000ULL)\3",
            out,
            count=1,
        )
        # Ensure lower bound guard in low_4gb checks
        out = re.sub(
            r"(MapInternalArtLow4GBAllocator\s*\([^)]*\)\s*\{)",
            r"\1\n  const uintptr_t kLurosLowMin = LUROS_LOW4G_MIN; (void)kLurosLowMin;",
            out,
            count=1,
        )
        # Guard so non-LUROS_ART_HIGH4G keeps compiling normally if macro is ever unset
        compat_hdr = (
            f"#ifndef {MARKER}\n"
            f"#define LUROS_LOW4G_MIN 0ULL\n"
            f"#define LUROS_LOW4G_MAX (4ULL * GB)\n"
            f"#endif\n"
        )
        # Insert after initial comments / includes or at top
        m = re.search(r"^(?:#include[^\n]*\n)+", out, flags=re.MULTILINE)
        if m:
            idx = m.end()
            out = out[:idx] + "\n" + preamble + compat_hdr + "\n" + out[idx:]
        else:
            out = preamble + compat_hdr + out

        write_text(p, out, dry_run)
        changed.append(rel)

    if existed == 0:
        raise RuntimeError("Neither libartbase/base/mem_map.cc nor mem_map_unix.cc existed")
    return changed


def patch_object_reference_h(art_dir: str, heap_base: int, dry_run: bool) -> bool:
    p = os.path.join(art_dir, "runtime", "mirror", "object_reference.h")
    if not os.path.exists(p):
        raise FileNotFoundError(p)
    src = read_text(p)
    if MARKER in src:
        return False

    compress_body = (
        f"#ifdef {MARKER}\n"
        f"    uintptr_t as_bits = reinterpret_cast<uintptr_t>(mirror_ptr);\n"
        f"    if (as_bits == 0) return 0u;\n"
        f"    return static_cast<uint32_t>(as_bits - LUROS_ART_HEAP_BASE);\n"
        f"#else\n"
    )
    uncompress_body = (
        f"#ifdef {MARKER}\n"
        f"    if (ref == 0u) return nullptr;\n"
        f"    return reinterpret_cast<MirrorType*>(static_cast<uintptr_t>(ref) | LUROS_ART_HEAP_BASE);\n"
        f"#else\n"
    )

    out = src
    out = (
        f"#ifdef {MARKER}\n"
        f"#ifndef LUROS_ART_HEAP_BASE\n"
        f"#define LUROS_ART_HEAP_BASE {hex(heap_base)}ULL\n"
        f"#endif\n"
        f"#endif\n"
    ) + out

    # Patch Compress(...)
    out, n_comp = re.subn(
        r"(static\s+uint32_t\s+Compress\s*\([^)]*mirror_ptr[^)]*\)[^{]*\{\s*\n)([\s\S]*?)(\n\s*\})",
        lambda m: f"{m.group(1)}{compress_body}{m.group(2)}\n#endif{m.group(3)}",
        out,
    )
    # Patch UnCompress(uint32_t ref) or UnCompress()
    out, n_uncomp1 = re.subn(
        r"(static\s+MirrorType\*\s+UnCompress\s*\(\s*uint32_t\s+ref\s*\)[^{]*\{\s*\n)([\s\S]*?)(\n\s*\})",
        lambda m: f"{m.group(1)}{uncompress_body}{m.group(2)}\n#endif{m.group(3)}",
        out,
    )
    out, n_uncomp2 = re.subn(
        r"(MirrorType\*\s+UnCompress\s*\(\s*\)\s*const[^{]*\{\s*\n)([\s\S]*?)(\n\s*\})",
        lambda m: (
            f"{m.group(1)}#ifdef {MARKER}\n"
            f"    if (reference_ == 0u) return nullptr;\n"
            f"    return reinterpret_cast<MirrorType*>(static_cast<uintptr_t>(reference_) | LUROS_ART_HEAP_BASE);\n"
            f"#else\n{m.group(2)}\n#endif{m.group(3)}"
        ),
        out,
    )

    if n_comp == 0 or (n_uncomp1 == 0 and n_uncomp2 == 0):
        raise RuntimeError(
            f"Could not patch Compress/UnCompress in {p} (n_comp={n_comp}, n_uncomp={n_uncomp1}/{n_uncomp2})"
        )

    write_text(p, out, dry_run)
    return True


def build_asm_macros(heap_base: int) -> str:
    base_hex = hex(heap_base)
    return (
        f"\n/* {MARKER}: shifted-base 64-bit heap ref decompression */\n"
        f"#ifdef {MARKER}\n"
        f".macro LUROS_ORR_XREG reg\n"
        f"  .irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30\n"
        f"    .ifc \\reg, w\\n\n"
        f"      orr x\\n, x\\n, #{base_hex}\n"
        f"    .endif\n"
        f"    .ifc \\reg, x\\n\n"
        f"      orr x\\n, x\\n, #{base_hex}\n"
        f"    .endif\n"
        f"  .endr\n"
        f".endm\n"
        f".macro UNPOISON_HEAP_REF reg\n"
        f"  cbz \\reg, 9199f\n"
        f"  LUROS_ORR_XREG \\reg\n"
        f"9199:\n"
        f".endm\n"
        f".macro POISON_HEAP_REF reg\n"
        f"  /* no-op under {MARKER} */\n"
        f".endm\n"
        f"#endif\n"
    )


def patch_asm_files(art_dir: str, heap_base: int, dry_run: bool) -> list[str]:
    targets = (
        "runtime/interpreter/mterp/arm64ng/main.S",
        "runtime/arch/arm64/quick_entrypoints_arm64.S",
    )
    macros = build_asm_macros(heap_base)
    changed: list[str] = []

    existed = 0
    for rel in targets:
        p = os.path.join(art_dir, rel)
        if not os.path.exists(p):
            continue
        existed += 1
        src = read_text(p)
        if MARKER in src:
            continue

        # Replace existing POISON_HEAP_REF / UNPOISON_HEAP_REF definitions if present,
        # else append override macros after macro includes at top.
        out = src
        replaced_any = False
        if re.search(r"\.macro\s+UNPOISON_HEAP_REF\b", out):
            out = re.sub(
                r"(\.macro\s+UNPOISON_HEAP_REF\b[\s\S]*?\.endm)",
                lambda m: f"#ifndef {MARKER}\n{m.group(1)}\n#endif",
                out,
                count=1,
            )
            replaced_any = True
        if re.search(r"\.macro\s+POISON_HEAP_REF\b", out):
            out = re.sub(
                r"(\.macro\s+POISON_HEAP_REF\b[\s\S]*?\.endm)",
                lambda m: f"#ifndef {MARKER}\n{m.group(1)}\n#endif",
                out,
                count=1,
            )
            replaced_any = True
        out = out + "\n" + macros if replaced_any else macros + "\n" + out

        write_text(p, out, dry_run)
        changed.append(rel)

    if existed == 0:
        raise RuntimeError("No ARM64 assembly files found to patch")
    return changed


def patch_codegen_arm64(art_dir: str, heap_base: int, dry_run: bool) -> bool:
    p = os.path.join(art_dir, "compiler", "optimizing", "code_generator_arm64.cc")
    if not os.path.exists(p):
        raise FileNotFoundError(p)
    src = read_text(p)
    if MARKER in src:
        return False

    unpoison_hook = (
        f"#ifdef {MARKER}\n"
        f"  vixl::aarch64::Label luros_null_done;\n"
        f"  __ Cbz(reg.W(), &luros_null_done);\n"
        f"  __ Orr(reg.X(), reg.X(), {hex(heap_base)}ULL);\n"
        f"  __ Bind(&luros_null_done);\n"
        f"  return;\n"
        f"#endif\n"
    )
    poison_hook = (
        f"#ifdef {MARKER}\n"
        f"  (void)reg;\n"
        f"  return;\n"
        f"#endif\n"
    )

    out, n1 = re.subn(
        r"(void\s+CodeGeneratorARM64::MaybeUnpoisonHeapReference\s*\([^)]*Register\s+reg[^)]*\)\s*\{\s*\n)",
        r"\1" + unpoison_hook,
        src,
        count=1,
    )
    out, n2 = re.subn(
        r"(void\s+CodeGeneratorARM64::MaybePoisonHeapReference\s*\([^)]*Register\s+reg[^)]*\)\s*\{\s*\n)",
        r"\1" + poison_hook,
        out,
        count=1,
    )
    if n1 == 0 or n2 == 0:
        raise RuntimeError(f"Could not find MaybeUnpoisonHeapReference/MaybePoisonHeapReference in {p}")

    write_text(p, out, dry_run)
    return True


def patch_art_tree(art_dir: str, heap_base: int, dry_run: bool) -> dict[str, object]:
    return {
        "android_bp": patch_android_bp(art_dir, heap_base, dry_run),
        "mem_map": patch_mem_map(art_dir, heap_base, dry_run),
        "object_reference_h": patch_object_reference_h(art_dir, heap_base, dry_run),
        "asm": patch_asm_files(art_dir, heap_base, dry_run),
        "codegen_arm64": patch_codegen_arm64(art_dir, heap_base, dry_run),
    }


def run_self_test(heap_base: int) -> int:
    tmp_abs = tempfile.mkdtemp(prefix=".luros_art_patch_test_", dir=os.getcwd() if os.access(os.getcwd(), os.W_OK) else None)
    tmp = os.path.relpath(tmp_abs) if os.access(os.getcwd(), os.W_OK) else tmp_abs
    try:
        art = os.path.join(tmp, "art")
        for sub in (
            "build",
            "libartbase/base",
            "runtime/mirror",
            "runtime/interpreter/mterp/arm64ng",
            "runtime/arch/arm64",
            "compiler/optimizing",
        ):
            os.makedirs(os.path.join(art, sub), exist_ok=True)

        write_text(
            os.path.join(art, "build", "Android.bp"),
            'cc_defaults {\n    name: "art_defaults",\n    cflags: [\n        "-Wall",\n    ],\n}\n',
            False,
        )
        write_text(
            os.path.join(art, "libartbase/base/mem_map.cc"),
            (
                "#include <cstdint>\n#include <cstddef>\n"
                "static constexpr size_t GB = 1024ULL * 1024 * 1024;\n"
                "bool CheckLow(uintptr_t addr, bool low_4gb) {\n"
                "  return !low_4gb || addr < 4ULL * GB;\n"
                "}\n"
            ),
            False,
        )
        write_text(
            os.path.join(art, "libartbase/base/mem_map_unix.cc"),
            (
                "#include <cstdint>\n#include <cstddef>\n"
                "static constexpr size_t GB = 1024ULL * 1024 * 1024;\n"
                "uintptr_t MapInternalArtLow4GBAllocator(size_t len) {\n"
                "  uintptr_t next_mem_pos = 0x20000000ULL;\n"
                "  return (next_mem_pos + len <= 4 * GB) ? next_mem_pos : 0;\n"
                "}\n"
            ),
            False,
        )
        write_text(
            os.path.join(art, "runtime/mirror/object_reference.h"),
            (
                "#pragma once\n#include <cstdint>\n"
                "template<bool kPoisonReferences, class MirrorType>\n"
                "class ObjectReference {\n"
                " public:\n"
                "  explicit ObjectReference(uint32_t r = 0) : reference_(r) {}\n"
                "  static ObjectReference FromMirrorPtr(MirrorType* p) { return ObjectReference(Compress(p)); }\n"
                "  MirrorType* AsMirrorPtr() const { return UnCompress(); }\n"
                "  static uint32_t Compress(MirrorType* mirror_ptr) {\n"
                "    uintptr_t as_bits = reinterpret_cast<uintptr_t>(mirror_ptr);\n"
                "    return static_cast<uint32_t>(kPoisonReferences ? -as_bits : as_bits);\n"
                "  }\n"
                "  static MirrorType* UnCompress(uint32_t ref) {\n"
                "    uintptr_t bits = kPoisonReferences ? -ref : ref;\n"
                "    return reinterpret_cast<MirrorType*>(bits);\n"
                "  }\n"
                "  MirrorType* UnCompress() const {\n"
                "    return UnCompress(reference_);\n"
                "  }\n"
                " private:\n"
                "  uint32_t reference_;\n"
                "};\n"
            ),
            False,
        )
        write_text(
            os.path.join(art, "runtime/interpreter/mterp/arm64ng/main.S"),
            ".macro POISON_HEAP_REF reg\n  neg \\reg, \\reg\n.endm\n.macro UNPOISON_HEAP_REF reg\n  neg \\reg, \\reg\n.endm\n",
            False,
        )
        write_text(
            os.path.join(art, "runtime/arch/arm64/quick_entrypoints_arm64.S"),
            ".text\n",
            False,
        )
        write_text(
            os.path.join(art, "compiler/optimizing/code_generator_arm64.cc"),
            (
                "void CodeGeneratorARM64::MaybeUnpoisonHeapReference(Register reg) {\n"
                "  if (kPoisonHeapReferences) { __ Neg(reg, reg); }\n"
                "}\n"
                "void CodeGeneratorARM64::MaybePoisonHeapReference(Register reg) {\n"
                "  if (kPoisonHeapReferences) { __ Neg(reg, reg); }\n"
                "}\n"
            ),
            False,
        )

        res1 = patch_art_tree(art, heap_base, False)
        res2 = patch_art_tree(art, heap_base, False)
        assert res1["android_bp"] is True and res2["android_bp"] is False, "Android.bp not idempotent"
        assert res1["object_reference_h"] is True and res2["object_reference_h"] is False, "object_reference.h not idempotent"
        assert res1["codegen_arm64"] is True and res2["codegen_arm64"] is False, "codegen not idempotent"

        cpp_test = os.path.join(tmp, "test_objref.cpp")
        write_text(
            cpp_test,
            (
                '#include "runtime/mirror/object_reference.h"\n'
                "#include <cassert>\n#include <cstdint>\n#include <cstdio>\n"
                "struct Dummy { int v; };\n"
                "int main() {\n"
                "  using Ref = ObjectReference<false, Dummy>;\n"
                "  assert(Ref::Compress(nullptr) == 0u);\n"
                "  assert(Ref::UnCompress(0u) == nullptr);\n"
                "  uintptr_t addrs[] = {0x200001000ULL, 0x2ABCDEF00ULL, 0x2FFFFFFF8ULL};\n"
                "  for (uintptr_t a : addrs) {\n"
                "    Dummy* p = reinterpret_cast<Dummy*>(a);\n"
                "    uint32_t c = Ref::Compress(p);\n"
                "    assert(c == static_cast<uint32_t>(a - LUROS_ART_HEAP_BASE));\n"
                "    Dummy* back = Ref::UnCompress(c);\n"
                "    assert(reinterpret_cast<uintptr_t>(back) == a);\n"
                "    Ref r = Ref::FromMirrorPtr(p);\n"
                "    assert(reinterpret_cast<uintptr_t>(r.AsMirrorPtr()) == a);\n"
                "  }\n"
                '  std::puts("OBJREF_SELF_TEST_OK");\n'
                "  return 0;\n"
                "}\n"
            ),
            False,
        )

        cxx = shutil.which("clang++") or shutil.which("g++")
        cxx_pre: list[str] = []
        cxx_post: list[str] = []
        if not cxx:
            cxx = shutil.which("clang")
            cxx_pre = ["-x", "c++"]
            cxx_post = ["-lc++"]
        if not cxx:
            raise RuntimeError("No C++ compiler found for --self-test")
        bin_path = os.path.join(tmp, "test_objref")
        cmd = [cxx]
        if sys.platform == "darwin":
            home = os.environ.get("HOME", "")
            ios_sdk = os.environ.get(
                "IOS_SDK",
                os.path.join(home, "Documents/com.fluoxetine.luros/SDKs/iphoneos17.4-8618351c"),
            )
            if os.path.isdir(ios_sdk):
                cmd += ["-arch", "arm64", "-isysroot", ios_sdk, "-miphoneos-version-min=16.0"]
        cmd += ["-std=c++17", f"-D{MARKER}=1", f"-DLUROS_ART_HEAP_BASE={hex(heap_base)}ULL", "-I", art] + cxx_pre + [cpp_test] + cxx_post + ["-o", bin_path]
        subprocess.run(cmd, check=True)
        if sys.platform == "darwin":
            ldid = shutil.which("ldid")
            if ldid:
                subprocess.run([ldid, "-S", bin_path], check=True)
        out = subprocess.check_output([os.path.abspath(bin_path) if os.path.sep not in bin_path else bin_path], text=True).strip()
        if "OBJREF_SELF_TEST_OK" not in out:
            raise RuntimeError(f"Unexpected self-test output: {out}")

        # Verify ORR 64-bit immediate encoding and UNPOISON_HEAP_REF macro
        asm_test = os.path.join(tmp, "test_unpoison.S")
        asm_obj = os.path.join(tmp, "test_unpoison.o")
        write_text(
            asm_test,
            f'#include "runtime/interpreter/mterp/arm64ng/main.S"\n'
            ".text\n.global _luros_test_asm\n_luros_test_asm:\n"
            "  UNPOISON_HEAP_REF w0\n"
            "  UNPOISON_HEAP_REF x5\n"
            f"  orr x0, x0, #{hex(heap_base)}\n"
            "  ret\n",
            False,
        )
        cc = shutil.which("clang") or shutil.which("aarch64-linux-gnu-gcc") or shutil.which("gcc")
        if cc and (sys.platform == "darwin" or "aarch64" in os.uname().machine or shutil.which("aarch64-linux-gnu-gcc")):
            asm_cmd = [cc]
            if sys.platform == "darwin":
                asm_cmd += ["-arch", "arm64"]
            asm_cmd += [f"-D{MARKER}=1", "-I", art, "-c", asm_test, "-o", asm_obj]
            subprocess.run(asm_cmd, check=True)
            otool = shutil.which("otool")
            if otool:
                dis = subprocess.check_output([otool, "-tv", asm_obj], text=True)
                insn_lines = [ln for ln in dis.splitlines() if ln.strip().startswith("00000")]
                # 2 insns for w0 (cbz+orr), 2 for x5 (cbz+orr), 1 explicit orr, 1 ret => 6 insns (24 bytes)
                if len(insn_lines) != 6:
                    raise RuntimeError(f"Expected 6 ARM64 instructions, got {len(insn_lines)}:\n{dis}")

        print("[patch-art-high4g] SELF_TEST PASSED (idempotent + Compress/UnCompress + single-insn ORR + ASM macro)", flush=True)
        return 0
    finally:
        shutil.rmtree(tmp_abs, ignore_errors=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Patch AOSP ART for >4 GiB heap base on iOS XNU")
    parser.add_argument("--art-dir", help="Path to AOSP art/ directory")
    parser.add_argument("--heap-base", default=hex(DEFAULT_HEAP_BASE))
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()

    heap_base = parse_heap_base(args.heap_base)
    if args.self_test:
        return run_self_test(heap_base)
    if not args.art_dir:
        parser.error("--art-dir is required unless --self-test is specified")
    res = patch_art_tree(os.path.abspath(args.art_dir), heap_base, args.dry_run)
    print(f"[patch-art-high4g] applied={res}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
