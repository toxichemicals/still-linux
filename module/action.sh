#!/system/bin/sh
# Magisk's Action button: a menu driven by the volume keys.
CTL=${0%/*}/features/ssh/ctl.sh

key() { # prints up or down, fails after 30s without a key
  end=$(($(date +%s) + 30))
  while [ "$(date +%s)" -lt "$end" ]; do
    case "$(timeout 5 getevent -qlc 1 2>/dev/null)" in
      *KEY_VOLUMEUP*DOWN*) echo up; return 0 ;;
      *KEY_VOLUMEDOWN*DOWN*) echo down; return 0 ;;
    esac
  done
  return 1
}

sh "$CTL" status
echo "Volume DOWN = next item, Volume UP = select"
i=0
while true; do
  case $i in
    0) label="Stop daemon"; cmd=stop ;;
    1) label="Start daemon"; cmd=start ;;
    2) label="Toggle start on boot"; cmd=boot ;;
    3) label="Toggle login mode (key / password)"; cmd=login ;;
    4) label="Change port (22 / 2222 / 8022)"; cmd=port ;;
    5) label="Enable/Disable sl-ctl"; cmd=cli ;;
    6) label="Screen: probe (safe)"; cmd=probe ;;
    7) label="Screen: TAKE OVER for 10s (may reboot the phone)"; cmd=take ;;
    8) label="Exit"; cmd= ;;
  esac
  echo "> $label"
  k=$(key) || { echo "Timed out."; exit 0; }
  if [ "$k" = down ]; then i=$(((i + 1) % 9)); continue; fi
  [ -n "$cmd" ] || exit 0
  case "$cmd" in
    cli) sh "${0%/*}/features/cli/toggle.sh" ;;
    probe|take) sh "${0%/*}/features/drm/ctl.sh" "$cmd" ;;
    *) sh "$CTL" "$cmd" ;;
  esac
done
