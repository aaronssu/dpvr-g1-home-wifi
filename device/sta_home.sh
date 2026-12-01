#!/bin/sh
# sta_home.sh - replace the mode-2 AP with a station link to the home router.
#
# Runs on the glasses. Joins the network in
# /etc/wifi/wpa_supplicant/wpa_supplicant.conf, fixes the xradio power-save
# quirk after DHCP, and watches the link.
#
# Usage: sta_home.sh [--ap-only]
#   --ap-only   skip the join and raise the backup AP (used when a boot never
#               started the mode-2 AP).
trap '' HUP
export PATH=/mnt/UDISK/data/usr/sbin:/mnt/UDISK/data/bin:/usr/sbin:/sbin:/bin
export LD_LIBRARY_PATH=/mnt/UDISK/data/lib:/mnt/UDISK/lib:/mnt/UDISK/data/usr/lib

OFF=/mnt/UDISK/sta_home.off
PIDF=/tmp/sta_home.pid
LOG=/mnt/UDISK/sta_home.log
WPA_CONF=/etc/wifi/wpa_supplicant/wpa_supplicant.conf
AP_CONF=/mnt/UDISK/ap_backup.conf

AP_ONLY=0
[ "${1:-}" = "--ap-only" ] && AP_ONLY=1
[ "$AP_ONLY" = 0 ] && [ -f "$OFF" ] && exit 0
[ -f "$PIDF" ] && [ -d "/proc/$(cat "$PIDF" 2>/dev/null)" ] && exit 0
echo $$ >"$PIDF"
read -r _up _ </proc/uptime
echo "=== sta_home start (uptime $_up) ===" >>"$LOG"

lg() {
    read -r _u _ </proc/uptime
    echo "[$_u] $*" >>"$LOG"
    sync
}

kill_list() {
    for _sig in "" -9; do
        for _p in "$@"; do
            _pids=$(pidof "$_p" 2>/dev/null)
            [ -n "$_pids" ] && kill $_sig $_pids 2>/dev/null
        done
        sleep 1
    done
}

ps_off() {
    # Force a cfg80211/mac80211 state change so the xradio firmware receives
    # WSM_SET_PM(ACTIVE). Must run after udhcpc sets the IPv4 address.
    # At or above 68 C the supervisor may be in stage 2; leave power save alone.
    _pt=$(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null)
    [ "${_pt:-0}" -ge 68000 ] && return 0
    iw dev wlan0 set power_save on 2>/dev/null
    sleep 1
    iw dev wlan0 set power_save off 2>/dev/null
}

get_ip() {
    ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p'
}

get_gw() {
    _g=$(route -n 2>/dev/null | sed -n 's/^0\.0\.0\.0  *\([0-9.]*\) .*/\1/p')
    echo "${_g:-192.168.1.1}"
}

get_rx_pkts() {
    iw dev wlan0 link 2>/dev/null | sed -n 's/.*RX:.*(\([0-9]*\) packets).*/\1/p'
}

fallback_ap() {
    lg "FALLBACK_AP: $*"
    kill_list ai_glass_download wpa_supplicant udhcpc hostapd dnsmasq
    ifconfig wlan0 0.0.0.0 down 2>/dev/null
    iw dev wlan0 set type AP 2>>"$LOG"
    ifconfig wlan0 192.168.31.1 netmask 255.255.255.0 up 2>>"$LOG"
    hostapd -B "$AP_CONF" >>"$LOG" 2>&1
    dnsmasq -C /etc/wifi/dnsmasq.conf >>"$LOG" 2>&1
    lg "FALLBACK_AP ready (no media server)"
    rm -f "$PIDF"
    exit 0
}

[ "$AP_ONLY" = 1 ] && fallback_ap "ap-only (mode-2 AP was not started)"

