#!/system/bin/sh
# sl-drm [probe|take|steal] [seconds]. No argument means take. Never run at boot.
DIR=$(cd "${0%/*}" && pwd)
BIN=$DIR/bin/sl-drm-bin
LOG=/data/adb/still-linux/drm.log
mode=${1:-take}
secs=${2:-10}
case "$secs" in *[!0-9]*) echo "seconds must be a number"; exit 1 ;; esac
[ "$secs" -ge 1 ] && [ "$secs" -le 60 ] || { echo "seconds: 1 to 60"; exit 1; }
[ "$(getprop sys.boot_completed)" = 1 ] || { echo "refusing: Android has not finished booting"; exit 1; }
composer() { getprop | sed -n 's/^\[init\.svc\.\(.*composer[^]]*\)\]: \[running\]$/\1/p' | head -n 1; }

case "$mode" in
  probe) exec "$BIN" probe ;;
  log) exec cat "$LOG" ;;
  take|steal) ;;
  *) echo "usage: sl-drm [probe|take|steal|log] [seconds]"; exit 1 ;;
esac

if [ -z "$SL_DETACHED" ]; then
  # detach: the calling app or shell may die along with the screen
  echo "$mode for ${secs}s starting; Android is restored after. Log: $LOG"
  SL_DETACHED=1 setsid sh "$DIR/ctl.sh" "$mode" "$secs" > "$LOG" 2>&1 < /dev/null &
  exit 0
fi

# one takeover at a time; /dev is emptied by a reboot
LOCK=/dev/still-linux-drm
mkdir "$LOCK" 2>/dev/null || { echo "a takeover is already running"; exit 1; }
# Each run arms its own backup timer and disarms it after restoring, so an old
# timer cannot touch a later run. rmdir fails while armed, which keeps the lock
# until the timer has done its job.
ARMED=$LOCK/armed-$(date +%s)-$$
trap 'rmdir "$LOCK" 2>/dev/null' EXIT
arm() { # arm SECONDS COMMANDS
  : > "$ARMED"
  setsid sh -c "sleep $1; [ -e $ARMED ] || exit 0; $2; rm -f $ARMED; rmdir $LOCK" > /dev/null 2>&1 < /dev/null &
}
disarm() { rm -f "$ARMED"; }
svc=$(composer)
[ -n "$svc" ] || { echo "no running composer service found"; exit 1; }
restore() {
  setprop ctl.start "$svc"
  setprop ctl.start surfaceflinger
  setprop ctl.start zygote
  echo still-linux-drm > /sys/power/wake_unlock
}
echo still-linux-drm > /sys/power/wake_lock

if [ "$mode" = take ]; then
  # backup restore in case this script dies
  arm $((secs + 30)) "setprop ctl.start $svc; setprop ctl.start surfaceflinger; setprop ctl.start zygote; echo still-linux-drm > /sys/power/wake_unlock"
  sync
  echo "stopping surfaceflinger"; setprop ctl.stop surfaceflinger; sleep 2
  echo "stopping $svc"; setprop ctl.stop "$svc"; sleep 2; sync
  "$BIN" fill "$secs"; echo "exit $?"
  restore
  disarm
else
  pid=$(getprop "init.svc_debug_pid.$svc")
  [ -n "$pid" ] || pid=$(pidof "$svc")
  [ -n "$pid" ] || { echo "could not find the pid of $svc"; restore; exit 1; }
  # if this script dies, the composer must not stay frozen
  arm $((secs + 15)) "kill -CONT $pid; echo still-linux-drm > /sys/power/wake_unlock"
  sync
  "$BIN" steal "$pid" "$secs"; echo "exit $?"
  kill -CONT "$pid"
  # restart the display stack so Android redraws its own state
  setprop ctl.restart "$svc"
  echo still-linux-drm > /sys/power/wake_unlock
  disarm
fi
echo done
