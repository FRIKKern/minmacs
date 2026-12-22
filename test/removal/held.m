// Included by pipes.m after swaps.m, whose folders, swaps and acts it uses. An act names an item by what it holds: the
// asked item and its folder are read as one pair, the staging folder's list names the held item, and the root of a
// mounted volume is never held.
//
//   removaltest --pipe held-<case> <dir> ──▶ one line per check, ended by the same alarm as the pipe cases
//   MountCases, in this process ──▶ a small disk image of the check's own, on a GitHub-hosted runner only
//
// Every file is a fixture under <dir>, in the test home's own Trash or on that image, inside $MINMACS_HOME.
#include <sys/mount.h>

#pragma mark - One pair

/// A path that makes turn once, when its folder's path is asked for.
@interface MMTurnPath : NSString
@property (copy) NSString *text;
@property (copy) void (^turn)(void);
@end
@implementation MMTurnPath
- (NSUInteger)length { return self.text.length; }
- (unichar)characterAtIndex:(NSUInteger)i { return [self.text characterAtIndex:i]; }
- (id)copyWithZone:(NSZone *)zone { return self.text; }
- (NSString *)stringByDeletingLastPathComponent {
    void (^turn)(void) = self.turn;
    self.turn = nil;
    if (turn) turn();
    return self.text.stringByDeletingLastPathComponent;
}
@end

/// What MMRemovalIdentities says of path when turn is made while it reads: "pair" when the item it names lies in the
/// folder it names, "no pair" when not, and "none" when it names nothing.
static NSString *PairWhile(NSString *tree, NSString *path, void (^turn)(void)) {
    MMTurnPath *p = [MMTurnPath new];
    p.text = path; p.turn = turn;
    NSDictionary *is = MMRemovalIdentities(@[p])[path];
    if (p.turn) return @"the change was never made";
    if (!is) return @"none";
    for (NSString *h in @[@"h1", @"h2", @"h3"])
        if (InodeAt(In(tree, h)) == [is[@"folderIno"] unsignedLongLongValue])
            return InodeAt(In(In(tree, h), path.lastPathComponent)) == [is[@"ino"] unsignedLongLongValue] ? @"pair" : @"no pair";
    return @"no pair";
}

#pragma mark - The staging folder's list

/// Stages path as a part of a Wrap Up, with swap made after its staging folder was chosen and made again, which undoes
/// it, as the list that names the item is written. *listed gets the inode that list was given for path.
static NSString *StageWhile(NSString *tree, NSString *path, void (^swap)(void), unsigned long long *listed, MMUndoRecord **rec) {
    NSString *real = MMRemovalRealPath(path);
    Method m = class_getClassMethod(NSJSONSerialization.class, @selector(dataWithJSONObject:options:error:));
    IMP was = method_getImplementation(m);
    NSData *(*call)(id, SEL, id, NSJSONWritingOptions, NSError **) = (void *)was;
    __block unsigned long long ino = 0;
    __block BOOL swapped = NO;
    IMP mine = imp_implementationWithBlock(^NSData *(id me, id object, NSJSONWritingOptions options, NSError **error) {
        if (swapped && [object isKindOfClass:NSDictionary.class]) for (NSString *name in object) {
            NSDictionary *e = MMRecordDict(object, name);
            if (![MMRecordString(e, @"from") isEqualToString:real] || !MMRecordString(e, @"part")) continue;
            ino = MMRecordNumber(e, @"ino").unsignedLongLongValue;
            swapped = NO;
            swap();
            break;
        }
        return call(me, @selector(dataWithJSONObject:options:error:), object, options, error);
    });
    __block NSString *said = nil;
    __block MMUndoRecord *r = nil;
    method_setImplementation(m, mine);
    @try {
        // The places are read once for the item and once for its staging folder.
        SwapAfterWalls(2, ^{ swapped = YES; swap(); }, ^{ MMUndoRecord *got = nil; said = AskThenAct(tree, path, SwapStage, nil, &got); r = got; });
    } @finally { method_setImplementation(m, was); imp_removeBlock(mine); }
    *listed = ino;
    *rec = r;
    return said;
}

