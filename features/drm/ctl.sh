#!/system/bin/sh
# sl-drm [probe|take|steal] [seconds]. No argument means take. Never run at boot.
# sl-drm tty take|steal keys|ssh|both|buttons [seconds]
# sl-drm test touch [seconds] [steal|take]
DIR=$(cd "${0%/*}" && pwd)
BIN=$DIR/bin/sl-drm-bin
# written here first; publish.sh copies them to /sdcard/Download/sl-logs
LOGDIR=/data/adb/still-linux/drm-logs
LATEST=$LOGDIR/latest-log.txt
# one takeover at a time; /dev is emptied by a reboot
LOCK=/dev/still-linux-drm
mode=${1:-take}
usage() {
  echo "usage: sl-drm [probe|take|steal|log] [seconds]"
  echo "       sl-drm tty take|steal keys|ssh|both|buttons [seconds]"
  echo "       sl-drm test touch [seconds] [steal|take]"
  exit 1
}
attached= # set when the run needs this SSH terminal
if [ "$mode" = tty ]; then
  how=$2 input=$3 secs=${4:-0} # 0: no time limit
  case "$how" in take|steal) ;; *) usage ;; esac
  case "$input" in keys|buttons) ;; ssh|both) attached=1 ;; *) usage ;; esac
  case "$secs" in *[!0-9]*) echo "seconds must be a number"; exit 1 ;; esac
  [ -z "$attached" ] || [ -t 0 ] || { echo "$input input needs a terminal (use an SSH shell)"; exit 1; }
  what="tty $how $input"
  # open the tty in the default distro, only if the user turned that on
  if [ "$(cat /data/adb/still-linux/distro-tty-auto-enter 2>/dev/null)" = on ] &&
    [ -f /data/adb/still-linux/distro-default ]; then
    export SL_SHELL="$DIR/../distro/shell.sh"
    chmod 755 "$SL_SHELL"
    # start it now, while Android is still up to tell us the DNS servers
    /system/bin/sh "$DIR/../distro/ctl.sh" run "$(cat /data/adb/still-linux/distro-default)" true ||
      echo "the distro did not start; the tty will use Android's shell"
  fi
elif [ "$mode" = test ]; then
  [ "$2" = touch ] || usage
  secs=${3:-30} how=${4:-steal} what="test touch"
  case "$how" in take|steal) ;; *) usage ;; esac
  case "$secs" in *[!0-9]*) echo "seconds must be a number"; exit 1 ;; esac
  [ "$secs" -ge 1 ] && [ "$secs" -le 60 ] || { echo "seconds: 1 to 60"; exit 1; }
else
  how=$mode what=$mode secs=${2:-10}
  case "$secs" in *[!0-9]*) echo "seconds must be a number"; exit 1 ;; esac
  [ "$secs" -ge 1 ] && [ "$secs" -le 60 ] || { echo "seconds: 1 to 60"; exit 1; }
fi
[ "$(getprop sys.boot_completed)" = 1 ] || { echo "refusing: Android has not finished booting"; exit 1; }
new_log() {
  mkdir -p "$LOGDIR"
  STAMP=$LOGDIR/$(date +%Y%m%d-%H%M%S)-log.txt
  : > "$STAMP"
  rm -f "$LATEST" # may be a hard link to an older log
  : > "$LATEST"
}
header() { echo "$(date) sl-drm $what ${secs}s on $(getprop ro.product.model), Android $(getprop ro.build.version.release), kernel $(uname -r)"; }
composer() { getprop | sed -n 's/^\[init\.svc\.\(.*composer[^]]*\)\]: \[running\]$/\1/p' | head -n 1; }

case "$mode" in
  probe)
    [ -d "$LOCK" ] && exec "$BIN" probe # do not overwrite a running log
    new_log
    { header; "$BIN" probe; echo "exit $?"; } 2>&1 | tee -a "$STAMP" | tee -a "$LATEST"
    sync
    sh "$DIR/publish.sh" now
    exit 0 ;;
  log) exec cat "$LATEST" ;;
  take|steal|tty|test) ;;
  *) usage ;;
esac

if [ -n "$attached" ]; then
  mkdir "$LOCK" 2>/dev/null || { echo "a takeover is already running"; exit 1; }
  new_log
  SL_STAMP=$STAMP
  echo "tty starting. Log: $STAMP"
  [ "$how" = take ] && echo "Quitting soft reboots the phone, which ends this SSH session."
  # keep going if the SSH connection drops, so Android still gets restored
  trap '' HUP PIPE
  exec 3>&1 >> "$STAMP" 2>&1 # our messages go to the log, the tty to fd 3
  ln -f "$STAMP" "$LATEST"
elif [ -z "$SL_DETACHED" ]; then
  mkdir "$LOCK" 2>/dev/null || { echo "a takeover is already running"; exit 1; }
  new_log
  # detach: the calling app or shell may die along with the screen
  echo "$what for ${secs}s (0: no limit) starting. Log: $LATEST"
  trap '' HUP # do not die with the terminal before setsid has run
  SL_DETACHED=1 SL_STAMP=$STAMP setsid sh -c 'log=$1 latest=$2; shift 2; sh "$@" 2>&1 | tee -a "$log" >> "$latest"' \
    sl-drm "$STAMP" "$LATEST" "$DIR/ctl.sh" "$@" > /dev/null 2>&1 < /dev/null &
  exit 0
