#!/system/bin/sh
# Linux distros in chroots. See usage() below.
# A running distro is one "holder" process in a private mount namespace; every
# shell joins it, so they share /tmp and /run and nothing is mounted in Android.
DIR=$(cd "${0%/*}" && pwd)
DATA=${SL_DATA:-/data/adb/still-linux}
ROOTS=$DATA/distros
RUN=${SL_RUN:-/dev/still-linux-distro} # emptied by a reboot
BB=${SL_BB:-/data/adb/magisk/busybox}
SEED=$DIR/alpine-rootfs.tar.gz # bundled at build time, see build/alpine.sh
TOOLS=.tools # private Alpine used to download other distros

usage() {
  cat <<'USAGE'
usage: sl-ctl distro list
       sl-ctl distro install debian|arch|alpine [name]
       sl-ctl distro use NAME          default for sl-sh
       sl-ctl distro enter [name]      same as sl-sh [name]
       sl-ctl distro run NAME CMD...
       sl-ctl distro stop|remove NAME
       sl-ctl distro-tty-auto-enter [on|off]   tty opens in the default distro
USAGE
  exit 1
}
die() { echo "$*" >&2; exit 1; }
valid() { case "$1" in ''|-*|*[!a-z0-9-]*) die "bad name: '$1' (use a-z, 0-9 and -)" ;; esac; }
exists() { [ -d "$ROOTS/$1" ] || die "no distro called $1 (see: sl-ctl distro list)"; }
default() { cat "$DATA/distro-default" 2>/dev/null; }
holder() { # prints the pid if NAME is running
  p=$(cat "$RUN/$1.pid" 2>/dev/null)
  [ -n "$p" ] && tr '\0' ' ' 2>/dev/null < "/proc/$p/cmdline" | grep -q "holder.sh $1 " && echo "$p"
}

dns() {
  s=$(cat "$DATA/dns" 2>/dev/null) # optional override, space separated
  [ -n "$s" ] || s=$(timeout 5 dumpsys connectivity 2>/dev/null | grep -o 'DnsAddresses: \[[^]]*\]' |
    head -n 1 | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}')
  for a in ${s:-1.1.1.1 8.8.8.8}; do echo "nameserver $a"; done
}
netfiles() { # rm first: these can be symlinks, which would lead outside the distro
  [ -d "${1:?}/etc" ] && [ ! -L "$1/etc" ] || die "$1 has no /etc directory"
  rm -f "${1:?}/etc/resolv.conf" "${1:?}/etc/hosts"
  dns > "$1/etc/resolv.conf"
  printf '127.0.0.1 localhost\n::1 localhost\n' > "$1/etc/hosts"
}

start() { # start NAME [extra dir to mount on /mnt]
  holder "$1" > /dev/null && return 0
  [ -x "$BB" ] || die "busybox not found at $BB"
  mkdir -p "$RUN"
  mkdir "$RUN/$1.lock" 2>/dev/null || die "$1 is already starting"
  rm -f "${RUN:?}/${1:?}.pid"
  netfiles "$ROOTS/$1"
  SL_BB=$BB setsid "$BB" unshare -m --propagation private \
    "$BB" sh "$DIR/holder.sh" "$1" "$ROOTS/$1" "$RUN/$1.pid" "$2" \
    > "$RUN/$1.log" 2>&1 < /dev/null 3>&- &
  i=0
  while [ ! -s "$RUN/$1.pid" ] && [ "$i" -lt 50 ]; do sleep 0.2; i=$((i + 1)); done
  rmdir "$RUN/$1.lock"
  holder "$1" > /dev/null || { cat "$RUN/$1.log" >&2; die "could not start $1"; }
}

stop() {
  p=$(holder "$1") || return 0
  ns=$(readlink "/proc/$p/ns/mnt")
  # never sweep Android's own namespace
  [ -n "$ns" ] && [ "$ns" != "$(readlink /proc/1/ns/mnt)" ] || die "refusing to stop $1: bad namespace"
  for sig in TERM KILL; do
    for d in /proc/[0-9]*; do
      [ "${d#/proc/}" != $$ ] && [ "$(readlink "$d/ns/mnt" 2>/dev/null)" = "$ns" ] &&
        kill -$sig "${d#/proc/}" 2>/dev/null
    done
    sleep 1
  done
  rm -f "${RUN:?}/${1:?}.pid"
}

inside() { # inside NAME CMD...: run CMD in a started distro
  n=$1; shift
  p=$(holder "$n") || die "$n is not running"
  exec "$BB" nsenter -t "$p" -m "$BB" chroot "$ROOTS/$n" /usr/bin/env -i \
    HOME=/root USER=root LOGNAME=root TERM="${TERM:-xterm-256color}" LANG=C.UTF-8 \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    SEATD_SOCK=/dev/still-linux/seatd.sock LIBSEAT_BACKEND=seatd "$@"
}
login='cd; s=/bin/sh; [ -x /bin/bash ] && s=/bin/bash; SHELL=$s exec $s -l'

