#!/system/bin/sh
MODDIR=$1
DATA=/data/adb/still-linux/ssh
SSHD=$MODDIR/features/ssh/bin/sshd
KEYGEN=$MODDIR/features/ssh/bin/ssh-keygen
log() { echo "$(date) ssh: $*" >> /data/adb/still-linux/log; }

[ -f "$SSHD" ] || { log "sshd not bundled yet"; exit 0; }
chmod 755 "$SSHD" "$KEYGEN"
[ -f "$DATA/host_ed25519" ] || "$KEYGEN" -q -t ed25519 -N '' -f "$DATA/host_ed25519"
"$SSHD" -f "$MODDIR/features/ssh/sshd_config" -E "$DATA/sshd.log" || log "sshd failed to start"
