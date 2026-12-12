#pragma once
#include <stdint.h>
#include <string.h>
#include <sys/mount.h>

// An Apple silicon startup layout plus an automounter, an external APFS disk, a share, a disk image and a USB drive.
// Only / and Data use live device IDs, so a walk inside an ordinary temporary folder can verify its device.
static const struct {
    const char *path, *type, *from;
    uint32_t flags;
} kMMFixtureMounts[] = {
    {"/", "apfs", "/dev/disk3s1s1", MNT_LOCAL | MNT_RDONLY | MNT_ROOTFS},
    {"/dev", "devfs", "devfs", MNT_LOCAL},
    {"/System/Volumes/Preboot", "apfs", "/dev/disk3s2", MNT_LOCAL},
    {"/System/Volumes/VM", "apfs", "/dev/disk3s6", MNT_LOCAL},
    {"/System/Volumes/Update", "apfs", "/dev/disk3s5", MNT_LOCAL},
    {"/System/Volumes/Update/SFR/mnt1", "apfs", "/dev/disk3s1", MNT_LOCAL | MNT_RDONLY},
    {"/System/Volumes/xarts", "apfs", "/dev/disk1s2", MNT_LOCAL},
    {"/System/Volumes/iSCPreboot", "apfs", "/dev/disk1s1", MNT_LOCAL},
    {"/System/Volumes/Hardware", "apfs", "/dev/disk1s3", MNT_LOCAL},
    {"/System/Volumes/Data", "apfs", "/dev/disk3s4", MNT_LOCAL},
    {"/System/Volumes/Data/home", "autofs", "map auto_home", MNT_AUTOMOUNTED},
    {"/Volumes/Fixture SSD", "apfs", "/dev/disk4s1", MNT_LOCAL},
    {"/Volumes/Fixture Share", "smbfs", "//fixture.invalid/share", 0},
    {"/Volumes/Fixture Image", "hfs", "/dev/disk5s1", MNT_LOCAL | MNT_RDONLY},
    {"/Volumes/Fixture USB", "exfat", "/dev/disk6s1", MNT_LOCAL | MNT_REMOVABLE},
};
enum { kMMFixtureMountCount = sizeof kMMFixtureMounts / sizeof kMMFixtureMounts[0] };

static void MMFillFixtureMounts(struct statfs *table, dev_t rootDevice, dev_t dataDevice) {
    for (int i = 0; i < kMMFixtureMountCount; i++) {
        struct statfs *entry = &table[i];
        const char *path = kMMFixtureMounts[i].path;
        *entry = (struct statfs){0};
        entry->f_fsid.val[0] = INT32_MAX - i;
        if (!strcmp(path, "/")) entry->f_fsid.val[0] = rootDevice;
        if (!strcmp(path, "/System/Volumes/Data")) entry->f_fsid.val[0] = dataDevice;
        entry->f_flags = kMMFixtureMounts[i].flags;
        strlcpy(entry->f_mntonname, path, sizeof entry->f_mntonname);
        strlcpy(entry->f_fstypename, kMMFixtureMounts[i].type, sizeof entry->f_fstypename);
        strlcpy(entry->f_mntfromname, kMMFixtureMounts[i].from, sizeof entry->f_mntfromname);
    }
}
