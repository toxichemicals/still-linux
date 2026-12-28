#!/system/bin/sh
# late_start service: start every feature once Android has booted.
MODDIR=${0%/*}
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
for f in "$MODDIR"/features/*/start.sh; do
  [ -f "$f" ] && sh "$f" "$MODDIR" &
done
