#!/usr/bin/env bash
# Cross-compile `ollvm-opt` (LLVM 16.0.6 `opt` with Luros's OLLVM passes
# statically registered) for iOS arm64 on a macOS host with Xcode installed.
#
# Output: a stripped, unsigned iOS arm64 Mach-O executable at the given path
# (signed by `Scripts/package-deb.sh` when packaged into Luros's .deb).
#
# Usage: Packaging/OLLVM/build-ollvm-opt.sh <output-path> [work-dir]

set -Eeuo pipefail

if [[ "$#" -lt 1 || "$#" -gt 2 ]]; then
    echo "usage: $0 <output-path> [work-dir]" >&2
    exit 64
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
output_path="$1"
work_dir="${2:-/tmp/luros-ollvm-build}"
llvm_tag="llvmorg-16.0.6"

for tool in cmake ninja git xcrun python3 strip; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "error: required build tool not found: $tool" >&2
        exit 69
    }
done

mkdir -p "$work_dir" "$(dirname "$output_path")"
src_dir="$work_dir/llvm-project"
host_build="$work_dir/build-host"
ios_build="$work_dir/build-ios"

if [[ ! -d "$src_dir/llvm" ]]; then
    rm -rf "${src_dir:?}"
    git clone --depth 1 --branch "$llvm_tag" \
        https://github.com/llvm/llvm-project.git "$src_dir"
fi

# Install LurosOLLVM sources into llvm/tools/opt and wire registration once.
cp "$script_dir/LurosOLLVM.h" "$src_dir/llvm/tools/opt/LurosOLLVM.h"
cp "$script_dir/LurosOLLVM.cpp" "$src_dir/llvm/tools/opt/LurosOLLVM.cpp"

python3 - "$src_dir/llvm/tools/opt/CMakeLists.txt" "$src_dir/llvm/tools/opt/NewPMDriver.cpp" <<'PY'
import sys

cmake_path, driver_path = sys.argv[1], sys.argv[2]

cmake = open(cmake_path, encoding="utf-8").read()
if "LurosOLLVM.cpp" not in cmake:
    target = "  NewPMDriver.cpp\n"
    assert target in cmake, "expected NewPMDriver.cpp in opt CMakeLists.txt"
    cmake = cmake.replace(target, target + "  LurosOLLVM.cpp\n", 1)
    open(cmake_path, "w", encoding="utf-8").write(cmake)

driver = open(driver_path, encoding="utf-8").read()
if "LurosOLLVM.h" not in driver:
    inc = '#include "NewPMDriver.h"\n'
    assert inc in driver, "expected NewPMDriver.h include in NewPMDriver.cpp"
    driver = driver.replace(inc, inc + '#include "LurosOLLVM.h"\n', 1)
if "luros::registerOLLVMPasses(PB);" not in driver:
    anchor = "PassBuilder PB(TM, PTO, P, &PIC);"
    assert anchor in driver, f"expected {anchor!r} in NewPMDriver.cpp"
    driver = driver.replace(anchor, anchor + "\n  luros::registerOLLVMPasses(PB);", 1)
open(driver_path, "w", encoding="utf-8").write(driver)
PY

# 1. Host llvm-tblgen (needed for cross-compiling LLVM).
if [[ ! -x "$host_build/bin/llvm-tblgen" ]]; then
    cmake -G Ninja -S "$src_dir/llvm" -B "$host_build" \
        -DCMAKE_BUILD_TYPE=Release \
        -DLLVM_TARGETS_TO_BUILD=AArch64 \
        -DLLVM_INCLUDE_TESTS=OFF \
        -DLLVM_INCLUDE_BENCHMARKS=OFF \
        -DLLVM_INCLUDE_EXAMPLES=OFF \
        -DLLVM_ENABLE_TERMINFO=OFF \
        -DLLVM_ENABLE_ZLIB=OFF \
        -DLLVM_ENABLE_ZSTD=OFF \
        -DLLVM_ENABLE_LIBXML2=OFF
    cmake --build "$host_build" --target llvm-tblgen
fi

# 2. Cross-compile `opt` for iOS arm64 (AArch64-only, MinSizeRel).
ios_sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
cc="$(xcrun --sdk iphoneos --find clang)"
cxx="$(xcrun --sdk iphoneos --find clang++)"

cmake -G Ninja -S "$src_dir/llvm" -B "$ios_build" \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_MACOSX_BUNDLE=OFF \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DCMAKE_OSX_SYSROOT="$ios_sdk" \
    -DCMAKE_C_COMPILER="$cc" \
    -DCMAKE_CXX_COMPILER="$cxx" \
    -DCMAKE_BUILD_TYPE=MinSizeRel \
    -DCMAKE_C_FLAGS="-ffile-prefix-map=$work_dir=." \
    -DCMAKE_CXX_FLAGS="-ffile-prefix-map=$work_dir=." \
    -DLLVM_TABLEGEN="$host_build/bin/llvm-tblgen" \
    -DLLVM_HOST_TRIPLE=arm64-apple-ios16.0 \
    -DLLVM_DEFAULT_TARGET_TRIPLE=arm64-apple-ios16.0 \
    -DLLVM_TARGETS_TO_BUILD=AArch64 \
    -DLLVM_BUILD_TOOLS=OFF \
    -DLLVM_INCLUDE_TOOLS=ON \
    -DLLVM_INCLUDE_TESTS=OFF \
    -DLLVM_INCLUDE_BENCHMARKS=OFF \
    -DLLVM_INCLUDE_EXAMPLES=OFF \
    -DLLVM_INCLUDE_DOCS=OFF \
    -DLLVM_ENABLE_TERMINFO=OFF \
    -DLLVM_ENABLE_ZLIB=OFF \
    -DLLVM_ENABLE_ZSTD=OFF \
    -DLLVM_ENABLE_LIBXML2=OFF \
    -DLLVM_ENABLE_BACKTRACES=OFF \
    -DLLVM_ENABLE_CRASH_OVERRIDES=OFF \
    -DLLVM_ENABLE_PLUGINS=OFF \
    -DLLVM_ENABLE_BINDINGS=OFF

cmake --build "$ios_build" --target opt

cp "$ios_build/bin/opt" "$output_path"
strip -x "$output_path"
chmod 0755 "$output_path"
ls -lh "$output_path"
