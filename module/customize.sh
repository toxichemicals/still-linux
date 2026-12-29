# Sourced by Magisk during install.
VERSION=$(sed -n 's/^version=//p' "$MODPATH/module.prop")
ui_print "- Still Linux version: ${VERSION:-unknown}"
DATA=/data/adb/still-linux/ssh
mkdir -p "$DATA"
[ -f "$DATA/authorized_keys" ] || : > "$DATA/authorized_keys"
chmod 700 /data/adb/still-linux "$DATA"
chmod 600 "$DATA/authorized_keys"
ui_print "- Put your public key in $DATA/authorized_keys"
set_perm_recursive "$MODPATH/features/ssh/bin" 0 0 0755 0755
set_perm_recursive "$MODPATH/features/drm/bin" 0 0 0755 0755
set_perm_recursive "$MODPATH/features/boxd/bin" 0 0 0755 0755

# Start SSH now, without a reboot. The binaries expect to live in modules/,
# which Magisk only fills at the next boot, so copy them there early.
LIVE=/data/adb/modules/still-linux
mkdir -p "$LIVE"
rm -rf "$LIVE/features" # a running binary cannot be overwritten
cp -r "$MODPATH/features" "$LIVE/"
chmod 755 "$LIVE"/features/ssh/bin/*
cp "$MODPATH/action.sh" "$LIVE/"
chmod 755 "$LIVE"/features/drm/bin/*
chmod 755 "$LIVE"/features/boxd/bin/*
sh "$LIVE/features/ssh/ctl.sh" start
sh "$LIVE/features/cli/toggle.sh" sync "$MODPATH" # keep sl-ctl across updates
ui_print "- Control SSH with the Action button (after one reboot)"
