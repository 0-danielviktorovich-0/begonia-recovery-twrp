#!/system/bin/sh
# svarog-gadget.sh — USB-gadget watchdog for begonia recovery (MT6785/Svarog kernel)
#
# Root cause it papers over: sys.usb.controller is only set from
# ro.boot.usbcontroller (passed by LK). On warm reboots into recovery LK may
# not pass it, so every "write UDC ${sys.usb.controller}" writes nothing, the
# gadget stays unbound and the phone shows up as "charging only". This
# watchdog guarantees the controller name and re-raises the adb composition
# through the stock init triggers.
#
# Runs as a oneshot service: 30 iterations x 1s. No HID on start.
# Identity: 0x18d1/0x4ee7 (adb) — matches init.recovery.usb.rc.
# Log: /tmp/recovery/gadget.log (tmpfs mounted by TWRP init.rc).

G1=/config/usb_gadget/g1
STATE=/sys/class/udc/musb-hdrc/state
LOGDIR=/tmp/recovery
LOG=$LOGDIR/gadget.log

log() {
    echo "svarog-gadget: $1" >> "$LOG" 2>/dev/null
    echo "svarog-gadget: $1" > /dev/kmsg 2>/dev/null
}

mkdir -p "$LOGDIR" 2>/dev/null

# Wait for configfs gadget (mounted in the `on fs` phase of init.recovery.usb.rc)
i=0
while [ "$i" -lt 10 ] && [ ! -d "$G1" ]; do
    sleep 1
    i=$((i + 1))
done
if [ ! -d "$G1" ]; then
    log "FATAL: $G1 missing (configfs not mounted); giving up"
    exit 1
fi

# Fix the controller name unconditionally — the whole point of this script.
setprop sys.usb.controller musb-hdrc

kick() {
    log "kick: udc_state=[$(cat "$STATE" 2>/dev/null)] config=$(getprop sys.usb.config) ffs.ready=$(getprop sys.usb.ffs.ready)"
    # Point rebind: unbind, then rebind musb-hdrc.
    echo none > "$G1/UDC" 2>/dev/null
    sleep 1
    # Full composition re-raise through the stock triggers (none -> adb).
    setprop sys.usb.config none
    sleep 1
    # adb identity, no HID on start.
    setprop sys.usb.config adb
    # If adbd died on unbind, restart it.
    setprop ctl.restart adbd 2>/dev/null
    sleep 2
    # Belt and braces: bind directly in case the trigger raced us.
    echo musb-hdrc > "$G1/UDC" 2>/dev/null
    echo 0 > /sys/devices/platform/mt_usb/saving 2>/dev/null
    log "kick done: udc_state=[$(cat "$STATE" 2>/dev/null)] udc=[$(cat "$G1/UDC" 2>/dev/null)]"
}

i=0
while [ "$i" -lt 30 ]; do
    ST=$(cat "$STATE" 2>/dev/null)
    # Empty state = UDC not bound at all. "not attached"/"powered" = bound
    # but the gadget composition is not up. "configured" = healthy.
    if [ -z "$ST" ] || [ "$ST" = "not attached" ] || [ "$ST" = "powered" ]; then
        if [ "$(getprop sys.usb.config)" = "adb" ]; then
            kick
        else
            log "sys.usb.config=$(getprop sys.usb.config) != adb with udc_state=[$ST]; forcing adb"
            setprop sys.usb.config adb
        fi
    fi
    sleep 1
    i=$((i + 1))
done

log "exit: udc_state=[$(cat "$STATE" 2>/dev/null)] udc=[$(cat "$G1/UDC" 2>/dev/null)] config=$(getprop sys.usb.config)"
