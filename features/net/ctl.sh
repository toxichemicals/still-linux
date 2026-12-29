#!/system/bin/sh
# Wi-Fi fallback for sl-drm take; TTY takeover keeps Android networking. ctl.sh setup|on|off|status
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
stop_android_wifi() {
  # Android may bring its supplicant back while system_server is alive.
  setprop ctl.stop wpa_supplicant
  setprop ctl.stop vendor.wpa_supplicant
}
publish_dns() {
  # Android's resolver consumes net.dns*; distro resolv.conf is refreshed too.
  servers=${1:-1.1.1.1 8.8.8.8}
  n=1
  for d in $servers; do
    case "$d" in *[!0-9.]*|'') continue ;; esac
    setprop "net.dns$n" "$d"
    n=$((n + 1))
    [ "$n" -le 4 ] || break
  done
  while [ "$n" -le 4 ]; do setprop "net.dns$n" ''; n=$((n + 1)); done
  echo "$servers" > "$DATA/dns"
  roots=$DATA/distros
  for f in "$roots"/*/etc/resolv.conf; do
    [ -f "$f" ] || continue
    tmp=$f.sl-net
    : > "$tmp"
    for d in $servers; do echo "nameserver $d" >> "$tmp"; done
    [ -s "$tmp" ] && mv "$tmp" "$f" || rm -f "$tmp"
  done
}
supplicant() {
  for f in ${SL_WPA:-/vendor/bin/hw/wpa_supplicant /system/bin/wpa_supplicant /apex/com.android.wifi/bin/wpa_supplicant}; do
    [ -x "$f" ] && { echo "$f"; return 0; }
  done
  return 1
}

up() {
  wpa=$(supplicant) || { log "no wpa_supplicant found"; return 1; }
  log "connecting on $IF with $wpa"
  mkdir -p "$RUN"
  stop_android_wifi # Android's copy, so they do not fight
  if ! ip link show "$IF" > /dev/null 2>&1 && [ -e /dev/wlan ]; then
    echo ON > /dev/wlan; sleep 3 # Qualcomm: load the Wi-Fi driver again
  fi
  ip link set "$IF" up || { log "cannot bring up $IF"; ip link; return 1; }
  : > "$RUN/active"
  echo "$(date) starting wpa_supplicant with nl80211 on $IF (verbose log)" > "$RUN/wpa.log"
  ip link show "$IF" >> "$RUN/wpa.log" 2>&1
  "$wpa" -dd -i "$IF" -D nl80211 -c "$CONF" >> "$RUN/wpa.log" 2>&1 3>&- &
  echo $! > "$RUN/wpa.pid"
  sleep 1
  if kill -0 "$(cat "$RUN/wpa.pid")" 2>/dev/null; then
    log "wpa_supplicant started (pid $(cat "$RUN/wpa.pid"))"
  else
    log "wpa_supplicant exited during startup"; tail -n 40 "$RUN/wpa.log"
  fi
  # keeps running to renew the lease
  "$BB" udhcpc -f -i "$IF" -s "$DIR/dhcp.sh" > "$RUN/dhcp.log" 2>&1 3>&- &
  echo $! > "$RUN/dhcp.pid"
  n=0
  while ! has_ip && [ "$n" -lt 30 ]; do sleep 1; n=$((n + 1)); done
  if has_ip; then
    log "connected: $(ip -4 addr show "$IF" | grep 'inet ')"
    echo "--- recent Wi-Fi/DHCP output ---"; tail -n 30 "$RUN/wpa.log" "$RUN/dhcp.log"
  else
    log "no address after 30s"; tail -n 20 "$RUN/wpa.log" "$RUN/dhcp.log"
    return 1
  fi
}

down() {
  kill_pid watch net/ctl.sh
  kill_pid daemon net/ctl.sh
  if [ -f "$RUN/active" ]; then
    kill_pid dhcp udhcpc
    kill_pid wpa wpa_supplicant
    ip rule del from all lookup main pref 9000 2>/dev/null
    ip addr flush dev "$IF" 2>/dev/null
    rm -f "${RUN:?}/active"
  fi
  if [ -f "$RUN/android-stopped" ]; then
    rm -f "$RUN/android-stopped"
    publish_dns "$(cat "$RUN/previous-dns" 2>/dev/null)"
    rm -f "$RUN/previous-dns"
    setprop ctl.start wpa_supplicant
    setprop ctl.start vendor.wpa_supplicant
  fi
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
    stop_android_wifi
    up
    lost=0
  done
}

android_takeover() {
  mkdir -p "$RUN"
  echo $$ > "$RUN/daemon.pid"
  log "keeping Android Wi-Fi and NetworkStack in control"
  if [ "$(getprop init.svc.netd)" != running ]; then
    log "netd is not running; asking Android init to start it"
    setprop ctl.start netd
  fi
  /system/bin/cmd wifi set-wifi-enabled enabled 2>&1
  previous=__initial__
  while :; do
    state="$(ip -4 addr show "$IF" 2>/dev/null | grep 'inet '; ip -4 route show default 2>/dev/null)"
    [ "$state" = "$previous" ] || {
      log "Android network state changed: ${state:-no IPv4 address or default route}"
      previous=$state
    }
    if [ "$(getprop init.svc.netd)" != running ]; then
      log "netd stopped; asking Android init to start it"
      setprop ctl.start netd
    fi
    sleep 10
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
  echo "saved; used when Wi-Fi drops during non-TTY sl-drm take"
}

case "$1" in
  setup) setup ;;
  on) [ -f "$CONF" ] || { echo "run: sl-ctl net setup"; exit 1; }; echo on > "$DATA/enabled"; echo "net: on" ;;
  off) mkdir -p "$DATA"; echo off > "$DATA/enabled"; echo "net: off" ;;
  status)
    if enabled; then echo "net: on (configured)"; else echo "net: off"; fi
    if has_ip; then echo "link: has IPv4 address"; else echo "link: no IPv4 address"; fi
    p=$(cat "$RUN/daemon.pid" 2>/dev/null)
    if [ -n "$p" ] && grep -q 'net/ctl.sh' "/proc/$p/cmdline" 2>/dev/null; then
      echo "manager: running (pid $p)"
    else
      echo "manager: stopped"
    fi
    echo "default route:"
    ip -4 route show default 2>/dev/null
    echo "routing rules:"
    ip rule show 2>/dev/null ;;
  watch) enabled && watch ;;
  daemon) android_takeover ;;
  dns) publish_dns "$2" ;;
  takeover) android_takeover ;;
  down) down ;;
  *) echo "usage: sl-ctl net setup|on|off|status|takeover"; exit 1 ;;
esac
