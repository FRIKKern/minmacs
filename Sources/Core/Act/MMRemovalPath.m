// Removal, MMRemoval.h: the real path of an item, and the places the wall asks about. Nothing here moves
// or deletes a file.
//
//   the item is                          its real path comes from                         held open across the rename
//   a folder, a file or link             an open of it, then F_GETPATH                    yes
//     with one name
//   a file or link with a second name    its folder's real path, and its own name         yes
//                                        as that folder lists it
//   a pipe, a socket, a device           the same                                         no: it is never opened
//
// Issue #81: an open of a named pipe waits until a writer comes, so a removal whose item was a pipe never came
// back. An open of a device can wait too, or act on the device, and a socket cannot be opened at all. None of the
// three is ever opened here: a rename, an lstat and an unlink need no open. Every other open carries O_NONBLOCK, so
// a pipe that takes an item's place between the lstat and the open cannot hold MinMacs either.
//
// What the kernel says of the item itself is not asked when the item may have a second name, a hard link. It keeps
// one path per file, and for a file with two names that can be the other name, in another folder: always for a pipe
// or a socket, and for an open plain file whenever somebody asked for the other name last. MinMacs would then delete
// a name no finding named. So such an item is named by the folder that was asked: EntryPath.
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMUndo.h"
#import "Core/Store/MMStore.h"
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

/// YES for what is never opened: a named pipe, a socket, a device, and whatever else is no file, folder or link.
static BOOL NeverOpened(mode_t mode) { return !S_ISREG(mode) && !S_ISDIR(mode) && !S_ISLNK(mode); }

int MMRemovalOpenItem(NSString *path, BOOL *never) {
    if (never) *never = NO;
    const char *utf8 = path.UTF8String;
    char name[PATH_MAX];
    if (!utf8 || strlen(utf8) != [path lengthOfBytesUsingEncoding:NSUTF8StringEncoding]
        || ![path getFileSystemRepresentation:name maxLength:sizeof name]) return -1;
    struct stat st, opened;
    if (lstat(name, &st) != 0) return -1;
    if (NeverOpened(st.st_mode)) { if (never) *never = YES; return -1; }
    int fd = open(name, O_EVTONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC);
    // What was opened is asked once more: another thing may have taken the item's place since the lstat.
    if (fd >= 0 && (fstat(fd, &opened) != 0 || opened.st_dev != st.st_dev || opened.st_ino != st.st_ino
                    || (opened.st_mode & S_IFMT) != (st.st_mode & S_IFMT))) {
        close(fd);
        return -1;
    }
    return fd;
}

#pragma mark - An item held for an act

static BOOL SameItem(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino && (a->st_mode & S_IFMT) == (b->st_mode & S_IFMT);
}

void MMRemovalLetGo(MMRemovalHeld *held) {
    if (held->item >= 0) close(held->item);
    if (held->folder >= 0) close(held->folder);
    held->item = held->folder = -1;
}

BOOL MMRemovalHeldAt(const MMRemovalHeld *held, int folder, NSString *name) {
    // An open item says which id it has now: a volume can give a file another one when it is renamed, issue #79.
    struct stat is = held->st, now;
    if (held->item >= 0 && fstat(held->item, &is) != 0) return NO;
    return name.length && fstatat(folder, name.fileSystemRepresentation, &now, AT_SYMLINK_NOFOLLOW) == 0 && SameItem(&now, &is);
}

BOOL MMRemovalHeldStill(const MMRemovalHeld *held, NSString *path) {
    struct stat now;
    return stat(path.stringByDeletingLastPathComponent.fileSystemRepresentation, &now) == 0 && SameItem(&now, &held->folderSt)
        && MMRemovalHeldAt(held, held->folder, path.lastPathComponent);
}

/// The folder that holds the item at path, open for search, and in *st which folder it is. -1 when it cannot be opened.
/// A link above the item is followed, as every link above an item is. The item itself is then asked for by its name in
/// this open folder, so item and folder are always read as one pair, whatever is renamed meanwhile.
static int OpenFolderOf(NSString *path, struct stat *st) {
    int fd = open(path.stringByDeletingLastPathComponent.fileSystemRepresentation, O_SEARCH | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0 || fstat(fd, st) == 0) return fd;
    close(fd);
    return -1;
}

