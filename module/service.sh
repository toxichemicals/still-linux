#!/system/bin/sh
# late_start service: start every feature once Android has booted.
MODDIR=${0%/*}
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
sh "$MODDIR/features/drm/ctl.sh" restore-timeout >/dev/null 2>&1
sh "$MODDIR/features/ssh/ctl.sh" boot-start
sh "$MODDIR/features/drm/publish.sh" boot &
