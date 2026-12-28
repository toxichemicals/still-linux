#!/bin/sh
# Build sl-drm-bin with the zig that openssh.sh installed. Usage: drm.sh <output dir>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cache="${TAPEPACK_CACHE:-$PWD/.cache}"
mkdir -p "$1" "$cache/tty"
out=$(cd "$1" && pwd)

# terminal emulator (libvterm, MIT) and font (Spleen, BSD-2), pinned
vt=934bc2fbf21800ac3458a499df8820ca5fb45fd3
sp=90c18a980b5ceec5522a7b803e14b45753e1acc3
get() { # get FILE SHA256 URL
  [ -f "$1" ] || curl -fsSL -o "$1" "$3"
  echo "$2  $1" | sha256sum -c - > /dev/null || { echo "error: bad checksum for $1"; rm -f "$1"; exit 1; }
}
cd "$cache/tty"
get "libvterm-$vt.tar.gz" f09525eb2a02679be0eb50bc1c294569e8cbaa4b59fb867d606236de2830045f \
  "https://github.com/neovim/libvterm/archive/$vt.tar.gz"
get "spleen-12x24-$sp.bdf" c7c604cd669ae881427e633d790592bc4fd07b16044464b64c54f254397684a2 \
  "https://raw.githubusercontent.com/fcambus/spleen/$sp/spleen-12x24.bdf"
rm -rf "libvterm-$vt"; tar xzf "libvterm-$vt.tar.gz"
python3 "$here/font.py" "spleen-12x24-$sp.bdf" font.h

"$cache/zig-0.17.1/bin/python" -m ziglang cc -target "${SL_TARGET:-aarch64-linux-musl}" \
  -O2 -static -s -I"$here" -I. -I"libvterm-$vt/include" -I"libvterm-$vt/src" \
  "$here/drm.c" "$here/tty.c" "libvterm-$vt"/src/*.c -o "$out/sl-drm-bin"
{ echo "libvterm"; cat "libvterm-$vt/LICENSE"
  printf '\nSpleen font\nCopyright (c) 2018-2026, Frederic Cambus\n'
  curl -fsSL "https://raw.githubusercontent.com/fcambus/spleen/$sp/LICENSE" | sed '1,2d'
} > "$out/THIRD-PARTY-LICENSES"
