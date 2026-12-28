#!/system/bin/sh
# Control the SSH daemon: ctl.sh start|stop|status|boot|login|port [number]|boot-start
MODDIR=$(cd "${0%/*}/../.." && pwd)
DATA=/data/adb/still-linux/ssh
get() { cat "$DATA/$1" 2>/dev/null || echo "$2"; }
running() {
  PID=$(cat "$DATA/sshd.pid" 2>/dev/null)
  [ -n "$PID" ] && grep -q sshd "/proc/$PID/cmdline" 2>/dev/null
}
start() { sh "$MODDIR/features/ssh/start.sh" "$MODDIR"; sleep 1; status; }
stop() { running && kill "$PID" && sleep 1; status; }
apply() { if running; then start; else status; fi; }
status() {
  if running; then s=running; else s=stopped; fi
  echo "SSH: $s | port $(get port 22) | login: $(get login key) | on boot: $(get boot on)"
}
mkdir -p "$DATA"
case "$1" in
  start|stop|status) "$1" ;;
  boot-start) [ "$(get boot on)" = on ] && start ;;
  boot)
    if [ "$(get boot on)" = on ]; then echo off > "$DATA/boot"; else echo on > "$DATA/boot"; fi
    status ;;
  login)
    if [ "$(get login key)" = password ]; then
      echo key > "$DATA/login"
    elif [ -s "$DATA/password" ]; then
      echo password > "$DATA/login"
      echo "WARNING: root password login is open on every network."
    else
      echo "Set a password first, from a root shell:"
      echo "  sh $MODDIR/features/ssh/ctl.sh passwd"
    fi
    apply ;;
  passwd)
    printf 'New root password (input is visible): '
    read -r pw
    [ "${#pw}" -ge 8 ] || { echo "Use at least 8 characters."; exit 1; }
    hash=$(printf '%s\n' "$pw" | "$MODDIR/features/ssh/bin/sl-passwd") || exit 1
    (umask 077; echo "$hash" > "$DATA/password")
    echo "Password saved. Turn on password login with: ctl.sh login" ;;
  port)
    if [ -n "$2" ]; then new=$2
    else case "$(get port 22)" in 22) new=2222 ;; 2222) new=8022 ;; *) new=22 ;; esac
    fi
    case "$new" in *[!0-9]*) echo "Not a port: $new"; exit 1 ;; esac
    [ "$new" -ge 1 ] && [ "$new" -le 65535 ] || { echo "Not a port: $new"; exit 1; }
    echo "$new" > "$DATA/port"
    apply ;;
  *) echo "usage: ctl.sh start|stop|status|boot|login|passwd|port [number]" ;;
esac
