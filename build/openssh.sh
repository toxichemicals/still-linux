#!/bin/sh
# Cross-build static OpenSSH with zig + musl. Usage: openssh.sh <output dir>
set -eu
out=$(mkdir -p "$1" && cd "$1" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
cache="${TAPEPACK_CACHE:-$PWD/.cache}"
target="${SL_TARGET:-aarch64-linux-musl}"
zigver=0.17.1
min=10.6p2 # older releases have a password bypass on musl (CVE-2026-123158)
mirror=https://cdn.openbsd.org/pub/OpenBSD/OpenSSH
fpr=7168B983815A5EEF59A4ADFD2A3F414E736060BA # OpenSSH release key
mkdir -p "$cache"; cd "$cache"
mkdir -p "$cache/zig-global" "$cache/zig-local"
export ZIG_GLOBAL_CACHE_DIR="$cache/zig-global" ZIG_LOCAL_CACHE_DIR="$cache/zig-local"

[ -x "zig-$zigver/bin/python" ] || python3 -m venv "zig-$zigver"
"zig-$zigver/bin/pip" install -q "ziglang==$zigver"
zig="$cache/zig-$zigver/bin/python -m ziglang"

if [ -n "${SL_SRC:-}" ]; then
  src=$SL_SRC # use a local source tree instead of downloading
else
  ver=$(curl -fsSL "$mirror/portable/" | grep -o 'openssh-[0-9.]*p[0-9]*\.tar\.gz' |
    sed 's/^openssh-//; s/\.tar\.gz$//' | sort -uV | tail -1)
  [ "$(printf '%s\n%s\n' "$min" "$ver" | sort -V | head -1)" = "$min" ] ||
    { echo "error: newest version found ($ver) is older than $min"; exit 1; }
  tar=openssh-$ver.tar.gz
  echo "==> OpenSSH $ver"
  curl -fsSL -o "$tar" "$mirror/portable/$tar"
  curl -fsSL -o "$tar.asc" "$mirror/portable/$tar.asc"
  curl -fsSL -o release-key.asc "$mirror/RELEASE_KEY.asc"
  export GNUPGHOME="$cache/gnupg"; mkdir -p -m 700 "$GNUPGHOME"
  gpg -q --import release-key.asc
  gpg --status-fd 1 --verify "$tar.asc" "$tar" 2>/dev/null | grep -q "VALIDSIG.*$fpr" ||
    { echo "error: bad signature on $tar"; exit 1; }
  top=$(tar tzf "$tar" | sed -n '1{s,/.*,,;p}')
  [ -n "$top" ] || { echo "error: empty source archive: $tar"; exit 1; }
  rm -rf "$top"; tar xzf "$tar"
  src=$cache/$top
  [ -d "$src" ] || { echo "error: extracted source directory not found: $src"; exit 1; }
fi

work=$cache/work-$target
rm -rf "$work"; cp -a "$src" "$work"; cd "$work"
[ -x configure ] || { autoreconf; sleep 1; touch configure; }
P=/data/adb/modules/still-linux/features/ssh
CC="$zig cc -target $target" AR="$zig ar" RANLIB="$zig ranlib" \
CFLAGS="-O2" LDFLAGS="-static -s" \
./configure --host="$target" --prefix="$P" --bindir="$P/bin" --sbindir="$P/bin" \
  --libexecdir="$P/bin" --sysconfdir="$P" \
  --without-openssl --without-zlib --without-shadow --disable-strip \
  --disable-lastlog --disable-utmp --disable-utmpx --disable-wtmp --disable-wtmpx \
  --with-privsep-user=sshd --with-privsep-path=/data/adb/still-linux/empty \
  --with-default-path=/system/bin:/system/xbin:/vendor/bin \
  --with-superuser-path=/system/bin:/system/xbin:/vendor/bin

# hook in the user lookup shim
$zig cc -target "$target" -O2 -fPIE -c "$here/compat.c" -o sl_compat.o
# stdlib.h: 10.6p2's musl fix calls free() without including it
printf '#include <stdlib.h>\n#include "%s"\n' "$here/compat.h" >> includes.h
bins="sshd sshd-session sshd-auth ssh-keygen sftp-server scp"
make -j"$(nproc)" LIBS="$(sed -n 's/^LIBS=//p' Makefile) $work/sl_compat.o" $bins
$zig cc -target "$target" -O2 -static -s "$here/passwd.c" -o "$out/sl-passwd"
for b in $bins; do install -m755 "$b" "$out/$b"; done