static int HeldChild(NSString *which, NSString *tree) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *h1 = In(tree, @"h1"), *h2 = In(tree, @"h2"), *h3 = In(tree, @"h3"), *a = In(h1, @"a.txt"), *b = In(h2, @"a.txt");
    [fm createDirectoryAtPath:tree withIntermediateDirectories:YES attributes:nil error:nil];
    if ([which isEqualToString:@"held-pair"]) {
        // The change comes while the item is read. Whichever side of it the reading falls on, it names one pair.
        for (NSString *asked in @[a, b]) {
            TwoFolders(tree);
            Said(PairWhile(tree, asked, ^{ Swap(h1, h2); }));
        }
        TwoFolders(tree);
        Said(PairWhile(tree, a, ^{
            (void)rename(h1.fileSystemRepresentation, h3.fileSystemRepresentation);
            (void)symlink(h2.fileSystemRepresentation, h1.fileSystemRepresentation);
        }));
        TwoFolders(tree);
        Said(PairWhile(tree, a, ^{ (void)rename(h1.fileSystemRepresentation, h3.fileSystemRepresentation); }));
        // Between the open of the folder and the look at the item, and then the act: only the asked pair may go.
        for (NSString *asked in @[a, b]) for (int act = SwapDelete; act <= SwapTrash; act++) {
            TwoFolders(tree);
            __block NSString *said = nil;
            SwapAt("asked-folder", ^{ Swap(h1, h2); }, ^{ said = AskThenAct(tree, asked, act, nil, NULL); });
            Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
        }
        __block NSString *said = nil;
        TwoFolders(tree);
        NSString *one = In(h1, @"twin"), *two = In(h2, @"twin");
        Write(one, @"SAME");
        (void)link(one.fileSystemRepresentation, two.fileSystemRepresentation);
        SwapAt("asked-folder", ^{ Swap(h1, h2); }, ^{ said = AskThenAct(tree, one, SwapDelete, nil, NULL); });
        Said([NSString stringWithFormat:@"%@ %@ %@", Read(one), Read(two), said]);
        TwoFolders(tree);
        SwapAt("asked-folder", ^{
            (void)rename(h1.fileSystemRepresentation, h3.fileSystemRepresentation);
            (void)symlink(h2.fileSystemRepresentation, h1.fileSystemRepresentation);
        }, ^{ said = AskThenAct(tree, a, SwapDelete, nil, NULL); });
        Said([NSString stringWithFormat:@"%@ %@ %@", Read(In(h3, @"a.txt")), Read(b), said]);
        TwoFolders(tree);
        SwapAt("asked-folder", ^{ (void)rename(h1.fileSystemRepresentation, h3.fileSystemRepresentation); }, ^{ said = AskThenAct(tree, a, SwapDelete, nil, NULL); });
        Said([NSString stringWithFormat:@"%@ %@ %@", Read(In(h3, @"a.txt")), Read(b), said]);
    } else if ([which isEqualToString:@"held-slash"]) {
        // A file, a link to a folder and a link to nothing, each asked with a slash at its end.
        NSString *link = In(tree, @"link"), *lost = In(tree, @"lost");
        TwoFolders(tree);
        (void)symlink(h2.fileSystemRepresentation, link.fileSystemRepresentation);
        (void)symlink(In(tree, @"nothing").fileSystemRepresentation, lost.fileSystemRepresentation);
        for (NSString *p in @[a, link, lost]) {
            NSString *said = AskThenAct(tree, [p stringByAppendingString:@"/"], SwapTrash, nil, NULL);
            Said([NSString stringWithFormat:@"%@ %@ %@", YN(InodeAt(p) != 0), TwoSay(tree), said]);
        }
        NSMutableArray *got = [NSMutableArray new];
        for (NSString *p in @[a, link, lost]) for (NSString *end in @[@"", @"/", @"//"])
            [got addObject:YN(MMRemovalIdentities(@[[p stringByAppendingString:end]]).count == 1)];
        for (NSString *p in @[a, lost]) [got addObject:YN(MMRemovalIdentities(@[[p stringByAppendingString:@"/."]]).count == 1)];
        Said([got componentsJoinedByString:@" "]);
        // A doubled slash on the way names the same file.
        Said([NSString stringWithFormat:@"%@ %@", AskThenAct(tree, [h1 stringByAppendingString:@"//a.txt"], SwapTrash, nil, NULL), TwoSay(tree)]);
    } else if ([which isEqualToString:@"held-volume"]) {
        TwoFolders(tree);
        MMRemovalHeld held;
        if (!MMRemovalHold(a, &held)) return 3;
        NSMutableDictionary *is = [MMRemovalIdentities(@[a])[a] mutableCopy];
        BOOL same = MMRemovalHeldIs(&held, is);
        setenv("MINMACS_TEST_NO_VOLUME_UUID", "1", 1);
        BOOL unread = MMRemovalHeldIs(&held, is);
        unsetenv("MINMACS_TEST_NO_VOLUME_UUID");
        is[@"vol"] = @"00000000-0000-0000-0000-000000000000";
        BOOL other = MMRemovalHeldIs(&held, is);
        [is removeObjectForKey:@"vol"];
        BOOL none = MMRemovalHeldIs(&held, is);
        MMRemovalLetGo(&held);
        Said([NSString stringWithFormat:@"%@ %@ %@ %@", YN(same), YN(unread), YN(other), YN(none)]);
    } else if ([which isEqualToString:@"held-list"]) {
        unsigned long long listed = 0;
        MMUndoRecord *r = nil;
        // Two files swap names and swap back while the asked one is listed, from either side, and then two folders do.
        for (NSArray<NSString *> *c in @[@[a, a, b], @[b, a, b], @[a, h1, h2]]) {
            TwoFolders(tree);
            unsigned long long asked = InodeAt(c[0]);
            NSString *said = StageWhile(tree, c[0], ^{ Swap(c[1], c[2]); }, &listed, &r);
            Said([NSString stringWithFormat:@"%@ %@ %@ %@", YN(listed && listed == asked), TwoSay(tree), said, Read(StagedTo(r))]);
            (void)MMRemovalPutBack(@[[MMUndo.shared record:r.rid]]);
        }
        // Then the other file takes the name right before the move, and something new keeps it from going back. It waits
        // in the staging folder, and no list or record names it as the asked one.
        TwoFolders(tree);
        MMRemovalTestAtPoint = ^(const char *at) {
            if (!strcmp(at, "stage-move")) Swap(a, b);
            if (!strcmp(at, "put-back")) Write(a, @"NEW");
        };
        (void)StageWhile(tree, a, ^{ Swap(a, b); }, &listed, &r);
        MMRemovalTestAtPoint = nil;
        NSString *folder = [StagedRoot() stringByAppendingPathComponent:r.parentRid], *at = @"nowhere";
        for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil])
            if ([Read(In(folder, name)) isEqualToString:@"B"]) at = In(folder, name);
        NSString *why = MMRemovalDeleteStagedItem([MMUndo.shared record:r.rid], at, NULL);
        Said([NSString stringWithFormat:@"%@ %@ %@", TwoSay(tree), Read(at), Or(why)]);
        [fm removeItemAtPath:folder error:nil];
    } else return 2;
    return 0;
}

