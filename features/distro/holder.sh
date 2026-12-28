# holder.sh NAME ROOT PIDFILE [EXTRA]: mount everything, then stay alive.
# Runs inside "unshare -m", so these mounts exist only in this namespace.
BB=${SL_BB:-/data/adb/magisk/busybox}
R=$2
m() { "$BB" mount "$@" || exit 1; }
# nothing mounted below may spread back to Android
m --make-rprivate /
# Android mounts /data nosuid,nodev, which would break sudo and su
m -o bind "$R" "$R"
m -o remount,bind,suid,dev "$R"
mkdir -p "$R/proc" "$R/sys" "$R/dev" "$R/tmp" "$R/run" "$R/mnt"
m -t proc proc "$R/proc"
m -o rbind /sys "$R/sys"
m -o rbind /dev "$R/dev"
mkdir -p /dev/shm
m -t tmpfs -o mode=1777,nosuid,nodev tmpfs "$R/dev/shm"
m -t tmpfs -o mode=1777,nosuid,nodev tmpfs "$R/tmp"
m -t tmpfs -o mode=755,nosuid,nodev tmpfs "$R/run"
if [ -d /storage/emulated/0 ] && mkdir -p "$R/sdcard"; then
  "$BB" mount -o bind /storage/emulated/0 "$R/sdcard" || echo "shared storage not mounted"
fi
[ -z "$4" ] || m -o bind "$4" "$R/mnt"
echo $$ > "$3"
while :; do "$BB" sleep 86400; done
