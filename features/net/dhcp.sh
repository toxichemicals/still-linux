#!/system/bin/sh
# udhcpc calls this with the lease in environment variables.
case "$1" in
  bound|renew)
    ip addr flush dev "$interface"
    ip addr add "$ip/$mask" dev "$interface"
    echo "DHCP $1: address=$ip/$mask router=${router:-none} dns=${dns:-none}"
    for r in $router; do ip route replace default via "$r" dev "$interface"; break; done
    # Publish DHCP-provided DNS to Android and any running distro.
    /system/bin/sh "${0%/*}/ctl.sh" dns "$dns"
    # Android routes by policy; make the normal table apply
    ip rule del from all lookup main pref 9000 2>/dev/null
    ip rule add from all lookup main pref 9000
    echo "routes after DHCP:"
    ip -4 route show
    echo "rules after DHCP:"
    ip rule show ;;
  deconfig) ip addr flush dev "$interface" ;;
esac
