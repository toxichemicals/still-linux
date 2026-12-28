#!/system/bin/sh
# sl-drm [probe|take|steal] [seconds]. No argument means take. Never run at boot.
DIR=$(cd "${0%/*}" && pwd)
BIN=$DIR/bin/sl-drm-bin
# /data/media/0 is what /sdcard shows. /sdcard itself stops working while
# Android's display stack is down, so write to the real directory.
MEDIA=/data/media/0
LOGDIR=$MEDIA/Downloads/sl-drm
# before the first unlock shared storage is still encrypted
[ -d "$MEDIA/Android" ] || LOGDIR=/data/adb/still-linux/drm-logs
LATEST=$LOGDIR/latest-log.txt
# one takeover at a time; /dev is emptied by a reboot
LOCK=/dev/still-linux-drm
mode=${1:-take}
secs=${2:-10}
case "$secs" in *[!0-9]*) echo "seconds must be a number"; exit 1 ;; esac
[ "$secs" -ge 1 ] && [ "$secs" -le 60 ] || { echo "seconds: 1 to 60"; exit 1; }
[ "$(getprop sys.boot_completed)" = 1 ] || { echo "refusing: Android has not finished booting"; exit 1; }
new_log() {
  [ -d "$MEDIA/Downloads" ] || made=$MEDIA/Downloads
  mkdir -p "$LOGDIR"
  STAMP=$LOGDIR/$(date +%Y%m%d-%H%M%S).log
  : > "$STAMP"
  : > "$LATEST"
  # let file managers and other apps read them (media_rw)
  case "$LOGDIR" in "$MEDIA"/*)
    chown 1023:1023 ${made:+"$made"} "$LOGDIR" "$STAMP" "$LATEST"
    chmod 775 "$LOGDIR"
    chmod 664 "$STAMP" "$LATEST" ;;
  esac
}
header() { echo "$(date) sl-drm $mode ${secs}s on $(getprop ro.product.model), Android $(getprop ro.build.version.release), kernel $(uname -r)"; }
composer() { getprop | sed -n 's/^\[init\.svc\.\(.*composer[^]]*\)\]: \[running\]$/\1/p' | head -n 1; }

case "$mode" in
  probe)
    [ -d "$LOCK" ] && exec "$BIN" probe # do not overwrite a running log
    new_log
    { header; "$BIN" probe; echo "exit $?"; } 2>&1 | tee -a "$STAMP" | tee -a "$LATEST"
    sync
    exit 0 ;;
  log) exec cat "$LATEST" ;;
  take|steal) ;;
  *) echo "usage: sl-drm [probe|take|steal|log] [seconds]"; exit 1 ;;
esac

if [ -z "$SL_DETACHED" ]; then
  mkdir "$LOCK" 2>/dev/null || { echo "a takeover is already running"; exit 1; }
  new_log
  # detach: the calling app or shell may die along with the screen
  echo "$mode for ${secs}s starting; Android is restored after. Log: $LATEST"
  SL_DETACHED=1 SL_STAMP=$STAMP setsid sh -c 'sh "$0" "$1" "$2" 2>&1 | tee -a "$3" >> "$4"' \
    "$DIR/ctl.sh" "$mode" "$secs" "$STAMP" "$LATEST" > /dev/null 2>&1 < /dev/null &
  exit 0
fi

header
# flush every second, so the log is on disk if the phone crashes or reboots
(while [ -d "$LOCK" ]; do sync; sleep 1; done) > /dev/null 2>&1 &
# Each run arms its own backup timer and disarms it after restoring, so an old
# timer cannot touch a later run. rmdir fails while armed, which keeps the lock
# until the timer has done its job.
ARMED=$LOCK/armed-$(date +%s)-$$
trap 'rmdir "$LOCK" 2>/dev/null' EXIT
arm() { # arm SECONDS COMMANDS
  : > "$ARMED"
  setsid sh -c "sleep $1; [ -e $ARMED ] || exit 0; echo 'backup timer fired' | tee -a $LATEST >> $SL_STAMP; $2; rm -f $ARMED; rmdir $LOCK" > /dev/null 2>&1 < /dev/null &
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
