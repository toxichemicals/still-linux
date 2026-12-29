#!/system/bin/sh
# Copy sl-drm logs to shared storage. publish.sh now|later|boot
# The originals stay in /data/adb, which works even when Android's display is down.
SRC=/data/adb/still-linux/drm-logs
SL_LOGS=/data/adb/still-linux/sl-logs
DST=/sdcard/Download/sl-logs

if [ "$1" = boot ] && [ -f "$SRC/unfinished" ]; then
  # the phone rebooted during a run: keep what the kernel remembers about it
  log=$(cat "$SRC/unfinished")
  {
    echo "--- the phone rebooted during this run ---"
    echo "boot reason: $(getprop sys.boot.reason) / $(getprop ro.boot.bootreason)"
    for f in /sys/fs/pstore/console-ramoops*; do
      [ -f "$f" ] && { echo "--- $f ---"; tail -n 300 "$f"; }
    done
  } | tee -a "$log" >> "$SRC/latest-log.txt"
  rm "$SRC/unfinished"
  sync
fi

[ -d "$SRC" ] || [ -d "$SL_LOGS" ] || exit 0
if [ -f "$SRC/latest-log.txt" ] && [ -s "$SL_LOGS/boxd/journals/sl-net.log" ]; then
  {
    echo "--- recent BoxD/SL-Net service log ---"
    tail -n 120 "$SL_LOGS/boxd/journals/sl-net.log"
    echo "SL-Net state: $(cat /data/adb/still-linux/net/android-state 2>/dev/null)"
  } >> "$SRC/latest-log.txt"
fi
case "$1" in now) tries=1 ;; boot) tries=360 ;; *) sleep 20; tries=60 ;; esac
i=0
while [ "$i" -lt "$tries" ]; do
  # Android/ only shows up once storage is mounted and unlocked
  if [ -d /storage/emulated/0/Android ] && err=$({
    mkdir -p "$DST" || exit 1
    if [ -d "$SL_LOGS" ]; then cp -a "$SL_LOGS/." "$DST/" || exit 1; fi
    if [ -d "$SRC" ]; then cp "$SRC"/*-log.txt "$SRC/latest-log.txt" "$DST/" || exit 1; fi
  } 2>&1); then
    echo "Logs copied to $DST"
    exit 0
  fi
  i=$((i + 1))
  [ "$i" -lt "$tries" ] && sleep 5
done
msg="could not copy logs to $DST: ${err:-storage not available}"
echo "$(date) $msg" >> "$SRC/publish-error.txt"
echo "$msg"
exit 1
