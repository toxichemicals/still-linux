#!/bin/sh
# Build sl-drm-bin with the zig that openssh.sh installed. Usage: drm.sh <output dir>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cache="${TAPEPACK_CACHE:-$PWD/.cache}"
mkdir -p "$1"
"$cache/zig-0.17.1/bin/python" -m ziglang cc -target "${SL_TARGET:-aarch64-linux-musl}" \
  -O2 -static -s -Wall "$here/drm.c" -o "$1/sl-drm-bin"
