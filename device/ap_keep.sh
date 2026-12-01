#!/bin/sh
# ap_keep.sh - mode-2 supervisor: keeps the AGLINK download session alive,
# starts the station-mode watchdog, and enforces a 3-stage thermal policy.
#
# Installed at /mnt/UDISK/ap_keep.sh and launched by /etc/init.d/S97apkeep.
trap '' HUP
export PATH=/mnt/UDISK/data/usr/sbin:/mnt/UDISK/data/bin:/usr/sbin:/usr/bin:/sbin:/bin

OFF=/mnt/UDISK/ap_keep.off
STA_OFF=/mnt/UDISK/sta_home.off
KEEP_PID=/tmp/ag.pid
SELF_PID=/tmp/ak.pid
LOG=/mnt/UDISK/ap_keep.log
KEEP=/mnt/UDISK/aglink_keep
POWEROFF=/mnt/UDISK/aglink_poweroff
STA=/mnt/UDISK/sta_home.sh

[ -f "$OFF" ] && exit 0
[ "$(cat /sys/kernel/aglink_mode 2>/dev/null)" = 2 ] || exit 0
[ -f "$SELF_PID" ] && [ -d "/proc/$(cat "$SELF_PID" 2>/dev/null)" ] && exit 0
echo $$ >"$SELF_PID"

log() {
    read -r up _ </proc/uptime
    echo "[$up] $*" >>"$LOG"
}

kill_keep() {
    kill "$(cat "$KEEP_PID" 2>/dev/null)" 2>/dev/null
    rm -f "$KEEP_PID"
}

start_keep() {
    [ -x "$KEEP" ] || return 1
    "$KEEP" >>"$LOG" 2>&1 </dev/null &
    echo $! >"$KEEP_PID"
}

set_cpu() {
    [ -w /sys/kernel/debug/ccudbg/start ] || return 0
    echo a27l2 >/sys/kernel/debug/ccudbg/name
    echo "$1" >/sys/kernel/debug/ccudbg/param
    echo setrate >/sys/kernel/debug/ccudbg/command
    echo 1 >/sys/kernel/debug/ccudbg/start
}

set_tx() {
    iw dev wlan0 set txpower fixed "$1" 2>/dev/null
}

ps_off() {
    iw dev wlan0 set power_save on 2>/dev/null
    sleep 1
    iw dev wlan0 set power_save off 2>/dev/null
}

apply_stage() {
    case "$TH" in
        2)
            set_tx 600
            iw dev wlan0 set power_save on 2>/dev/null
            ;;
        1) set_tx 800 ;;
        *) set_tx 1200 ;;
    esac
}

stop_governor() {
    kill_keep
    set_cpu 600000000
    set_tx 1200
    iw dev wlan0 set power_save off 2>/dev/null
}

trap 'stop_governor; exit 0' TERM INT

# The Wi-Fi module can take a few seconds to appear after the mode-2 boot.
i=0
while [ $i -lt 20 ]; do
    [ -f "$OFF" ] && exit 0
    [ -d /sys/class/net/wlan0 ] && break
    sleep 1
    i=$((i + 1))
done
[ -d /sys/class/net/wlan0 ] || exit 0
sleep 3

start_keep
log "started (keepalive pid $(cat "$KEEP_PID" 2>/dev/null))"

if [ -x "$STA" ]; then
    if [ ! -f "$STA_OFF" ]; then
        /bin/sh "$STA" </dev/null >/dev/null 2>&1 &
    else
        # Some wakes (BLE/P2P) never start the mode-2 AP. Raise the backup AP
        # ourselves so the device stays reachable.
        ( sleep 6; pidof hostapd >/dev/null || /bin/sh "$STA" --ap-only </dev/null >/dev/null 2>&1 ) &
    fi
fi

TH=0
HOT=0
ADB_PID=0
ADB_TK=0
ADB_HOT=0
set_cpu 600000000
set_tx 1200
log "thermal stage 0 (600 MHz, 12 dBm)"

while :; do
    [ -f "$OFF" ] && { stop_governor; exit 0; }
    [ ! -d "/proc/$(cat "$KEEP_PID" 2>/dev/null)" ] && start_keep

    # Stock V821 adbd can leak a 100%-CPU thread after adb push/shell. Two
    # consecutive 5 s samples above 200 ticks mean it is spinning: respawn.
    _ap=$(pidof adbd 2>/dev/null)
    _ap=${_ap%% *}
    if [ -n "$_ap" ] && [ -r "/proc/$_ap/stat" ]; then
        set -- $(cat "/proc/$_ap/stat" 2>/dev/null)
        _at=$(( ${14:-0} + ${15:-0} ))
        if [ "$_ap" = "$ADB_PID" ] && [ $(( _at - ADB_TK )) -ge 200 ]; then
            ADB_HOT=$((ADB_HOT + 1))
            if [ "$ADB_HOT" -ge 2 ]; then
                log "ADBD_SPIN pid=$_ap dticks=$((_at - ADB_TK)) -> respawn"
                kill -9 "$_ap" 2>/dev/null
                sleep 1
                ADB_TRANSPORT_PORT=5555 /bin/adbd -D </dev/null >/dev/null 2>&1 &
                ADB_PID=0
                ADB_TK=0
                ADB_HOT=0
            else
                ADB_PID=$_ap
                ADB_TK=$_at
            fi
        else
            ADB_HOT=0
            ADB_PID=$_ap
            ADB_TK=$_at
        fi
    fi

    T=$(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null)
    T=${T:-0}

    # Stage 3: hard shutdown. Two consecutive 5 s checks above 83 C.
    if [ "$T" -ge 83000 ]; then
        HOT=$((HOT + 1))
        log "HOT $T C ($HOT/2)"
        if [ "$HOT" -ge 2 ]; then
            log "THERMAL_SHUTDOWN $T C"
            kill "$(cat /tmp/sta_home.pid 2>/dev/null)" 2>/dev/null
            kill_keep
            for p in wpa_supplicant hostapd dnsmasq udhcpc; do
                pids=$(pidof "$p" 2>/dev/null)
                [ -n "$pids" ] && kill -9 $pids 2>/dev/null
            done
            ifconfig wlan0 0.0.0.0 down 2>/dev/null
            sync
            if ! "$POWEROFF" >>"$LOG" 2>&1; then
                log "aglink_poweroff failed; rebooting"
                sync
                reboot
            fi
            exit 0
        fi
    else
        HOT=0
    fi

    if [ "$T" -ge 74000 ] && [ "$TH" -lt 2 ]; then
        TH=2
        set_cpu 240000000
        set_tx 600
        iw dev wlan0 set power_save on 2>/dev/null
        log "thermal stage 2 (240 MHz, 6 dBm, power save on) at $T C"
    elif [ "$T" -ge 68000 ] && [ "$TH" -eq 0 ]; then
        TH=1
        set_cpu 360000000
        set_tx 800
        log "thermal stage 1 (360 MHz, 8 dBm) at $T C"
    elif [ "$TH" -eq 2 ] && [ "$T" -lt 68000 ]; then
        TH=1
        set_cpu 360000000
        set_tx 800
        pidof wpa_supplicant >/dev/null && ps_off
        log "thermal stage 1 (recovering) at $T C"
    elif [ "$TH" -eq 1 ] && [ "$T" -lt 62000 ]; then
        TH=0
        set_cpu 600000000
        set_tx 1200
        log "thermal stage 0 at $T C"
    fi

    # Reassert the stage on every pass: a join or driver reset can silently
    # drop the TX cap, and wlan0 may not have existed at boot.
    apply_stage

    sleep 5
done
