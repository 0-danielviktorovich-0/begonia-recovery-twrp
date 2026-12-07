#!/system/bin/sh

rom_has_dynamic_partitions() {
    local markers="xiaomi_dynamic_partitions|main_dynamic_partitions";

    dd if=/dev/block/by-name/system bs=256k count=1 | strings | grep -q -E $markers > /dev/null
    if [ $? -eq 0 ]; then
        echo "1";
        return;
    fi

    echo "0";
}

process_fstab_files() {
    # Svarog 2026-12-05: do NOT append recovery-fbev1/2.fstab anymore. Those
    # files carried a duplicate /data entry with fileencryption=software that
    # overrode the correct inlinecrypt v1 line from recovery.fstab (last match
    # wins in fs_mgr), which is one of the reasons decryption never worked.
    # /data policy lives solely in recovery.fstab now (FBE v1, inlinecrypt).
    if [ "$(rom_has_dynamic_partitions)" = "1" ]; then
        echo >> /system/etc/recovery.fstab;
        for p in system system_ext product vendor odm; do
            echo "${p} /${p} ext4 ro,barrier=1 wait,logical" >> /system/etc/recovery.fstab;
            echo "${p} /${p} erofs ro wait,logical" >> /system/etc/recovery.fstab;
        done
        echo >> /system/etc/twrp.flags;
        cat /system/etc/twrp-dynamic.flags >> /system/etc/twrp.flags;
    else
        echo >> /system/etc/twrp.flags;
        cat /system/etc/twrp-legacy.flags >> /system/etc/twrp.flags;
    fi
}

do_cleanup() {
    rm -f /system/etc/recovery-*.fstab;
    rm -f /system/etc/twrp-*.flags;
}

# Run the script
process_fstab_files;
do_cleanup;
exit 0;