static void HeldCases(void) {
    NSMutableArray *pair = [@[
        @[@"held, pair: two folders swap names while a file in one is read: the item and the folder read are one pair", @"pair"],
        @[@"held, pair: the same from the other side", @"pair"],
        @[@"held, pair: the same when a link to the other folder takes the folder's name", @"pair"],
        @[@"held, pair: a folder that disappears while its file is read gives no identity", @"none"]] mutableCopy];
    for (NSString *side in @[@"one folder", @"the other folder"])
        for (NSString *how in @[@"the delete at once", @"the move to the staging folder", @"the move to the Trash"])
            [pair addObject:@[[NSString stringWithFormat:@"held, pair: folders swapped once the folder is open: both files stay, asked in %@, %@", side, how], [@"B A no|" stringByAppendingString:kStays]]];
    [pair addObjectsFromArray:@[
        @[@"held, pair: one file with a name in both folders: both names stay", [@"SAME SAME no|" stringByAppendingString:kStays]],
        @[@"held, pair: a link takes the folder's name once the folder is open: both files stay", [@"A B no|" stringByAppendingString:kStays]],
        @[@"held, pair: the folder disappears once it is open: both files stay", @"A B no|it is gone"]]];
    PipeCase(@"held-pair", pair);
    PipeCase(@"held-slash", @[
        @[@"held, slash: a file asked with a slash at its end stays", [@"yes A B no|" stringByAppendingString:kStays]],
        @[@"held, slash: so does a link to a folder, and what it points at", [@"yes A B no|" stringByAppendingString:kStays]],
        @[@"held, slash: so does a link that points at nothing", [@"yes A B no|" stringByAppendingString:kStays]],
        @[@"held, slash: each has an identity by its plain name alone", @"yes no no yes no no yes no no no no"],
        @[@"held, slash: a doubled slash on the way names the same file, and it goes", @"yes|nil (none) B"]]);
    PipeCase(@"held-volume", @[
        @[@"held, volume: the asked item is known by its volume's UUID too, and not when that is another one or cannot be read", @"yes no no yes"]]);
    PipeCase(@"held-list", @[
        @[@"held, list: two files swap names and back while one is listed: the list names the held one, and that one is staged", @"yes (none) B yes|nil A"],
        @[@"held, list: the same from the other side", @"yes A (none) yes|nil B"],
        @[@"held, list: the same when their folders swap", @"yes (none) B yes|nil A"],
        @[@"held, list: another file that ends up in the staging folder is never deleted as the asked one", @"NEW A B the record does not list it"]]);
}