join_sta() {
    kill_list ai_glass_download hostapd dnsmasq wpa_supplicant udhcpc
    ifconfig wlan0 0.0.0.0 down 2>/dev/null
    iw dev wlan0 set type managed 2>>"$LOG"
    ifconfig wlan0 up 2>>"$LOG"
    wpa_supplicant -D nl80211 -i wlan0 -c "$WPA_CONF" -B >>"$LOG" 2>&1
    _wrc=$?
    lg "wpa_start rc=$_wrc"
    [ "$_wrc" != 0 ] && return 1

    _i=0
    while [ $_i -lt 18 ]; do
        iw dev wlan0 link 2>/dev/null | grep -q "Connected to" && break
        sleep 1
        _i=$((_i + 1))
    done
    if ! iw dev wlan0 link 2>/dev/null | grep -q "Connected to"; then
        lg "assoc timeout (${_i}s)"
        return 1
    fi
    lg "assoc ok (${_i}s)"

    udhcpc -i wlan0 -s /etc/wifi/wmg_udhcpc.script -b -p /tmp/udhcpc.pid >>"$LOG" 2>&1
    _i=0
    IP=""
    while [ $_i -lt 20 ]; do
        IP=$(get_ip)
        [ -n "$IP" ] && break
        sleep 1
        _i=$((_i + 1))
    done
    [ -z "$IP" ] && { lg "dhcp timeout"; return 1; }

    # xradio re-arms firmware power save when IPv4 is set; toggle it off now.
    # TX power is owned by ap_keep.sh's thermal governor, not by this script.
    ps_off

    GW=$(get_gw)
    if ping -c 2 -W 2 "$GW" >/dev/null 2>&1; then
        lg "STA OK ip=$IP gw=$GW ps=$(iw dev wlan0 get power_save 2>/dev/null)"
        return 0
    fi
    lg "gw ping failed ip=$IP gw=$GW"
    return 1
}

if ! join_sta; then
    lg "retry initial join"
    sleep 2
    join_sta || fallback_ap "initial join failed"
fi

FAILS=0
RECOV=0
PREV_RX=$(get_rx_pkts)
[ -z "$PREV_RX" ] && PREV_RX=0
PREV_IP=$(get_ip)

while :; do
    if [ "$FAILS" -gt 0 ]; then sleep 8; else sleep 20; fi

    # Live kill switch: return to the backup AP without a reboot.
    [ -f "$OFF" ] && fallback_ap "disabled via sta_home.off"

    if ! pidof udhcpc >/dev/null 2>&1; then
        udhcpc -i wlan0 -s /etc/wifi/wmg_udhcpc.script -b -p /tmp/udhcpc.pid >>"$LOG" 2>&1
        sleep 2
        ps_off
        lg "restarted udhcpc"
    fi

    LINK_OK=0
    ASSOC_OK=0
    if pidof wpa_supplicant >/dev/null 2>&1 && iw dev wlan0 link 2>/dev/null | grep -q "Connected to"; then
        ASSOC_OK=1
        IP=$(get_ip)
        GW=$(get_gw)
        if [ -n "$IP" ] && ping -c 1 -W 3 "$GW" >/dev/null 2>&1; then
            LINK_OK=1
        elif [ -n "$IP" ] && ping -c 2 -W 2 "$GW" >/dev/null 2>&1; then
            LINK_OK=1
        fi
    fi

    if [ "$LINK_OK" = 1 ]; then
        CUR_RX=$(get_rx_pkts)
        [ -z "$CUR_RX" ] && CUR_RX=0
        if [ "$CUR_RX" -lt "$PREV_RX" ] || [ "$IP" != "$PREV_IP" ] || [ "$FAILS" -gt 0 ]; then
            ps_off
            lg "re-applied ps_off (rx $PREV_RX->$CUR_RX ip=$IP fails=$FAILS)"
        fi
        PREV_RX=$CUR_RX
        PREV_IP=$IP
        FAILS=0
        RECOV=0
        continue
    fi

    FAILS=$((FAILS + 1))
    lg "link check failed (assoc=$ASSOC_OK fails=$FAILS recov=$RECOV)"
    if [ "$ASSOC_OK" = 0 ] || [ "$FAILS" -ge 2 ]; then
        RECOV=$((RECOV + 1))
        lg "recovering STA (attempt $RECOV)"
        if join_sta; then
            FAILS=0
            RECOV=0
            PREV_RX=$(get_rx_pkts)
            [ -z "$PREV_RX" ] && PREV_RX=0
            PREV_IP=$(get_ip)
        elif [ "$RECOV" -ge 3 ]; then
            fallback_ap "3 recovery attempts failed"
        fi
    fi
done
