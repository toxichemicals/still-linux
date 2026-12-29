#!/bin/sh
# Fetch Alpine's aarch64 minirootfs and check its signature. Usage: alpine.sh <output dir>
set -eu
out=$(mkdir -p "$1" && cd "$1" && pwd)
cache="${TAPEPACK_CACHE:-$PWD/.cache}/alpine"
mirror=https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/aarch64
fpr=0482D84022F52DF1C4E7CD43293ACD0907D9495A # Alpine release key
mkdir -p "$cache"; cd "$cache"
file=$(find . -maxdepth 1 -type f -name 'alpine-minirootfs-*-aarch64.tar.gz' -printf '%f\n' | sort -V | tail -n 1)
if [ -z "$file" ]; then
  file=$(curl -fsSL "$mirror/latest-releases.yaml" |
    grep -o 'alpine-minirootfs-[0-9.]*-aarch64\.tar\.gz' | head -n 1)
fi
[ -n "$file" ] || { echo "error: no Alpine minirootfs found"; exit 1; }
[ -f "$file" ] || curl -fsSL -o "$file" "$mirror/$file"
[ -f "$file.asc" ] || curl -fsSL -o "$file.asc" "$mirror/$file.asc"
[ -f key.asc ] || curl -fsSL -o key.asc https://alpinelinux.org/keys/ncopa.asc
export GNUPGHOME="$cache/gnupg"; mkdir -p -m 700 "$GNUPGHOME"
gpg -q --import key.asc
gpg --status-fd 1 --verify "$file.asc" "$file" 2>/dev/null | grep -q "VALIDSIG.*$fpr" ||
  { echo "error: bad signature on $file"; exit 1; }
echo "==> $file"
cp "$file" "$out/alpine-rootfs.tar.gz"
