#!/bin/sh
# Build sl-drm-bin with the zig that openssh.sh installed. Usage: drm.sh <output dir>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cache="${TAPEPACK_CACHE:-$PWD/.cache}"
mkdir -p "$1" "$cache/tty"
mkdir -p "$cache/zig-global" "$cache/zig-local"
export ZIG_GLOBAL_CACHE_DIR="$cache/zig-global" ZIG_LOCAL_CACHE_DIR="$cache/zig-local"
out=$(cd "$1" && pwd)

# terminal emulator (libvterm, MIT) and font (FreeBSD's Gallant, BSD), pinned
vt=934bc2fbf21800ac3458a499df8820ca5fb45fd3
fb=e57ff4d1c4c497a3fff82ba2d1b1e1cb07f29d5c
get() { # get FILE SHA256 URL
  [ -f "$1" ] || curl -fsSL -o "$1" "$3"
  echo "$2  $1" | sha256sum -c - > /dev/null || { echo "error: bad checksum for $1"; rm -f "$1"; exit 1; }
}
cd "$cache/tty"
get "libvterm-$vt.tar.gz" f09525eb2a02679be0eb50bc1c294569e8cbaa4b59fb867d606236de2830045f \
  "https://github.com/neovim/libvterm/archive/$vt.tar.gz"
get "gallant-$fb.hex" 716589216a8192452c9ce4adbd182a7f118643bad0b4acd4e438b2eaa2dbc560 \
  "https://raw.githubusercontent.com/freebsd/freebsd-src/$fb/share/vt/fonts/gallant.hex"
rm -rf "libvterm-$vt"; tar xzf "libvterm-$vt.tar.gz"
python3 "$here/font.py" "gallant-$fb.hex" font.h

"$cache/zig-0.17.1/bin/python" -m ziglang cc -target "${SL_TARGET:-aarch64-linux-musl}" \
  -O2 -static -s -I"$here" -I. -I"libvterm-$vt/include" -I"libvterm-$vt/src" \
  "$here/drm.c" "$here/tty.c" "$here/seat.c" "libvterm-$vt"/src/*.c -o "$out/sl-drm-bin"
{ echo "libvterm"; cat "libvterm-$vt/LICENSE"; echo; cat "$here/gallant-license.txt"; } \
  > "$out/THIRD-PARTY-LICENSES"
