#!/system/bin/sh
# Svarog v12 (2026-12-05) — standalone USB-keeper + full state sampler.
#
# Background: the smb1351 charger driver can leave the USB data lines on its
# charger-detection switch after a (warm) reboot into recovery; musb then
# freezes on stale state from the previous session ("configured"/"high-speed")
# or reports "not attached" forever, and the host never enumerates the device
# until a physical replug. krispgece's kick handles the generic case but its
# per-sys.usb.state-trigger oneshot scheme kept dying with init process-group
# kills (v8-v10 logs: 4+ starts, zero completed kicks), and its 60 s watch
# window plus "exit on none/configured" lets the daemon disappear mid-boot.
#
# This version: started once from early-fs, lives as long as recovery does.
#   1. 15 s in: one unconditional PHY cycle (cmode 0 -> 1) — cures the stale
#      trap regardless of frozen musb state; a fresh link survives a 2 s blip.
#   2. Forever after: every 2 s, if sys.usb.state wants adb-family USB and
#      musb has been "not attached" for 20 s, cycle the PHY again (at most
#      once per 60 s, six cures max). "none" just waits. Exits only when
#      recovery goes away.
#   3. EVERY sample of the full USB world goes to /tmp/state.log, but only
#      lines that differ from the previous one — the owner asked for logging
#      of ANY tiny change, and changes are exactly what matters for remote
#      debugging. twrp-logd tails this file into /metadata/svarog-logs/ too.
#
# Log: /tmp/begonia-usb-kick.log (decisions) and /tmp/state.log (world state,
# changes only). Both are captured by the embedded persistent logger into
# /metadata/svarog-logs/.

udc=/sys/class/udc/musb-hdrc
cmode=$udc/device/cmode
psy=/sys/class/power_supply/usb
log=/tmp/begonia-usb-kick.log
slog=/tmp/state.log

psy_online() {
    cat $psy/online 2>/dev/null
}

note() {
    echo "$(cut -d' ' -f1 /proc/uptime) $*" >> $log
}

upnow() {
    cut -d' ' -f1 /proc/uptime | tr -d '.'
}

# One-line snapshot of everything USB-related that can move.
sample_state() {
    echo "$(cut -d' ' -f1 /proc/uptime) state=$(getprop sys.usb.state 2>/dev/null) cfg=$(getprop sys.usb.config 2>/dev/null) ffs=$(getprop sys.usb.ffs.ready 2>/dev/null) svc_adbd=$(getprop init.svc.adbd 2>/dev/null) svc_kick=$(getprop init.svc.begonia-usb-kick 2>/dev/null) musb=$(cat $udc/state 2>/dev/null) speed=$(cat $udc/current_speed 2>/dev/null) cmode=$(cat $cmode 2>/dev/null) extcon=$(cat /sys/class/extcon/extcon*/state 2>/dev/null | tr -d '\n' | sed 's/  */ /g') psy=$(cat $psy/type 2>/dev/null)/$(cat $psy/online 2>/dev/null)"
}

# Append to state.log only when the world changed; always log the very first.
last_sample=""
sample_log() {
    s=$(sample_state)
    if [ "$s" != "$last_sample" ]; then
        echo "$s" >> $slog
        last_sample="$s"
    fi
}

kick_phy() {
    echo 0 > $cmode 2>/dev/null
    sleep 2
    echo 1 > $cmode 2>/dev/null
}

kick_wanted() {
    # Only cure when the gadget should expose adb-family USB. With sys.usb.state
    # empty/none there is nothing to enumerate yet.
    st=$(getprop sys.usb.state 2>/dev/null)
    case "$st" in
        adb|mtp,adb|sideload|fastboot) return 0 ;;
        *) return 1 ;;
    esac
}

cycle_count=0
budget=3
last_kick=0
boot_kick_done=0
not_attached_s=0
prev_online=$(psy_online)

sample_log
note "daemon start (v15): $(sample_state | cut -d' ' -f2-) online=$prev_online budget=$budget"

# One unconditional boot kick 15 s after start (synchronous: v9's background
# subshell died with the service process group before it could fire).
sleep 15
sample_log
if kick_wanted; then
    note "boot kick: $(sample_state | cut -d' ' -f2-)"
    kick_phy
    cycle_count=$((cycle_count + 1))
    last_kick=$(upnow)
    sample_log
    note "boot kick done (musb now: $(cat $udc/state 2>/dev/null))"
fi

while :; do
    sleep 2
    sample_log

    # Re-plug handling: every VBUS 0->1 transition (or recovery boot with the
    # cable already in, first sample) grants a FRESH kick budget. v14 spent
    # its fixed 6-kick lifetime budget in the first minutes of a cable-less
    # boot, so by the time the owner actually plugged the host cable the
    # keeper was spent and a physical replug was required. Not anymore:
    # each new connection gets its own 3 cures.
    online=$(psy_online)
    if [ "$online" != "$prev_online" ]; then
        note "connection change: online $prev_online -> $online (budget reset)"
        prev_online=$online
        not_attached_s=0
        if [ "$online" = 1 ]; then
            budget=3
            # v16: unconditional hot-plug kick. musb self-reports a STALE
            # "configured" from the previous session when the line is dead
            # (owner's re-plug scenario, v15 kick log: connection change at
            # 30 s, then zero kicks because the watch trusted "configured"),
            # so a state-gated kick never fires on hot-plug. The smb1351 trap
            # arms on EVERY VBUS connection, so every new connection gets the
            # same unconditional software-replug the boot path gets. A fresh
            # healthy link survives the 2 s blip (verified in the v8-v10 logs).
            sleep 5 # give a healthy host-side enumeration a moment first
            note "hot-plug kick: $(sample_state | cut -d' ' -f2-)"
            kick_phy
            cycle_count=$((cycle_count + 1))
            sample_log
            note "hot-plug kick done (musb now: $(cat $udc/state 2>/dev/null))"
        fi
    fi

    if ! kick_wanted; then
        not_attached_s=0
        continue
    fi

    ustate=$(cat $udc/state 2>/dev/null)
    if [ "$ustate" = configured ]; then
        not_attached_s=0
        continue
    fi

    # Cure only when the host is actually present (VBUS online): kicking at
    # nothing just burns cures. "configured" is healthy; anything else with
    # VBUS for 20 s means the smb1351 trap — cycle the PHY.
    if [ "$online" != 1 ]; then
        not_attached_s=0
        continue
    fi

    not_attached_s=$((not_attached_s + 2))
    now=$(upnow)
    if [ $not_attached_s -ge 20 ] && [ $((now - last_kick)) -ge 60 ] && [ $budget -gt 0 ]; then
        note "kick #$((cycle_count + 1)): $(sample_state | cut -d' ' -f2-) after ${not_attached_s}s not attached (budget: $budget)"
        kick_phy
        cycle_count=$((cycle_count + 1))
        budget=$((budget - 1))
        last_kick=$now
        not_attached_s=0
        sample_log
        note "kick done (musb now: $(cat $udc/state 2>/dev/null), budget: $budget)"
    fi
done