#pragma mark - The root of a mounted volume

// The image is made, mounted and let go by this check alone, and only on a GitHub-hosted runner. Nothing acts on it
// before MountIsOwn has said that what is mounted is that image, in the check's own folder. The wall besides keeps every
// act inside $MINMACS_HOME, so the most an act could ever reach is what this check wrote on its own image.

static NSString *const kImageName = @"minmacs-check";

/// Runs hdiutil for at most a minute. YES when it went through, and *out gets what it printed.
static BOOL Hdiutil(NSArray<NSString *> *arguments, NSData **out) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/hdiutil"];
    t.arguments = arguments;
    NSString *file = Path(@"disk/hdiutil.out");
    [NSFileManager.defaultManager createFileAtPath:file contents:nil attributes:nil];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:file];
    if (!h) return NO;
    t.standardOutput = h;
    if (![t launchAndReturnError:nil]) return NO;
    for (int i = 0; i < 600 && t.running; i++) usleep(100000);
    if (t.running) { [t terminate]; return NO; }
    if (out) *out = [NSData dataWithContentsOfFile:file];
    return t.terminationStatus == 0;
}

/// The real path of path by the C library alone, or nil.
static NSString *CRealPath(NSString *path) {
    char buf[PATH_MAX];
    return realpath(path.fileSystemRepresentation, buf) ? @(buf) : nil;
}

/// YES when the small volume that was attached as device is what is mounted at the folder at, and at lies in this check's
/// own folder, own, inside the test home. Asked of the system, never of the code that is checked.
static BOOL MountIsOwn(NSString *at, NSString *own, NSString *device) {
    NSString *home = NSProcessInfo.processInfo.environment[@"MINMACS_HOME"], *realHome = home.length ? CRealPath(home) : nil;
    NSString *realOwn = CRealPath(own), *real = CRealPath(at);
    struct statfs s;
    if (realHome.length < 2 || !device.length || ![realOwn hasPrefix:[realHome stringByAppendingString:@"/"]] ||
        ![real hasPrefix:[realOwn stringByAppendingString:@"/"]] || statfs(real.fileSystemRepresentation, &s) != 0) return NO;
    return [@(s.f_mntonname) isEqualToString:real] && [@(s.f_mntfromname) isEqualToString:device] &&
        (uint64_t)s.f_blocks * s.f_bsize <= 16 << 20;
}

/// The device whose volume hdiutil says it mounted at the folder at, from its plist, or nil.
static NSString *DeviceAt(NSData *plist, NSString *at) {
    NSDictionary *d = plist ? [NSPropertyListSerialization propertyListWithData:plist options:0 format:NULL error:nil] : nil;
    for (NSDictionary *e in MMRecordList(d, @"system-entities")) {
        NSString *point = MMRecordString(e, @"mount-point");
        if (point.length && [CRealPath(point) isEqualToString:CRealPath(at)]) return MMRecordString(e, @"dev-entry");
    }
    return nil;
}

