#!/bin/sh
# Build BoxD as a static Android-compatible aarch64 executable. Usage: boxd.sh <output dir>
set -eu
out=$(mkdir -p "$1" && cd "$1" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
cache="${TAPEPACK_CACHE:-$PWD/.cache}"
zigver=0.17.1
mkdir -p "$cache/zig-global" "$cache/zig-local"
export ZIG_GLOBAL_CACHE_DIR="$cache/zig-global" ZIG_LOCAL_CACHE_DIR="$cache/zig-local"
[ -x "$cache/zig-$zigver/bin/python" ] || python3 -m venv "$cache/zig-$zigver"
"$cache/zig-$zigver/bin/pip" install -q "ziglang==$zigver"
"$cache/zig-$zigver/bin/python" -m ziglang cc -target "${SL_TARGET:-aarch64-linux-musl}" \
  -O2 -static -s -pthread "$here/../BoxD/boxd.c" -o "$out/boxd"