BOOL MMRemovalHold(NSString *path, MMRemovalHeld *held) {
    *held = (MMRemovalHeld){.folder = -1, .item = -1};
    NSString *name = path.lastPathComponent;
    if (![path hasPrefix:@"/"] || !name.length || [@[@"/", @".", @".."] containsObject:name]) return NO;
    struct stat now;
    // An item on another device than its folder is the root of a volume mounted there, and is never held. A link is
    // looked at as the link it is, which lies on its folder's device wherever it points.
    held->folder = OpenFolderOf(path, &held->folderSt);
    BOOL ok = held->folder >= 0
        && fstatat(held->folder, name.fileSystemRepresentation, &held->st, AT_SYMLINK_NOFOLLOW) == 0
        && held->st.st_dev == held->folderSt.st_dev;
    if (ok && !NeverOpened(held->st.st_mode)) {
        held->item = openat(held->folder, name.fileSystemRepresentation, O_EVTONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC);
        // One its owner may not read is held by its id alone, as a pipe is.
        ok = held->item < 0 ? errno == EACCES || errno == EPERM : fstat(held->item, &now) == 0 && SameItem(&now, &held->st);
    }
    ok = ok && MMRemovalHeldStill(held, path);
    if (!ok) MMRemovalLetGo(held);
    return ok;
}

