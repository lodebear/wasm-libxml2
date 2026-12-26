#!/usr/bin/env bash
# Build xmllint as a WASI Preview 2 component for the Lodebear sandbox.
# See WASI-BUILD.md for the toolchain, the settings and the runtime contract.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${WASI_SDK_PATH:?Set WASI_SDK_PATH to wasi-sdk 35}"
SYSROOT="${WASI_SYSROOT:-$ROOT/../wasi-libc/sysroot-wasip2}"
BUILD_DIR="${LIBXML2_BUILD_DIR:-$ROOT/build-wasip2}"
JOBS="${JOBS:-8}"

if [[ ! -d "$SYSROOT" ]]; then
  echo "Sysroot not found at $SYSROOT. Build lodebear/wasi-libc first." >&2
  exit 1
fi
SYSROOT="$(cd "$SYSROOT" && pwd)"
mkdir -p "$BUILD_DIR"
BUILD_DIR="$(cd "$BUILD_DIR" && pwd)"

# Generate configure from the checkout.
cd "$ROOT"
[[ -f configure ]] || autoreconf -fi

export CC="$WASI_SDK_PATH/bin/clang --target=wasm32-wasip2 --sysroot=$SYSROOT -ffile-prefix-map=$ROOT=/src/libxml2 -ffile-prefix-map=$SYSROOT=/sysroot"
export AR="$WASI_SDK_PATH/bin/llvm-ar" RANLIB="$WASI_SDK_PATH/bin/llvm-ranlib"
export CFLAGS="${CFLAGS:--O2}"
export CPPFLAGS="${CPPFLAGS:-} -D_WASI_EMULATED_MMAN"
# Canonical XML of 1000 nested elements needs more than the default stack of
# 64 KiB.
export LDFLAGS="${LDFLAGS:-} -Wl,-z,stack-size=1048576"
export LIBS="-lwasi-emulated-mman"
export PKG_CONFIG_LIBDIR=/nonexistent PKG_CONFIG_PATH=

# A configured directory keeps its compiler and sysroot. Do not mix two.
if [[ -f "$BUILD_DIR/Makefile" ]] && ! grep -Fqx "CC = $CC" "$BUILD_DIR/Makefile"; then
  echo "The compiler or the sysroot changed. Use a fresh LIBXML2_BUILD_DIR." >&2
  exit 1
fi

cd "$BUILD_DIR"
if [[ ! -f Makefile ]]; then
  "$ROOT/configure" --host=wasm32-wasip2 --build="$("$ROOT/config.guess")" \
    --sysconfdir=/etc --disable-shared --enable-static --without-python \
    --without-zlib --without-icu --without-readline --without-history \
    --without-threads --without-modules --without-http
fi

# Only the command and the library that it needs.
make -j"$JOBS" xmllint
echo "Built $BUILD_DIR/xmllint"
