#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
OUT_JAR="${1:-$SCRIPT_DIR/build/luros-android-host.jar}"
OUT_DIR="$(dirname "$OUT_JAR")"
CLASSES_DIR="$SCRIPT_DIR/build/classes"

rm -rf "${CLASSES_DIR:?}"
mkdir -p "$CLASSES_DIR" "$OUT_DIR"

JAVAC_BIN=""
JAR_BIN=""
if command -v javac >/dev/null 2>&1 && command -v jar >/dev/null 2>&1; then
    JAVAC_BIN="$(command -v javac)"
    JAR_BIN="$(command -v jar)"
else
    LUROS_DATA="${LUROS_DATA_DIR:-$HOME/Documents/com.fluoxetine.luros}"
    FOUND_JAVAC="$(find "$LUROS_DATA/Android/jdk" -maxdepth 8 -name javac -type f 2>/dev/null | head -n 1 || true)"
    if [ -n "$FOUND_JAVAC" ]; then
        JAVAC_BIN="$FOUND_JAVAC"
        JAR_BIN="$(dirname "$FOUND_JAVAC")/jar"
    fi
fi

if [ -z "$JAVAC_BIN" ] || [ ! -x "$JAVAC_BIN" ]; then
    echo "error: javac not found (checked PATH and ~/Documents/com.fluoxetine.luros/Android/jdk)" >&2
    exit 1
fi

JDK_HOME="$(dirname "$(dirname "$JAVAC_BIN")")"
WX_SHIM=""
for cand in \
    "${DYLD_INSERT_LIBRARIES:-}" \
    "$(cd "$SCRIPT_DIR/../.." && pwd)/.build/ondevice/dev-release-arm64/products/libwx_jit.dylib" \
    "/Applications/LurosDev.app/Frameworks/libwx_jit.dylib" \
    "/Applications/Luros.app/Frameworks/libwx_jit.dylib"
do
    if [ -n "$cand" ] && [ -f "$cand" ]; then
        WX_SHIM="$cand"
        break
    fi
done

run_jdk_tool() {
    export JAVA_TOOL_OPTIONS="-XX:ReservedCodeCacheSize=64m -XX:-UseCompressedClassPointers -XX:+UseCompressedOops"
    if [ -n "$WX_SHIM" ] && [ "$(uname -s)" = "Darwin" ] && [ "$(uname -m)" != "x86_64" ]; then
        DYLD_INSERT_LIBRARIES="$WX_SHIM" "$@"
    else
        "$@"
    fi
}

SOURCES_LIST="$SCRIPT_DIR/build/sources.txt"
find "$SCRIPT_DIR/src" -name '*.java' | sort > "$SOURCES_LIST"

run_jdk_tool "$JAVAC_BIN" --release 17 -encoding UTF-8 -Xlint:-deprecation -d "$CLASSES_DIR" "@$SOURCES_LIST"
run_jdk_tool "$JAR_BIN" cfe "$OUT_JAR" com.luros.runtime.LurosApkLauncher -C "$CLASSES_DIR" .
echo "Built $OUT_JAR ($(wc -c < "$OUT_JAR" | tr -d ' ') bytes)"

# Build native CoreText JNI helper (`libluros_coretext.dylib`) on Darwin when an iPhoneOS SDK is available.
if [ "$(uname -s)" = "Darwin" ] && command -v clang >/dev/null 2>&1; then
    IOS_SDK="${IOS_SDK:-}"
    if [ -z "$IOS_SDK" ] && command -v xcrun >/dev/null 2>&1; then
        IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
    fi
    if [ -z "$IOS_SDK" ] || [ ! -d "$IOS_SDK" ]; then
        IOS_SDK="$(find "$HOME/Documents/com.fluoxetine.luros/SDKs" -maxdepth 1 -type d -name "iphoneos17*" 2>/dev/null | sort | head -n 1 || true)"
    fi
    if [ -z "$IOS_SDK" ] || [ ! -d "$IOS_SDK" ]; then
        IOS_SDK="$(find "$HOME/Documents/com.fluoxetine.luros/SDKs" -maxdepth 1 -type d -name "iphoneos*" 2>/dev/null | sort | head -n 1 || true)"
    fi
    if [ -n "$IOS_SDK" ] && [ -d "$IOS_SDK" ] && [ -f "$JDK_HOME/include/jni.h" ]; then
        DYLIB_OUT="$OUT_DIR/libluros_coretext.dylib"
        rm -f "$DYLIB_OUT"
        clang -arch arm64 -shared -isysroot "$IOS_SDK" -miphoneos-version-min=16.0 -O2 -Wall -Wextra \
            -install_name @rpath/libluros_coretext.dylib \
            -I"$JDK_HOME/include" -I"$JDK_HOME/include/darwin" \
            -framework CoreFoundation -framework CoreGraphics -framework CoreText \
            "$SCRIPT_DIR/native/luros_coretext.c" -o "$DYLIB_OUT"
        if command -v ldid >/dev/null 2>&1; then
            ldid -S "$DYLIB_OUT"
        fi
        echo "Built $DYLIB_OUT ($(wc -c < "$DYLIB_OUT" | tr -d ' ') bytes)"
    else
        echo "note: skipped libluros_coretext.dylib (IOS_SDK or jni.h unavailable)" >&2
    fi
fi