fi

header
# flush every second, so the log is on disk if the phone crashes or reboots
(while [ -d "$LOCK" ]; do sync; sleep 1; done) > /dev/null 2>&1 3>&- &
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
kernel_log() { echo "--- kernel display messages ---"; dmesg | grep -iE 'drm|sde|dsi|panel' | tail -n 60; }
svc=$(composer)
[ -n "$svc" ] || { echo "no running composer service found"; exit 1; }
# Stop everything first: "start" does nothing to a half-dead framework that
# Android restarted on its own, which leaves the boot animation looping.
fresh="setprop ctl.stop zygote; setprop ctl.stop surfaceflinger; setprop ctl.stop $svc; sleep 2; setprop ctl.start $svc; setprop ctl.start surfaceflinger; setprop ctl.start zygote"
# a compositor we lent the screen to must be gone before Android can have it
unseat="p=\$(cat /dev/still-linux/seatd.sock.client 2>/dev/null); [ -z \"\$p\" ] || kill -9 \$p"
netdown="sh $DIR/../net/ctl.sh down"
android_back="$unseat; $netdown; $fresh; echo still-linux-drm > /sys/power/wake_unlock"
restore() { eval "$android_back"; }
echo "$SL_STAMP" > "$LOGDIR/unfinished" # removed when the run ends
echo still-linux-drm > /sys/power/wake_lock

# The tty may run forever, so watch this script instead of the clock.
watch() { # watch MAXSECONDS(0: none) COMMANDS
  : > "$ARMED"
  SL_AFTER=$2 setsid sh -c "n=0; while kill -0 $$ 2>/dev/null && { [ $1 = 0 ] || [ \$n -lt $1 ]; }; do sleep 2; n=\$((n + 2)); done; [ -e $ARMED ] || exit 0; echo 'backup watchdog fired' >> $SL_STAMP; pkill -9 sl-drm-bin; eval \"\$SL_AFTER\"; rm -f $ARMED; rmdir $LOCK" > /dev/null 2>&1 < /dev/null 3>&- &
}
run_tty() { # run_tty [composer pid]
  if [ -n "$attached" ]; then "$BIN" tty "$input" "$secs" "$@" >&3; else "$BIN" tty "$input" "$secs" "$@"; fi
  echo "exit $?"
}
limit=0; [ "$secs" = 0 ] || limit=$((secs + 30))

if [ "$how" = take ]; then
  # backup restore in case this script dies
  if [ "$mode" = tty ]; then watch "$limit" "$android_back"; else arm $((secs + 30)) "$android_back"; fi
  sync
  echo "stopping surfaceflinger"; setprop ctl.stop surfaceflinger; sleep 2
  echo "stopping $svc"; setprop ctl.stop "$svc"; sleep 2; sync
  # Own Wi-Fi, DHCP and DNS throughout a tty take. Other take modes retain
  # the recovery watcher, which waits for Android to drop its lease.
  chmod 755 "$DIR/../net/dhcp.sh"
  if [ "$mode" = tty ] && [ "$how" = take ]; then netcmd=takeover; else netcmd=watch; fi
  setsid sh "$DIR/../net/ctl.sh" "$netcmd" >> "$SL_STAMP" 2>&1 < /dev/null 3>&- &
  case "$mode" in
    tty) run_tty ;;
    test) "$BIN" touch "$secs"; echo "exit $?" ;;
    *) "$BIN" fill "$secs"; echo "exit $?" ;;
  esac
  kernel_log
  restore
  disarm
else
  pid=$(getprop "init.svc_debug_pid.$svc")
  [ -n "$pid" ] || pid=$(pidof "$svc")
  [ -n "$pid" ] || { echo "could not find the pid of $svc"; restore; rm -f "$LOGDIR/unfinished"; exit 1; }
  # if this script dies, the composer must not stay frozen
  thaw="kill -CONT $pid; echo still-linux-drm > /sys/power/wake_unlock"
  if [ "$mode" = tty ]; then watch "$limit" "$thaw"; else arm $((secs + 15)) "$thaw"; fi
  framework=$(pidof system_server)
  sync
  case "$mode" in
    tty) run_tty "$pid" ;;
    test) "$BIN" touch "$secs" "$pid"; echo "exit $?" ;;
    *) "$BIN" steal "$pid" "$secs"; echo "exit $?" ;;
  esac
  kill -CONT "$pid"
  # no composer restart after a clean run: that soft reboots the phone
  kernel_log
  # but if Android began restarting itself underneath us, finish the job properly
  if [ "$(pidof system_server)" != "$framework" ] || ! kill -0 "$pid" 2>/dev/null; then
    echo "Android restarted during the run; restarting it cleanly"
    eval "$fresh"
  fi
  echo still-linux-drm > /sys/power/wake_unlock
  disarm
fi
rm -f "$LOGDIR/unfinished"
echo done
[ -z "$attached" ] || cp "$STAMP" "$LATEST" 2>/dev/null
setsid sh "$DIR/publish.sh" later > /dev/null 2>&1 < /dev/null 3>&- &
