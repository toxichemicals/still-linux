#!/system/bin/sh
# Run an sl-ctl command on durable storage, then mirror its logs to shared storage.
case "$1" in */features/drm/ctl.sh) exec /system/bin/sh "$@" ;; esac
case "$1" in
  */features/distro/ctl.sh)
    case "$2" in enter|run) exec /system/bin/sh "$@" ;; esac ;;
esac
LOGDIR=/data/adb/still-linux/sl-logs
SHARED=/sdcard/Download/sl-logs
mkdir -p "$LOGDIR" || exec /system/bin/sh "$@"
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
if mkdir -p "$SHARED" 2>/dev/null; then
  cp "$log" "$latest" "$SHARED/" 2>/dev/null
fi
exit "${rc:-1}"
