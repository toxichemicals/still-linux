#!/system/bin/sh
MODDIR=$1
DATA=/data/adb/still-linux/ssh
SSHD=$MODDIR/features/ssh/bin/sshd
KEYGEN=$MODDIR/features/ssh/bin/ssh-keygen
LOGDIR=/data/adb/still-linux/sl-logs
SHARED=/sdcard/Download/sl-logs
log() {
  line="$(date) ssh: $*"
  stamp=$(date +%Y%m%d-%H%M%S)
  if mkdir -p "$LOGDIR" 2>/dev/null; then
    echo "$line" >> "$LOGDIR/$stamp-log.txt"
    echo "$line" >> "$LOGDIR/latest-log.txt"
    if mkdir -p "$SHARED" 2>/dev/null; then
      echo "$line" >> "$SHARED/$stamp-log.txt"
      echo "$line" >> "$SHARED/latest-log.txt"
    fi
  else
    echo "$line" >&2
  fi
}

[ -f "$SSHD" ] || { log "sshd missing from module"; exit 0; }
mkdir -p /data/adb/still-linux/root /data/adb/still-linux/empty
chmod 700 /data/adb/still-linux/root
chmod 755 /data/adb/still-linux/empty
chmod 755 "$SSHD" "$KEYGEN"
# replace a running listener; open sessions stay connected
PID=$(cat "$DATA/sshd.pid" 2>/dev/null)
[ -n "$PID" ] && grep -q sshd "/proc/$PID/cmdline" 2>/dev/null && kill "$PID" && sleep 1
[ -f "$DATA/host_ed25519" ] || "$KEYGEN" -q -t ed25519 -N '' -f "$DATA/host_ed25519"
PORT=$(cat "$DATA/port" 2>/dev/null || echo 22)
PW=no ROOT=prohibit-password
[ "$(cat "$DATA/login" 2>/dev/null)" = password ] && PW=yes ROOT=yes
"$SSHD" -f "$MODDIR/features/ssh/sshd_config" -p "$PORT" \
  -o PasswordAuthentication=$PW -o PermitRootLogin=$ROOT -E "$DATA/sshd.log" || log "sshd failed to start"