static void MountCases(void) {
    // Only where the whole Mac is thrown away afterwards: never on a person's Mac, a runner on one included.
    NSDictionary *env = NSProcessInfo.processInfo.environment;
    if (![env[@"GITHUB_ACTIONS"] isEqualToString:@"true"] || ![env[@"RUNNER_ENVIRONMENT"] isEqualToString:@"github-hosted"]) {
        printf("NOTE\tmount: a disk image is mounted only on a GitHub-hosted runner, so these checks did not run here\n");
        return;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *own = Path(@"disk"), *image = In(own, @"check.dmg"), *tree = In(own, @"Wt"), *at = In(tree, @"volume");
    [fm createDirectoryAtPath:at withIntermediateDirectories:YES attributes:nil error:nil];
    BOOL made = NO;
    NSData *plist = nil;
    // A hosted runner can say that the image is busy when it has just been made.
    for (int i = 0; i < 4 && !made; i++) {
        if (i) sleep(2);
        [fm removeItemAtPath:image error:nil];
        made = Hdiutil(@[@"create", @"-size", @"8m", @"-layout", @"NONE", @"-fs", @"HFS+", @"-volname", kImageName, image], NULL);
    }
    BOOL attached = made && Hdiutil(@[@"attach", @"-plist", @"-nobrowse", @"-noverify", @"-noautofsck", @"-noautoopen", @"-mountpoint", at, image], &plist);
    NSString *device = attached ? DeviceAt(plist, at) : nil;
    BOOL (^mounted)(void) = ^BOOL { return MountIsOwn(at, own, device); };
    T(@"mount: a small disk image of the check's own is mounted in the check's own folder", @"yes", YN(mounted()));
    NSString *keep = In(at, @"keep.txt"), *deep = In(at, @"in/deep.txt");
    // Each act runs only while that still holds, and starts from the same two files.
    NSString *(^with)(NSString *(^)(void)) = ^NSString *(NSString *(^act)(void)) {
        if (!mounted()) return @"the check's own image is not mounted, so nothing was tried";
        Write(keep, @"KEEP");
        Write(deep, @"DEEP");
        NSString *said = act();
        return [NSString stringWithFormat:@"%@ %@ %@", Read(keep), Read(deep), said];
    };
    T(@"mount: the root of the volume is never held, and an item on it is", @"KEEP DEEP no yes", with(^NSString * {
        MMRemovalHeld root, item;
        BOOL r = MMRemovalHold(at, &root), i = MMRemovalHold(deep, &item);
        if (r) MMRemovalLetGo(&root);
        if (i) MMRemovalLetGo(&item);
        return [NSString stringWithFormat:@"%@ %@", YN(r), YN(i)];
    }));
    T(@"mount: the wall says what it is", @"KEEP DEEP it is the root of a volume", with(^NSString * {
        NSString *real = MMRemovalRealPath(at) ?: at;
        return MMRemovalWallWhyNot(real, @[real], [MMRemovalPlaces placesFor:real]) ?: @"may go";
    }));
    NSString *root = @"KEEP DEEP no|MinMacs never deletes it: it is the root of a volume";
    T(@"mount: the delete at once leaves the volume and everything on it", root, with(^NSString * { return AskThenAct(tree, at, SwapDelete, nil, NULL); }));
    T(@"mount: so does the move to the staging folder", root, with(^NSString * { return AskThenAct(tree, at, SwapStage, nil, NULL); }));
    T(@"mount: so does the move to the Trash", @"KEEP DEEP no|MinMacs could not hold it to check which item it is, so it stays",
      with(^NSString * { return AskThenAct(tree, at, SwapTrash, nil, NULL); }));
    // A link to the volume lies in its own folder, on that folder's disk. It goes as a link.
    NSString *link = In(tree, @"link");
    for (int act = SwapDelete; act <= SwapTrash; act++) {
        NSString *how = act == SwapDelete ? @"the delete at once" : act == SwapStage ? @"the move to the staging folder" : @"the move to the Trash";
        T([@"mount: a link to the volume goes as the link it is, and the volume stays, " stringByAppendingString:how], @"KEEP DEEP no yes|nil", with(^NSString * {
            (void)symlink(at.fileSystemRepresentation, link.fileSystemRepresentation);
            MMUndoRecord *r = nil;
            NSString *said = AskThenAct(tree, link, act, nil, &r), *left = YN(InodeAt(link) != 0);
            // What only moved comes back and is taken away, so the next act has a link of its own.
            if (act != SwapDelete) (void)MMRemovalPutBack(@[[MMUndo.shared record:r.rid]]);
            (void)unlink(link.fileSystemRepresentation);
            return [NSString stringWithFormat:@"%@ %@", left, said];
        }));
    }
    T(@"mount: a file far enough down on the volume goes when it is asked for, and only that file", @"KEEP DEEP (none) yes|nil", with(^NSString * {
        NSString *file = In(at, @"one/two/three.txt");
        Write(file, @"GO");
        NSString *said = AskThenAct(tree, file, SwapDelete, nil, NULL);
        return [NSString stringWithFormat:@"%@ %@", Read(file), said];
    }));
    BOOL free = !attached;
    for (int i = 0; i < 5 && !free; i++) {
        if (i) sleep(1);
        free = Hdiutil(i < 3 ? @[@"detach", at] : @[@"detach", @"-force", at], NULL);
    }
    // The folder is removed only once nothing is mounted in it.
    struct stat inside, outside;
    free = free && stat(at.fileSystemRepresentation, &inside) == 0 && stat(tree.fileSystemRepresentation, &outside) == 0 && inside.st_dev == outside.st_dev;
    T(@"mount: the image is let go again", @"yes", YN(free));
    if (free) [fm removeItemAtPath:own error:nil];
}
