#!/system/bin/sh
# Run an sl-ctl command while saving its output to shared storage.
case "$1" in */features/drm/ctl.sh) exec /system/bin/sh "$@" ;; esac
case "$1" in
  */features/distro/ctl.sh)
    case "$2" in enter|run) exec /system/bin/sh "$@" ;; esac ;;
esac
LOGDIR=/sdcard/Download/sl-logs
mkdir -p "$LOGDIR" 2>/dev/null || {
  echo "cannot write logs to $LOGDIR" >&2
  exec /system/bin/sh "$@"
}
probe=$LOGDIR/.write-test-$$
: > "$probe" 2>/dev/null || {
  echo "cannot write logs to $LOGDIR" >&2
  exec /system/bin/sh "$@"
}
rm -f "$probe"
stamp=$(date +%Y%m%d-%H%M%S)
log=$LOGDIR/$stamp-log.txt
latest=$LOGDIR/latest-log.txt
status=/dev/still-linux-sl-log-$$
(
  /system/bin/sh "$@"
  echo $? > "$status"
) 2>&1 | tee -a "$log" | tee "$latest"
rc=$(cat "$status" 2>/dev/null)
rm -f "$status"
exit "${rc:-1}"
