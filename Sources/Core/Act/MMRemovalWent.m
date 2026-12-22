// Removal, MMRemoval.h: what a move to the Trash took, and the way back out of it. The system's move takes a path and
// says only where it put something, so what went is looked at right after it. macOS may refuse that look without Full
// Disk Access. The held item is asked then, which needs no look in the Trash:
//
//   what is asked                                     it is the held item when
//   the look at its Trash path .....................  it has the held item's id
//   refused: where the kernel says the open item is   that is its Trash path, by the folder's id and the name
//   it has a second name, a hard link, or is never    that name lies at its Trash path
//     opened: the one name it was asked by, by id
//   none of these answers                             nobody knows, and it is never taken for the held item
//
// The kernel keeps one path for an open file, and for one with two names that can be the other name. A volume keeps an
// id for each name of a file, which stays when that name is renamed, so the asked name is followed by that.
// Nothing here deletes, and the one rename never writes over what lies at a name and never goes through a link.
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMUndo.h"
#include <errno.h>
#include <fcntl.h>
#include <sys/attr.h>
#include <sys/fsgetpath.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

typedef NS_ENUM(int, Place) { PlaceUnsure, PlaceSame, PlaceOther };

/// Whether at, a path as the kernel gives it, and path are one name in one folder. The names are compared letter for
/// letter in either form of an accented letter, and in either case where the volume folds case. The folders are compared
/// by id, since the kernel resolves every link. When one of them cannot be looked at, only the same whole path says that
/// they are one, with the links above path's folder resolved. Any other path then says nothing.
static Place PlaceOf(NSString *at, NSString *path, BOOL fold) {
    if (!at.length || !path.length) return PlaceUnsure;
    if ([at.lastPathComponent compare:path.lastPathComponent options:fold ? NSCaseInsensitiveSearch : 0] != NSOrderedSame) return PlaceOther;
    NSString *a = at.stringByDeletingLastPathComponent, *b = path.stringByDeletingLastPathComponent;
    struct stat x, y;
    if (stat(a.fileSystemRepresentation, &x) == 0 && stat(b.fileSystemRepresentation, &y) == 0)
        return x.st_dev == y.st_dev && x.st_ino == y.st_ino ? PlaceSame : PlaceOther;
    return [a isEqualToString:b] || [a isEqualToString:MMRemovalOldPlace(b)] ? PlaceSame : PlaceUnsure;
}

/// Not knowing whether the volume folds case counts as not folding, the reading that accepts fewer names.
static BOOL Folds(const MMRemovalHeld *held) { return fpathconf(held->folder, _PC_CASE_SENSITIVE) == 0; }

void MMRemovalHoldName(MMRemovalHeld *held, NSString *path) {
    held->name = 0;
    struct attrlist al = {.bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_FILEID, .forkattr = ATTR_CMNEXT_LINKID};
    struct { uint32_t length; uint64_t file, name; } __attribute__((packed)) is = {0};
    struct statfs volume;
    char at[PATH_MAX];
    if (getattrlistat(held->folder, path.lastPathComponent.fileSystemRepresentation, &al, &is, sizeof is, FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED) != 0
        || is.length < sizeof is || is.file != held->st.st_ino || fstatfs(held->folder, &volume) != 0) return;
    held->volume = volume.f_fsid;
    // The id counts only when the kernel names this very place by it now, so a later answer is one about this name.
    if (fsgetpath(at, sizeof at, &held->volume, is.name) > 0 && PlaceOf(@(at), path, Folds(held)) == PlaceSame) held->name = is.name;
}

MMRemovalWent MMRemovalWhatWent(const MMRemovalHeld *held, NSString *from, NSString *to, BOOL seen) {
    // Still under its own name: with a second name, a hard link, the other one went.
    if (MMRemovalHeldAt(held, held->folder, from.lastPathComponent)) return MMRemovalWentAnother;
    if (seen) return MMRemovalHeldAt(held, AT_FDCWD, to) ? MMRemovalWentAsked : MMRemovalWentAnother;
    BOOL fold = Folds(held);
    char at[PATH_MAX];
    struct stat now;
    if (held->item >= 0 && fstat(held->item, &now) == 0 && fcntl(held->item, F_GETPATH, at) == 0) {
        Place is = PlaceOf(@(at), to, fold);
        if (is == PlaceSame) return MMRemovalWentAsked;
        // With one name there is no other the kernel could have meant.
        if (S_ISDIR(now.st_mode) || now.st_nlink < 2) return is == PlaceOther ? MMRemovalWentAnother : MMRemovalWentUnknown;
    }
    fsid_t volume = held->volume;
    // The kernel may name no place in a folder that refuses a look. The Trash is one such folder and not the only one, so
    // that answer says nothing of where the name lies.
    if (!held->name || fsgetpath(at, sizeof at, &volume, held->name) <= 0) return MMRemovalWentUnknown;
    Place is = PlaceOf(@(at), to, fold);
    return is == PlaceSame ? MMRemovalWentAsked : is == PlaceOther ? MMRemovalWentAnother : MMRemovalWentUnknown;
}

NSDictionary *MMRemovalWentIdentity(const MMRemovalHeld *held, NSDictionary *read) {
    struct stat now;
    // An open item says which id it has now: a volume can give a file another one when it is renamed, issue #79.
    if (held->item < 0 || fstat(held->item, &now) != 0) now = held->st;
    NSMutableDictionary *is = [read mutableCopy] ?: [NSMutableDictionary new];
    is[@"ino"] = @(now.st_ino);
    is[@"dev"] = @(now.st_dev);
    return is;
}

NSString *MMRemovalOldPlace(NSString *path) {
    NSString *folder = MMRemovalRealPath([path.stringByDeletingLastPathComponent stringByAppendingString:@"/."]);
    return folder ? [folder stringByAppendingPathComponent:path.lastPathComponent] : path;
}

NSString *MMRemovalBackFromTrash(NSString *to, NSString *was, NSDictionary *went) {
    // Links that lead to the Trash now are resolved once. One that comes after that stops the rename, from either side.
    NSString *from = MMRemovalOldPlace(to);
    BOOL unread = NO;
    if (went && MMFileIdentity(from) && MMFileIsEntryCheck(from, went, &unread) != 1)
        return [NSString stringWithFormat:unread ? @"it went to the Trash at %@, and the id of its volume cannot be read now, so MinMacs cannot tell which item lies there"
                                                 : @"it went to the Trash at %@, and another item lies there now", to];
    if (renamex_np(from.fileSystemRepresentation, was.fileSystemRepresentation, RENAME_EXCL | RENAME_NOFOLLOW_ANY) == 0) return nil;
    return [NSString stringWithFormat:@"it waits in the Trash at %@: %s", to, strerror(errno)];
}
