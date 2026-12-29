#!/system/bin/sh
# SL-Net keeps Android's Wi-Fi stack in control and asks it to recover lost links.
DIR=$(cd "${0%/*}" && pwd)
DATA=${SL_DATA:-/data/adb/still-linux}/net
RUN=${SL_RUN:-/dev/still-linux-net}
IF=wlan0
SERVICES=/data/adb/still-linux/services
SERVICE=$SERVICES/sl-net.serv
STATE=$DATA/android-state

log() { echo "$(date) sl-net: $*"; }
set_state() { printf '%s\n' "$*" > "$STATE"; }
enabled() { [ "$(cat "$DATA/enabled" 2>/dev/null)" = on ]; }
has_ip() { ip -4 addr show "$IF" 2>/dev/null | grep -q 'inet '; }
route_ok() {
  has_ip && ip -4 route get 9.9.9.9 2>/dev/null | grep -q " dev $IF"
}
service_running() { [ "$(getprop "init.svc.$1")" = running ]; }

write_service() {
  mkdir -p "$SERVICES"
  cat > "$SERVICE" <<EOF
enabled=$1
autorestart=y
shell=/system/bin/sh
path=/system/bin:/system/xbin:/vendor/bin:/data/adb/magisk
exec=/system/bin/sh $DIR/ctl.sh daemon
EOF
  chmod 600 "$SERVICE"
}

setup() {
  mkdir -p "$DATA"
  echo on > "$DATA/enabled"
  write_service y
  echo "SL-Net will keep Android Wi-Fi in control during the SL TTY. No Wi-Fi password is needed."
}

request_android_wifi() {
  # Android's Wi-Fi service owns the supplicant and its vendor HAL.
  /system/bin/cmd wifi set-wifi-enabled enabled >/dev/null 2>&1
  if ! service_running wpa_supplicant; then
    setprop ctl.start wpa_supplicant >/dev/null 2>&1
  fi
  if ! service_running wificond; then
    setprop ctl.start wificond >/dev/null 2>&1
  fi
}

daemon() {
  enabled || { set_state "STOPPED: disabled"; return 0; }
  mkdir -p "$DATA" "$RUN"
  echo $$ > "$RUN/guardian.pid"
  set_state "RUNNING: Android Wi-Fi guardian"
  log "started; leaving Android Wi-Fi, supplicant, and routes in control"
  trap 'rm -f "$RUN/guardian.pid"; set_state "STOPPED: TTY service ended"' EXIT
  trap 'exit 0' HUP INT TERM

  lost=0 last_recovery=0 last_state="RUNNING: Android Wi-Fi guardian"
  while enabled; do
    if route_ok; then
      lost=0
      last_recovery=0
      state="RUNNING: Android Wi-Fi guardian"
    else
      lost=$((lost + 5))
      state="RECOVERING: Android Wi-Fi route missing (${lost}s)"
      if [ "$last_recovery" -eq 0 ] || [ "$((lost - last_recovery))" -ge 20 ]; then
        log "route missing; requesting Android Wi-Fi recovery"
        request_android_wifi
        last_recovery=$lost
      fi
    fi
    if [ "$state" != "$last_state" ]; then set_state "$state"; last_state=$state; fi
    sleep 5
  done
  set_state "STOPPED: disabled"
  rm -f "$RUN/guardian.pid"
}

status() {
  if enabled; then echo "net: on (Android Wi-Fi guardian configured)"; else echo "net: off"; fi
  p=$(cat "$RUN/guardian.pid" 2>/dev/null)
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
    echo "SL-Net: running (pid $p)"
  else
    echo "SL-Net: stopped"
  fi
  echo "SL-Net state: $(cat "$STATE" 2>/dev/null || echo no-state-record)"
  echo "Android services: system_server=$(pidof system_server 2>/dev/null) zygote=$(getprop init.svc.zygote) netd=$(getprop init.svc.netd) wificond=$(getprop init.svc.wificond) wpa_supplicant=$(getprop init.svc.wpa_supplicant)"
  if has_ip; then echo "wlan0 IPv4: $(ip -4 addr show "$IF" 2>/dev/null | grep 'inet ')"; else echo "wlan0 IPv4: missing"; fi
  echo "route lookup 9.9.9.9:"; ip -4 route get 9.9.9.9 2>&1
  echo "service definition: $SERVICE"; cat "$SERVICE" 2>/dev/null
  echo "recent SL-Net log:"; tail -n 40 "$DATA/sl-logs/boxd/journals/sl-net.log" 2>/dev/null
}

case "$1" in
  setup) setup ;;
  on)
    mkdir -p "$DATA"; echo on > "$DATA/enabled"; write_service y
    echo "net: on (Android Wi-Fi guardian starts with the SL TTY)" ;;
  off)
    mkdir -p "$DATA"; echo off > "$DATA/enabled"; write_service n
    set_state "STOPPED: disabled"
    echo "net: off" ;;
  status) status ;;
  daemon) daemon ;;
  takeover) daemon ;;
  down) rm -f "$RUN/guardian.pid"; set_state "STOPPED: TTY service ended" ;;
  watch) echo "SL-Net is supervised by BoxD in TTY mode" ;;
  *) echo "usage: sl-ctl net setup|on|off|status"; exit 1 ;;
esac