NSDictionary<NSString *, NSDictionary *> *MMRemovalIdentities(NSArray<NSString *> *paths) {
    NSMutableDictionary *out = [NSMutableDictionary new];
    for (NSString *p in paths) {
        struct stat st, folder, named;
        // A slash at the end asks for a folder, through a link too, and the name below has none. So it names no item.
        if (![p hasPrefix:@"/"] || (p.length > 1 && [p hasSuffix:@"/"])) continue;
        int dir = OpenFolderOf(p, &folder);
        if (dir < 0) continue;
        MM_TEST_STOP_TRASH("asked-folder");
        // The whole path, spelled as it was asked, must lead to that very item as well.
        if (fstatat(dir, p.lastPathComponent.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0
            && lstat(p.fileSystemRepresentation, &named) == 0 && SameItem(&named, &st)) {
            NSMutableDictionary *is = [@{@"ino": @(st.st_ino), @"dev": @(st.st_dev), @"folderIno": @(folder.st_ino), @"folderDev": @(folder.st_dev)} mutableCopy];
            is[@"vol"] = MMRemovalVolumeOfFolder(dir);
            out[p] = is;
        }
        close(dir);
    }
    return out;
}

NSDictionary *MMRemovalHeldIdentity(const MMRemovalHeld *held) {
    NSMutableDictionary *is = [@{@"ino": @(held->st.st_ino), @"dev": @(held->st.st_dev)} mutableCopy];
    is[@"vol"] = MMRemovalVolumeOfFolder(held->folder);
    return is;
}

BOOL MMRemovalHeldIs(const MMRemovalHeld *held, NSDictionary *identity) {
    NSDictionary *is = @{@"ino": @(held->st.st_ino), @"dev": @(held->st.st_dev), @"folderIno": @(held->folderSt.st_ino), @"folderDev": @(held->folderSt.st_dev)};
    for (NSString *k in is) if (![is[k] isEqual:MMRecordNumber(identity, k)]) return NO;
    // Another volume can get a device number that was in use before. One whose UUID cannot be read now is not known to
    // be the one that was asked.
    NSString *vol = MMRecordString(identity, @"vol");
    return !vol || [vol isEqualToString:MMRemovalVolumeOfFolder(held->folder) ?: @""];
}

#pragma mark - The real path

/// The real path of the item at path as the folder that holds it says, with no open of the item: that folder's
/// real path, and the item's own name as the folder lists it. So the answer is always the entry that was asked,
/// whatever other names the item has. nil when the folder cannot be listed, or lists no one name for the item: the
/// item then stays, since nothing says where it lies.
static NSString *EntryPath(NSString *path) {
    NSString *holder = path.stringByDeletingLastPathComponent, *asked = path.lastPathComponent;
    // The folder is a folder, so its own real path comes from an open of it. "/." so a link to it is followed, as
    // every link above an item is.
    NSString *folder = asked.length ? MMRemovalRealPath([holder stringByAppendingString:@"/."]) : nil;
    int dir = folder ? open(holder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC) : -1;
    if (dir < 0) return nil;
    MM_TEST_STOP_TRASH("path-reopened");
    char buf[PATH_MAX];
    struct stat st, now;
    // The folder that is listed must be the one whose real path was taken, and the item must lie in it.
    BOOL same = fcntl(dir, F_GETPATH, buf) == 0 && [folder isEqualToString:@(buf)];
    DIR *list = same && fstatat(dir, asked.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0 && !S_ISDIR(st.st_mode) ? fdopendir(dir) : NULL;
    if (!list) { close(dir); return nil; }
    // Every name this folder lists for that very file. Its names in other folders are not among them.
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    int readError;
    for (;;) {
        errno = 0;
        struct dirent *e = readdir(list);
        if (!e) { readError = errno; break; }
        NSString *name = e->d_ino == st.st_ino ? @(e->d_name) : nil;
        if (name) [names addObject:name];
    }
    // The asked name as the disk holds it: letter for letter, else the same letters spelled another way, else in
    // another case, as a disk that folds case allows. Two names that fit at one step say nothing.
    NSString *own = nil;
    BOOL fold = fpathconf(dir, _PC_CASE_SENSITIVE) == 0;
    for (NSNumber *how in fold ? @[@(NSLiteralSearch), @0, @(NSCaseInsensitiveSearch)] : @[@(NSLiteralSearch), @0]) {
        NSUInteger fit = 0;
        for (NSString *name in names) if ([name compare:asked options:how.unsignedIntegerValue] == NSOrderedSame) { own = name; fit++; }
        if (fit > 1) own = nil;
        if (fit) break;
    }
    BOOL there = !readError && own && fstatat(dir, own.fileSystemRepresentation, &now, AT_SYMLINK_NOFOLLOW) == 0
                 && now.st_dev == st.st_dev && now.st_ino == st.st_ino
                 && fcntl(dir, F_GETPATH, buf) == 0 && [folder isEqualToString:@(buf)];
    closedir(list);   // closes dir as well
    if (!there) return nil;
    NSString *real = [folder isEqualToString:@"/"] ? [@"/" stringByAppendingString:own] : [NSString stringWithFormat:@"%@/%@", folder, own];
    return [real lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < PATH_MAX ? real : nil;
}

/// YES when real is where the names in path lead: each link on the way followed, the last one too, and every other
/// name the asked one, spelled another way or in another case only where the folder that holds it folds case. The
/// place is made of the asked names and the texts of links alone, never of what the kernel calls an open folder, so a
/// folder on the way that is renamed meanwhile cannot put its new name in it, however often it is renamed.
static BOOL NamesLeadTo(NSString *path, NSString *real) {
    NSMutableArray<NSString *> *left = [[path componentsSeparatedByString:@"/"] mutableCopy], *names = [NSMutableArray new];
    int links = 0;
    while (left.count) {
        NSString *name = left.firstObject;
        [left removeObjectAtIndex:0];
        if (!name.length || [name isEqualToString:@"."]) continue;
        if ([name isEqualToString:@".."]) { if (names.count) [names removeLastObject]; continue; }
        [names addObject:name];
        NSString *at = [@"/" stringByAppendingString:[names componentsJoinedByString:@"/"]];
        struct stat st;
        if (lstat(at.fileSystemRepresentation, &st) != 0) return NO;
        if (!S_ISLNK(st.st_mode)) continue;
        char text[PATH_MAX];
        ssize_t n = ++links <= 32 ? readlink(at.fileSystemRepresentation, text, sizeof text - 1) : -1;
        if (n <= 0) return NO;
        text[n] = 0;
        NSString *target = @(text);
        if (!target) return NO;
        if ([target hasPrefix:@"/"]) [names removeAllObjects]; else [names removeLastObject];
        [left replaceObjectsInRange:NSMakeRange(0, 0) withObjectsFromArray:[target componentsSeparatedByString:@"/"]];
    }
    NSArray<NSString *> *got = [real isEqualToString:@"/"] ? @[] : [[real substringFromIndex:1] componentsSeparatedByString:@"/"];
    if (got.count != names.count) return NO;
    NSString *holder = @"/";
    for (NSUInteger i = 0; i < names.count; i++) {
        NSStringCompareOptions how = pathconf(holder.fileSystemRepresentation, _PC_CASE_SENSITIVE) == 0 ? NSCaseInsensitiveSearch : 0;
        if ([got[i] compare:names[i] options:how] != NSOrderedSame) return NO;
        holder = [holder stringByAppendingPathComponent:names[i]];
    }
    return YES;
}

NSString *MMRemovalRealPath(NSString *path) {
    if (![path hasPrefix:@"/"]) return nil;
    // The item itself is opened, a symlink as the link it is, and the kernel says where that is: every symlink above
    // it resolved, and each name in the case the disk holds, so HOME and home are one path on a disk that folds case.
    BOOL never = NO;
    int fd = MMRemovalOpenItem(path, &never);
    if (fd < 0) return never ? EntryPath(path) : nil;
    MM_TEST_STOP_TRASH("path-opened");
    char buf[PATH_MAX];
    struct stat st, now;
    NSString *real = fcntl(fd, F_GETPATH, buf) == 0 ? @(buf) : nil;
    // A folder has one name. A file or a link with more than one may be named here by another of them.
    BOOL read = fstat(fd, &st) == 0;
    BOOL names = read && !S_ISDIR(st.st_mode) && st.st_nlink > 1;
    // Not knowing whether the disk folds case counts as not folding, the reading that accepts fewer answers.
    BOOL fold = fpathconf(fd, _PC_CASE_SENSITIVE) == 0;
    close(fd);
    if (names) return EntryPath(path);
    if (!read || !st.st_nlink || !real.length || lstat(real.fileSystemRepresentation, &now) != 0
        || now.st_dev != st.st_dev || now.st_ino != st.st_ino) return nil;
    MM_TEST_STOP_TRASH("path-named");
    // Issue #98: a rename while the item is open makes the kernel give the new name. The answer counts only when it
    // names the asked entry: its folder is the asked folder's real path, and its last name is the asked one, letter
    // for letter, spelled another way, or in another case on a disk that folds case. The root has no folder, so that
    // answer stands. "." and ".." name a folder through its path, and that is how the folder of every other item is
    // asked below. The folder can be renamed while it is open just as the item can, so its answer counts only when the
    // asked names lead there. Else item and folder could both be given the folder's new name, and agree on it.
    NSString *asked = path.lastPathComponent;
    if ([path isEqualToString:@"/"]) return real;
    if ([asked isEqualToString:@"."] || [asked isEqualToString:@".."]) return NamesLeadTo(path, real) ? real : nil;
    NSString *folder = MMRemovalRealPath([path.stringByDeletingLastPathComponent stringByAppendingString:@"/."]);
    NSStringCompareOptions how = fold ? NSCaseInsensitiveSearch : 0;
    // Reading the folder took time, and another item may lie at the answer by now. So it must still name the item.
    BOOL same = folder && [folder isEqualToString:real.stringByDeletingLastPathComponent]
        && [real.lastPathComponent compare:asked options:how] == NSOrderedSame
        && lstat(real.fileSystemRepresentation, &now) == 0 && now.st_dev == st.st_dev && now.st_ino == st.st_ino;
    return same ? real : nil;
}

@implementation MMRemovalPlaces
+ (instancetype)placesFor:(NSString *)path {
    MMRemovalPlaces *p = [MMRemovalPlaces new];
    p.home = MMRemovalRealPath(NSHomeDirectory());
    p.support = MMRemovalRealPath(MMSupportDir());
    // MMSupportDir makes the folder, so with no real path it is there and nothing says where. The wall could then not
    // tell what holds it, and keeps every path out, as it does when the home folder cannot be read.
    if (!p.support) p.home = nil;
    NSString *test = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"];
    // A test home that cannot be read keeps every path out, since nothing lies inside "".
    if (test.length) p.testHome = MMRemovalRealPath(test) ?: @"";
    // The volume of the folder that holds the item, so a symlink is never followed to another volume.
    NSURL *holder = [NSURL fileURLWithPath:path.stringByDeletingLastPathComponent];
    NSURL *volume = nil; NSNumber *sensitive = nil;
    [holder getResourceValue:&volume forKey:NSURLVolumeURLKey error:nil];
    [holder getResourceValue:&sensitive forKey:NSURLVolumeSupportsCaseSensitiveNamesKey error:nil];
    // The item itself and its folder, read as one pair: on another device than its folder it is the root of a volume.
    // When it cannot be looked at, nothing says which volume holds it, and the wall then keeps every path.
    struct stat folder, item;
    int dir = OpenFolderOf(path, &folder);
    BOOL seen = dir >= 0 && fstatat(dir, path.lastPathComponent.fileSystemRepresentation, &item, AT_SYMLINK_NOFOLLOW) == 0;
    if (dir >= 0) close(dir);
    p.mounted = seen && item.st_dev != folder.st_dev;
    p.volume = seen ? volume.path : nil;
    // Not knowing counts as folding case, the reading that refuses more.
    p.foldCase = !sensitive.boolValue;
    return p;
}
@end
