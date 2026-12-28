#!/system/bin/sh
# Install or remove sl-ctl. "toggle.sh sync <moddir>" reapplies the saved choice.
MODDIR=${2:-$(cd "${0%/*}/../.." && pwd)}
SRC=$MODDIR/features/cli/sl-ctl
FLAG=/data/adb/still-linux/sl-ctl
TBIN=/data/data/com.termux/files/usr/bin

add() {
  mkdir -p "$MODDIR/system/bin"
  cp "$SRC" "$MODDIR/system/bin/sl-ctl"
  chmod 755 "$MODDIR/system/bin/sl-ctl"
  printf '#!/system/bin/sh\nexec sl-ctl drm "${@:-take}"\n' > "$MODDIR/system/bin/sl-drm"
  chmod 755 "$MODDIR/system/bin/sl-drm"
  printf '#!/system/bin/sh\nexec sl-ctl distro enter "$@"\n' > "$MODDIR/system/bin/sl-sh"
  chmod 755 "$MODDIR/system/bin/sl-sh"
  echo "sl-ctl: system command ready after a reboot"
  if [ -d "$TBIN" ]; then
    sed '1s|.*|#!/data/data/com.termux/files/usr/bin/sh|' "$SRC" > "$TBIN/sl-ctl"
    chown "$(stat -c %u:%g "$TBIN")" "$TBIN/sl-ctl"
    chcon "$(ls -Zd "$TBIN" | awk '{print $1}')" "$TBIN/sl-ctl" 2>/dev/null
    chmod 700 "$TBIN/sl-ctl"
    echo "sl-ctl: added to Termux (allow Termux in Magisk when asked)"
  else
    echo "sl-ctl: Termux not found, skipped"
  fi
}
remove() {
  rm -f "$MODDIR/system/bin/sl-ctl" "$MODDIR/system/bin/sl-drm" "$MODDIR/system/bin/sl-sh" "$TBIN/sl-ctl"
  echo "sl-ctl: removed (system command goes away after a reboot)"
}

case "$1" in
  sync) if [ -f "$FLAG" ]; then add; fi ;;
  *)
    if [ -f "$FLAG" ]; then act=remove; rm "$FLAG"; else act=add; : > "$FLAG"; fi
    $act
    # a pending update replaces the module folder at reboot, so change it too
    NEXT=/data/adb/modules_update/still-linux
    if [ -d "$NEXT/features/cli" ]; then MODDIR=$NEXT SRC=$NEXT/features/cli/sl-ctl; $act >/dev/null; fi ;;
esac
