#!/system/bin/sh
# udhcpc calls this with the lease in environment variables.
case "$1" in
  bound|renew)
    ip addr flush dev "$interface"
    ip addr add "$ip/$mask" dev "$interface"
    for r in $router; do ip route replace default via "$r" dev "$interface"; break; done
    # Android routes by policy; make the normal table apply
    ip rule del from all lookup main pref 9000 2>/dev/null
    ip rule add from all lookup main pref 9000 ;;
  deconfig) ip addr flush dev "$interface" ;;
esac