seed() { # seed NAME: unpack the bundled Alpine
  [ -f "$SEED" ] || die "the bundled Alpine is missing from the module"
  rm -rf "${ROOTS:?}/${1:?}.partial"
  mkdir -p "$ROOTS/$1.partial"
  "$BB" tar -xzf "$SEED" -C "$ROOTS/$1.partial" || die "could not unpack Alpine"
  chmod 755 "$ROOTS/$1.partial"
  mv "$ROOTS/$1.partial" "$ROOTS/$1"
}

tools() {
  [ -d "$ROOTS/$TOOLS" ] || seed $TOOLS
  [ -f "$ROOTS/$TOOLS/.ready" ] && return 0
  echo "==> Preparing the download tools (once)"
  start $TOOLS
  (inside $TOOLS /sbin/apk add --no-cache curl ca-certificates tar xz)
  ok=$?
  stop $TOOLS
  [ "$ok" = 0 ] || die "apk failed; check the network"
  : > "$ROOTS/$TOOLS/.ready"
}

install() { # install DISTRO [NAME]
  kind=$1 name=${2:-$1}
  case "$kind" in debian|alpine) ;; arch) kind=archlinux ;; *) usage ;; esac
  valid "$name"
  [ ! -e "$ROOTS/$name" ] || die "$name already exists"
  mkdir -p "$ROOTS"
  if [ "$kind" = alpine ]; then
    seed "$name"
  else
    tools
    part=$ROOTS/$name.partial
    rm -rf "${part:?}"
    mkdir -p "$part"
    cp "$DIR/fetch.sh" "$ROOTS/$TOOLS/root/fetch.sh"
    stop $TOOLS # restart it with the new distro's folder on /mnt
    start $TOOLS "$part"
    (inside $TOOLS /bin/sh /root/fetch.sh "$kind" /mnt)
    ok=$?
    stop $TOOLS
    [ "$ok" = 0 ] || { rm -rf "${part:?}"; die "download failed"; }
    chmod 755 "$part"
    mv "$part" "$ROOTS/$name"
  fi
  cp "$DIR/setup.sh" "$ROOTS/$name/root/.sl-setup.sh"
  start "$name"
  (inside "$name" /bin/sh /root/.sl-setup.sh)
  ok=$?
  stop "$name"
  rm -f "${ROOTS:?}/${name:?}/root/.sl-setup.sh"
  [ "$ok" = 0 ] || echo "WARNING: first-time setup failed; $name may not be able to install packages."
  [ -n "$(default)" ] || echo "$name" > "$DATA/distro-default"
  echo "Installed $name. Enter it with: sl-ctl distro enter $name"
}

cmd=$1
[ -n "$cmd" ] || usage
shift
[ "$(id -u)" = 0 ] || die "needs root"
case "$cmd" in
  tty-auto-enter)
    case "$1" in
      on) mkdir -p "$DATA"; echo on > "$DATA/distro-tty-auto-enter" ;;
      off) mkdir -p "$DATA"; echo off > "$DATA/distro-tty-auto-enter" ;;
      '') ;;
      *) die "usage: sl-ctl distro-tty-auto-enter [on|off]" ;;
    esac
    echo "distro-tty-auto-enter: $(cat "$DATA/distro-tty-auto-enter" 2>/dev/null || echo off)" ;;
  list)
    d=$(default) found=
    for r in "$ROOTS"/*; do
      [ -d "$r" ] || continue
      n=${r##*/}
      case "$n" in *.partial) continue ;; esac
      found=1 mark=' ' s=stopped
      [ "$n" = "$d" ] && mark='*'
      holder "$n" > /dev/null && s=running
      echo "$mark $n ($s)"
    done
    [ -n "$found" ] || echo "none yet. Try: sl-ctl distro install debian" ;;
  install) [ -n "$1" ] || usage; install "$1" "$2" ;;
  use) valid "$1"; exists "$1"; echo "$1" > "$DATA/distro-default"; echo "default: $1" ;;
  enter)
    n=${1:-$(default)}
    [ -n "$n" ] || die "no default distro. Install one first."
    valid "$n"; exists "$n"; start "$n"; inside "$n" /bin/sh -c "$login" ;;
  run)
    valid "$1"; exists "$1"; n=$1; shift
    [ $# -gt 0 ] || usage
    start "$n"; inside "$n" /bin/sh -c 'cd; exec "$@"' sh "$@" ;;
  stop) valid "$1"; exists "$1"; stop "$1"; echo "stopped $1" ;;
  remove)
    valid "$1"; exists "$1"; stop "$1"
    # belt and braces: never delete through a mount
    grep -q " $ROOTS/$1[/ ]" /proc/mounts && die "something is mounted under $1; reboot, then remove it"
    rm -rf "${ROOTS:?}/${1:?}"
    [ "$(default)" != "$1" ] || rm -f "${DATA:?}/distro-default"
    echo "removed $1" ;;
  *) usage ;;
esac
