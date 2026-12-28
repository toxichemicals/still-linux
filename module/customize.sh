# Sourced by Magisk during install.
DATA=/data/adb/still-linux/ssh
mkdir -p "$DATA"
[ -f "$DATA/authorized_keys" ] || : > "$DATA/authorized_keys"
chmod 700 /data/adb/still-linux "$DATA"
chmod 600 "$DATA/authorized_keys"
ui_print "- Put your public key in $DATA/authorized_keys"
set_perm_recursive "$MODPATH/features/ssh/bin" 0 0 0755 0755
