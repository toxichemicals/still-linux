#!/system/bin/sh
# The tty's shell: the default distro, or Android's shell if that cannot start.
ctl=${0%/*}/ctl.sh
name=$(cat /data/adb/still-linux/distro-default 2>/dev/null)
if /system/bin/sh "$ctl" run "$name" true; then
  exec /system/bin/sh "$ctl" enter "$name"
fi
echo "could not enter the distro; this is Android's shell"
exec /system/bin/sh -i
