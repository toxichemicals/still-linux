# fetch.sh DISTRO DIR: runs in the tools Alpine. Downloads the newest arm64 image
# from images.linuxcontainers.org over verified HTTPS and unpacks it into DIR.
set -eu
base=${SL_IMAGES:-https://images.linuxcontainers.org}
get() { curl -fL --retry 3 --proto "=${SL_PROTO:-https}" "$@"; }
# index lines: distro;release;arch;variant;date;path
path=$(get -sS "$base/meta/1.0/index-system" | awk -F';' -v d="$1" '
  $1 != d || $3 != "arm64" || $4 != "default" { next }
  d == "debian" && $2 != "trixie" { next }
  d == "archlinux" && $2 != "current" { next }
  $5 > date { date = $5; p = $6 }
  END { print p }')
[ -n "$path" ] || { echo "no arm64 image for $1 in the index"; exit 1; }
tmp=$(mktemp -d /var/tmp/sl.XXXXXX)
trap 'rm -rf "${tmp:?}"' EXIT
echo "==> Downloading $1 ($path)"
get -o "$tmp/rootfs.tar.xz" "$base${path}rootfs.tar.xz"
get -sS -o "$tmp/SHA256SUMS" "$base${path}SHA256SUMS"
want=$(awk '$2 == "rootfs.tar.xz" || $2 == "*rootfs.tar.xz" { print $1 }' "$tmp/SHA256SUMS")
have=$(sha256sum "$tmp/rootfs.tar.xz" | awk '{ print $1 }')
[ -n "$want" ] && [ "$want" = "$have" ] || { echo "checksum mismatch"; exit 1; }
echo "==> Unpacking"
# GNU tar, by path: Alpine has it in /bin, other layouts in /usr/bin
tar=/bin/tar
[ -x /usr/bin/tar ] && tar=/usr/bin/tar
"$tar" -xJf "$tmp/rootfs.tar.xz" -C "$2" --numeric-owner --xattrs --xattrs-include='*'
