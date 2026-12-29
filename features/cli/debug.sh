#!/system/bin/sh
# debug.sh screenshot|copy-shell-logs
DATA=/data/adb/still-linux
LOGDIR=$DATA/sl-logs
SHARED=/sdcard/Download/sl-logs
stamp=$(date +%Y%m%d-%H%M%S)
mkdir -p "$LOGDIR" || { echo "cannot write to $LOGDIR"; exit 1; }
log=$LOGDIR/$stamp-log.txt
latest=$LOGDIR/latest-log.txt
say() {
  line="$(date) debug: $*"
  echo "$line" | tee -a "$log" >> "$latest"
  if mkdir -p "$SHARED" 2>/dev/null; then echo "$line" >> "$SHARED/$stamp-log.txt"; echo "$line" >> "$SHARED/latest-log.txt"; fi
}

case "$1" in
  record-screenshot)
    [ -n "$2" ] || { say "screenshot capture failed: no output path"; exit 1; }
    say "saved TTY framebuffer screenshot: $2" ;;
  screenshot)
    file=$SHARED/$stamp-screenshot.png
    mkdir -p "$SHARED" || exit 1
    if /system/bin/screencap -p "$file"; then
      say "saved screenshot: $file"
    else
      rm -f "$file"
      say "screenshot capture failed"
      exit 1
    fi ;;
  copy-shell-logs)
    dest=$LOGDIR/$stamp-shell-logs
    mkdir -p "$dest" || { say "cannot create $dest"; exit 1; }
    copied=0
    copy() {
      [ -f "$1" ] || return 0
      cp "$1" "$dest/$2" && copied=$((copied + 1))
    }
    copy "$DATA/root/.bash_history" still-linux-root-bash_history
    copy "$DATA/ssh/sshd.log" sshd.log
    copy "$DATA/log" still-linux.log
    copy "$DATA/drm-logs/latest-log.txt" drm-latest-log.txt
    copy "$DATA/sl-logs/boxd/journals/sl-net.log" sl-net-boxd.log
    copy "$DATA/net/android-state" sl-net-state.txt
    for d in "$DATA"/distros/*; do
      [ -d "$d/root" ] || continue
      name=${d##*/}
      copy "$d/root/.bash_history" "$name-bash_history"
    done
    for f in /dev/still-linux-distro/*.log; do
      [ -f "$f" ] || continue
      copy "$f" "distro-${f##*/}"
    done
    if mkdir -p "$SHARED" 2>/dev/null; then cp -a "$dest" "$SHARED/" 2>/dev/null; fi
    say "copied $copied available shell and SL diagnostic logs to $dest" ;;
  *) echo "usage: debug.sh screenshot|copy-shell-logs"; exit 1 ;;
esac
