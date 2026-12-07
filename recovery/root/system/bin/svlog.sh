#!/system/bin/sh
# SVLOG — persistent recovery diagnostics for begonia TWRP.
# Snapshots recovery.log/dmesg/props/mounts every 10s into the first
# writable persistent location: external SD -> /metadata (unencrypted
# ext4, survives reboot AND data-decryption failure) -> /cache.
# Survives broken decryption by design: /metadata never needs FBE keys.

DEST=""
if [ -d /external_sd ]; then
    DEST=/external_sd/svarog-logs
elif [ -d /metadata/vold ] || mount 2>/dev/null | grep -q " /metadata "; then
    DEST=/metadata/svarog-logs
elif [ -d /cache ]; then
    DEST=/cache/svarog-logs
fi
[ -z "$DEST" ] && exit 0
mkdir -p "$DEST"

STAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null)
[ -z "$STAMP" ] && STAMP=boot
SNAP="$DEST/snap-$STAMP"
mkdir -p "$SNAP"

snap_all() {
    cp /tmp/recovery.log "$SNAP/recovery.log" 2>/dev/null
    dmesg > "$SNAP/dmesg.txt" 2>/dev/null
    getprop > "$SNAP/props.txt" 2>/dev/null
    mount > "$SNAP/mounts.txt" 2>/dev/null
    ls -la /sys/class/udc/ > "$SNAP/udc.txt" 2>/dev/null
    cat /proc/cmdline > "$SNAP/cmdline.txt" 2>/dev/null
    vdc 2>/dev/null; ps -A > "$SNAP/ps.txt" 2>/dev/null
    cat /proc/partitions > "$SNAP/partitions.txt" 2>/dev/null
}

snap_all
echo "$SNAP" > "$DEST/LATEST"
# rolling updates: keep latest overwriting so a stuck TWRP never hides state
while true; do
    sleep 10
    cp /tmp/recovery.log "$DEST/recovery-latest.log" 2>/dev/null
    dmesg > "$DEST/dmesg-latest.txt" 2>/dev/null
    getprop > "$DEST/props-latest.txt" 2>/dev/null
done
