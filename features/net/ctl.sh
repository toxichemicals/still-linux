#!/system/bin/sh
# Wi-Fi without Android, for "sl-drm take". ctl.sh setup|on|off|status
# Internal: watch (brings Wi-Fi up if Android drops it), down (undo that).
DIR=$(cd "${0%/*}" && pwd)
DATA=${SL_DATA:-/data/adb/still-linux}/net
RUN=${SL_RUN:-/dev/still-linux-net}
BB=${SL_BB:-/data/adb/magisk/busybox}
IF=wlan0
CONF=$DATA/wpa.conf
log() { echo "$(date) net: $*"; }
has_ip() { ip -4 addr show "$IF" 2>/dev/null | grep -q 'inet '; }
enabled() { [ "$(cat "$DATA/enabled" 2>/dev/null)" = on ] && [ -f "$CONF" ]; }
kill_pid() { # only if it is still the program we started
  p=$(cat "$RUN/$1.pid" 2>/dev/null)
  [ -n "$p" ] && grep -q "$2" "/proc/$p/cmdline" 2>/dev/null && kill "$p" 2>/dev/null
  rm -f "${RUN:?}/${1:?}.pid"
}
supplicant() {
  for f in ${SL_WPA:-/vendor/bin/hw/wpa_supplicant /system/bin/wpa_supplicant /apex/com.android.wifi/bin/wpa_supplicant}; do
    [ -x "$f" ] && { echo "$f"; return 0; }
  done
  return 1
}

up() {
  wpa=$(supplicant) || { log "no wpa_supplicant found"; return 1; }
  log "$IF has no address; connecting with $wpa"
  mkdir -p "$RUN"
  setprop ctl.stop wpa_supplicant # Android's copy, so they do not fight
  if ! ip link show "$IF" > /dev/null 2>&1 && [ -e /dev/wlan ]; then
    echo ON > /dev/wlan; sleep 3 # Qualcomm: load the Wi-Fi driver again
  fi
  ip link set "$IF" up || { log "cannot bring up $IF"; ip link; return 1; }
  : > "$RUN/active"
  "$wpa" -i "$IF" -D nl80211 -c "$CONF" > "$RUN/wpa.log" 2>&1 3>&- &
  echo $! > "$RUN/wpa.pid"
  # keeps running to renew the lease
  "$BB" udhcpc -f -i "$IF" -s "$DIR/dhcp.sh" > "$RUN/dhcp.log" 2>&1 3>&- &
  echo $! > "$RUN/dhcp.pid"
  n=0
  while ! has_ip && [ "$n" -lt 30 ]; do sleep 1; n=$((n + 1)); done
  if has_ip; then
    log "connected: $(ip -4 addr show "$IF" | grep 'inet ')"
  else
    log "no address after 30s"; tail -n 20 "$RUN/wpa.log" "$RUN/dhcp.log"
    return 1
  fi
}

down() {
  kill_pid watch net/ctl.sh
  [ -f "$RUN/active" ] || return 0
  kill_pid dhcp udhcpc
  kill_pid wpa wpa_supplicant
  ip rule del from all lookup main pref 9000 2>/dev/null
  ip addr flush dev "$IF" 2>/dev/null
  rm -f "${RUN:?}/active"
  log "stopped"
}

watch() {
  mkdir -p "$RUN"
  echo $$ > "$RUN/watch.pid"
  lost=0
  while :; do
    sleep 3
    if has_ip; then lost=0; continue; fi
    lost=$((lost + 1))
    [ "$lost" -ge 2 ] || continue
    if [ -f "$RUN/active" ]; then
      [ "$lost" -ge 20 ] || continue # give a lost link a minute to return
      kill_pid dhcp udhcpc; kill_pid wpa wpa_supplicant
    fi
    up
    lost=0
  done
}

setup() {
  printf 'Wi-Fi name (SSID): '; read -r ssid
  [ -n "$ssid" ] || { echo "no name given"; exit 1; }
  printf 'Password, input is visible (empty for an open network): '; read -r pw
  if [ -n "$pw" ] && { [ "${#pw}" -lt 8 ] || [ "${#pw}" -gt 63 ]; }; then
    echo "a WPA password is 8 to 63 characters"; exit 1
  fi
  mkdir -p "$DATA"
  (
    umask 077
    {
      printf 'network={\n  ssid="%s"\n  scan_ssid=1\n' "$ssid"
      if [ -n "$pw" ]; then printf '  key_mgmt=WPA-PSK\n  psk="%s"\n' "$pw"; else printf '  key_mgmt=NONE\n'; fi
      printf '}\n'
    } > "$CONF"
  )
  echo on > "$DATA/enabled"
  echo "saved; used when Wi-Fi drops during sl-drm take"
}

case "$1" in
  setup) setup ;;
  on) [ -f "$CONF" ] || { echo "run: sl-ctl net setup"; exit 1; }; echo on > "$DATA/enabled"; echo "net: on" ;;
  off) mkdir -p "$DATA"; echo off > "$DATA/enabled"; echo "net: off" ;;
  status) if enabled; then echo "net: on"; else echo "net: off"; fi; ip -4 addr show "$IF" 2>/dev/null | grep 'inet ' ;;
  watch) enabled && watch ;;
  down) down ;;
  *) echo "usage: sl-ctl net setup|on|off|status"; exit 1 ;;
esac
