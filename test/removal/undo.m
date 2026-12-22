// Included by pipes.m after held.m, whose folders, swaps and acts it uses. What MinMacs moved to the Trash can go back,
// also when macOS refuses every look in the Trash, and words that say it is not back say where it is.
//
//   removaltest --pipe undo-<case> <dir> ──▶ one line per check, ended by the same alarm as the pipe cases
//
// Without Full Disk Access a move into the Trash goes through and a look in it is refused. Here the test home's own
// Trash gets mode 0 right after the move, "trash-moved", and gets its mode back only once the act, its list and its
// record are over. Every file is a fixture under <dir> or in that Trash, inside $MINMACS_HOME.
#import "Core/Store/MMLog.h"

/// A check that passes the item it was made for: the aged-cache and temp rows, or a Chrome clone, with no scan.
@interface MMPassingCheck : MMClutterTrashCheck
@property (copy) NSString *of;
@property (copy) NSDictionary *is;
@property BOOL clone;
@end
@implementation MMPassingCheck
- (NSDictionary *)identity { return self.is; }
- (BOOL)isChromeClone { return self.clone; }
- (BOOL)matchesPath:(NSString *)path { return [self matchesIdentityAtPath:path]; }
- (NSString *)payloadUseProblemAtPath:(NSString *)path inUse:(BOOL *)inUse { return nil; }
- (BOOL)matchesIdentityAtPath:(NSString *)path { return [path isEqualToString:self.of] && InodeAt(path) == [self.is[@"ino"] unsignedLongLongValue]; }
@end

static void LookAllowed(BOOL yes) { (void)chmod(MMTrashFolder().fileSystemRepresentation, yes ? 0700 : 0); }

/// Moves path to the Trash as AskThenAct does, or with check as an item with a check goes. At "trash-moved" first runs,
/// and then every look in the Trash is refused until the act is over. also runs at every point before that.
static NSString *TrashUnseen(NSString *tree, NSString *path, MMClutterTrashCheck *check, void (^also)(const char *at), void (^first)(void), MMUndoRecord **rec) {
    MMRemovalTestAtPoint = ^(const char *at) {
        if (also) also(at);
        if (strcmp(at, "trash-moved") != 0) return;
        if (first) first();
        LookAllowed(NO);
    };
    NSString *said = nil;
    if (!check) said = AskThenAct(tree, path, SwapTrash, nil, rec);
    else {
        MMUndoRecord *r = Begin(@"trash", @"undo: an item with a check");
        MMRemovalDecision *d = MMRemovalDecide(MMRemovalClutter, nil, nil);
        MMRemovalNote(r, d, nil);
        MMRemovalAsk(r, @[path]);
        NSError *e = nil;
        BOOL ok = MMRemovalApplyCheckedTrash(path, check, d, r, &e);
        [MMUndo.shared finish:r ok:ok freed:0 error:ok ? nil : @"test"];
        said = [NSString stringWithFormat:@"%@|%@", YN(ok), Or(e.localizedDescription)];
        *rec = r;
    }
    MMRemovalTestAtPoint = nil;
    LookAllowed(YES);
    return said;
}

/// Where the saved record says its one item is, or nil.
static NSString *SavedPlace(MMUndoRecord *r) {
    NSArray<NSDictionary *> *t = MMRecordList([MMUndo.shared record:r.rid].payload, @"trashed");
    return t.count == 1 ? MMRecordString(t.firstObject, @"to") : nil;
}
/// YES when the saved record and MinMacs's own list both name one item, at one Trash path, with the identity was.
static BOOL SavedAs(MMUndoRecord *r, NSDictionary *was) {
    NSDictionary *saved = MMRecordList([MMUndo.shared record:r.rid].payload, @"trashed").firstObject, *listed = MMRemovalTrashListItems(r.rid, NULL).lastObject;
    NSString *to = SavedPlace(r);
    if (!to.length || ![MMRecordString(listed, @"to") isEqualToString:to] || !was) return NO;
    for (NSDictionary *x in @[saved, listed])
        if (![MMRecordNumber(x, @"ino") isEqual:was[@"ino"]] || ![Or(MMRecordString(x, @"vol")) isEqualToString:Or(was[@"vol"])]) return NO;
    return YES;
}

/// path goes to the Trash unseen, and an Undo brings it back. "<yes or no>|<why not> <the record and the list name it>
/// <it is said to be stranded> <what the Undo said> <the very item is back> <what lies in the Trash besides>".
static NSString *ThereAndBack(NSString *tree, NSString *path, MMClutterTrashCheck *check, void (^first)(void)) {
    NSDictionary *was = MMFileIdentity(path);
    NSUInteger had = TrashCount();
    MMUndoRecord *r = nil;
    NSString *said = TrashUnseen(tree, path, check, nil, first, &r);
    BOOL named = SavedAs(r, was), stranded = MMRemovalTrashStrandedWords(@[[MMUndo.shared record:r.rid]]) != nil;
    NSString *undo = Or([MMUndo.shared restore:r.rid]);
    return [NSString stringWithFormat:@"%@ %@ %@ %@ %@ %ld", said, YN(named), YN(stranded), undo,
            YN(InodeAt(path) == [was[@"ino"] unsignedLongLongValue]), (long)TrashCount() - (long)had];
}

/// The path of the item with that inode directly in folder, or "nowhere". By id, since other checks leave files that say
/// the same, under the same names, in the test home's Trash.
static NSString *WhereIs(NSString *folder, unsigned long long ino) {
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil])
        if (ino && InodeAt(In(folder, name)) == ino) return In(folder, name);
    return @"nowhere";
}
/// Gives the item with that inode in the Trash another spelling of its name there, byte for byte.
static void Respell(unsigned long long ino, NSString *(^how)(NSString *name)) {
    NSString *at = WhereIs(MMTrashFolder(), ino);
    (void)rename(at.UTF8String, [NSString stringWithFormat:@"%@/%@", MMTrashFolder(), how(at.lastPathComponent)].UTF8String);
}

/// path goes to the Trash unseen, and nothing says that it is what lies there: no record names it, the words say where it
/// is, it stays whole and is listed. "<yes or no> <the words say where> <a record names it> <listed>". It is removed then.
static NSString *NotKnown(NSString *tree, NSString *path, MMClutterTrashCheck *check, void (^first)(void)) {
    unsigned long long ino = InodeAt(path);
    MMUndoRecord *r = nil;
    NSString *said = TrashUnseen(tree, path, check, nil, first, &r), *at = WhereIs(MMTrashFolder(), ino);
    NSString *line = [NSString stringWithFormat:@"%@ %@ %@ %@", [said substringToIndex:2], YN([said containsString:at]), YN(SavedPlace(r) != nil),
                      YN([MMRemovalTrashStrandedWords(@[[MMUndo.shared record:r.rid]]) containsString:at])];
    [NSFileManager.defaultManager removeItemAtPath:at error:nil];
    return line;
}
/// The same when path itself moves to aside right before the move and other takes its name, with every look in shut
/// refused from then on. other is what went. "<yes or no> <the words say where other is> <a record names it>".
static NSString *ElsewhereUnseen(NSString *tree, NSString *path, NSString *aside, NSString *shut, NSString *other) {
    unsigned long long ino = InodeAt(other);
    MMUndoRecord *r = nil;
    NSString *said = TrashUnseen(tree, path, nil, ^(const char *at) {
        if (strcmp(at, "trash-move") != 0) return;
        (void)rename(path.fileSystemRepresentation, aside.fileSystemRepresentation);
        (void)rename(other.fileSystemRepresentation, path.fileSystemRepresentation);
        (void)chmod(shut.fileSystemRepresentation, 0);
    }, nil, &r);
    (void)chmod(shut.fileSystemRepresentation, 0700);
    NSString *at = WhereIs(MMTrashFolder(), ino);
    NSString *line = [NSString stringWithFormat:@"%@ %@ %@", [said substringToIndex:2], YN([said containsString:at]), YN(SavedPlace(r) != nil)];
    [NSFileManager.defaultManager removeItemAtPath:at error:nil];
    return line;
}

static MMPassingCheck *Passing(NSString *path, BOOL clone) {
    MMPassingCheck *c = [MMPassingCheck new];
    c.of = path; c.is = MMFileIdentity(path); c.clone = clone;
    return c;
}

/// The log refuses every row, as on a full disk.
static int RefuseCommit(void *unused) { (void)unused; return 1; }

static int UndoChild(NSString *which, NSString *tree) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *h1 = In(tree, @"h1"), *h2 = In(tree, @"h2"), *h3 = In(tree, @"h3"), *a = In(h1, @"a.txt"), *b = In(h2, @"a.txt"), *away = In(tree, @"away");
    [fm createDirectoryAtPath:tree withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:MMTrashFolder() withIntermediateDirectories:YES attributes:nil error:nil];
    LookAllowed(YES);   // a case that its alarm ended may have left it shut
    /// Another folder's link takes the name of h1, which moves on to h3.
    void (^turn)(void) = ^{
        (void)rename(h1.fileSystemRepresentation, h3.fileSystemRepresentation);
        (void)symlink(away.fileSystemRepresentation, h1.fileSystemRepresentation);
    };
    if ([which isEqualToString:@"undo-unseen"]) {
        TwoFolders(tree);
        Said(ThereAndBack(tree, a, nil, nil));
        Said(ThereAndBack(tree, h1, nil, nil));
        // The name is taken in the Trash already, by an item of the person's own.
        NSString *mine = In(MMTrashFolder(), @"a.txt");
        Write(mine, @"MINE");
        Said([NSString stringWithFormat:@"%@ %@", ThereAndBack(tree, a, nil, nil), Read(mine)]);
        [fm removeItemAtPath:mine error:nil];
        // A file with a second name.
        NSString *one = In(h1, @"twin"), *two = In(h2, @"twin");
        Write(one, @"SAME");
        (void)link(one.fileSystemRepresentation, two.fileSystemRepresentation);
        Said([NSString stringWithFormat:@"%@ %@", ThereAndBack(tree, one, nil, nil), YN(InodeAt(two) == InodeAt(one))]);
        // The Trash holds the name in another case, where its volume folds case, and with the accents in either form.
        unsigned long long ino = InodeAt(a);
        Said(ThereAndBack(tree, a, nil, ^{
            if (pathconf(MMTrashFolder().fileSystemRepresentation, _PC_CASE_SENSITIVE) == 0) Respell(ino, ^NSString *(NSString *name) { return name.uppercaseString; });
        }));
        NSString *berry = In(h1, @"bl\u00e5b\u00e6r \u00e9.txt");
        Write(berry, @"BERRY");
        ino = InodeAt(berry);
        Said(ThereAndBack(tree, berry, nil, ^{ Respell(ino, ^NSString *(NSString *name) { return name.precomposedStringWithCanonicalMapping; }); }));
        Said(ThereAndBack(tree, berry, nil, ^{ Respell(ino, ^NSString *(NSString *name) { return name.decomposedStringWithCanonicalMapping; }); }));
    } else if ([which isEqualToString:@"undo-unknown"]) {
        // What is never opened, what its owner may not read, and a file whose other name was asked for right after the move.
        TwoFolders(tree);
        NSString *pipe = In(h1, @"a.pipe"), *one = In(h1, @"twin"), *two = In(h2, @"twin"), *shut = In(tree, @"shut");
        MakePipe(pipe);
        Said(NotKnown(tree, pipe, nil, nil));
        (void)chmod(a.fileSystemRepresentation, 0);
        Said(NotKnown(tree, a, nil, nil));
        Write(one, @"SAME");
        (void)link(one.fileSystemRepresentation, two.fileSystemRepresentation);
        Said([NSString stringWithFormat:@"%@ %@", NotKnown(tree, one, nil, ^{
            struct stat st;
            (void)lstat(two.fileSystemRepresentation, &st);
            int fd = open(two.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
            if (fd >= 0) close(fd);
        }), Read(two)]);
        // The asked pipe lies in another folder that refuses a look, and the pipe that took its name went.
        [fm createDirectoryAtPath:shut withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *other = In(h2, @"b.pipe");
        MakePipe(pipe);
        MakePipe(other);
        Said([NSString stringWithFormat:@"%@ %@", ElsewhereUnseen(tree, pipe, In(shut, @"a.pipe"), shut, other), KindAt(In(shut, @"a.pipe"))]);
        // The asked file lies under its own name in another folder named as the Trash is, in one that refuses a look.
        TwoFolders(tree);
        NSString *like = In(shut, MMTrashFolder().lastPathComponent);
        [fm createDirectoryAtPath:like withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *odd = In(h1, @"unlike.txt");
        Write(odd, @"ODD");
        Said([NSString stringWithFormat:@"%@ %@", ElsewhereUnseen(tree, odd, In(like, @"unlike.txt"), shut, b), Read(In(like, @"unlike.txt"))]);
    } else if ([which isEqualToString:@"undo-refused"]) {
        // An Undo while the look is refused says where the item is, and the same Undo later brings it back.
        TwoFolders(tree);
        MMUndoRecord *r = nil;
        (void)AskThenAct(tree, a, SwapTrash, nil, &r);
        NSString *to = SavedPlace(r) ?: @"nowhere";
        LookAllowed(NO);
        NSString *said = Or([MMUndo.shared restore:r.rid]);
        LookAllowed(YES);
        Said([NSString stringWithFormat:@"%@ %@ %@", YN([said containsString:to]), YN([said containsString:@"no longer holds"]), Read(to)]);
        // Something new at the old place is never written over, and the words say where the item waits.
        Write(a, @"NEW");
        said = Or([MMUndo.shared restore:r.rid]);
        Said([NSString stringWithFormat:@"%@ %@ %@", YN([said containsString:to]), Read(a), Read(to)]);
        [fm removeItemAtPath:a error:nil];
        Said([NSString stringWithFormat:@"%@ %@", Or([MMUndo.shared restore:r.rid]), Read(a)]);
        // A second name of the file at its old place does not say that the name in the Trash is gone, so the list keeps it.
        (void)AskThenAct(tree, a, SwapTrash, nil, &r);
        to = SavedPlace(r) ?: @"nowhere";
        (void)link(to.fileSystemRepresentation, a.fileSystemRepresentation);
        LookAllowed(NO);
        said = Or([MMUndo.shared restore:r.rid]);
        LookAllowed(YES);
        Said([NSString stringWithFormat:@"%@ %lu %@ %@", YN([said containsString:to]), (unsigned long)MMRemovalTrashListItems(r.rid, NULL).count, Read(a), Read(to)]);
        [fm removeItemAtPath:to error:nil];
        // A file with one name that the person put back is back, whatever the Trash refuses.
        (void)AskThenAct(tree, a, SwapTrash, nil, &r);
        (void)rename((SavedPlace(r) ?: @"nowhere").fileSystemRepresentation, a.fileSystemRepresentation);
        LookAllowed(NO);
        said = Or([MMUndo.shared restore:r.rid]);
        LookAllowed(YES);
        Said([NSString stringWithFormat:@"%@ %lu %@", said, (unsigned long)MMRemovalTrashListItems(r.rid, NULL).count, Read(a)]);
        // The same for a family, whose members lie in one folder in the Trash.
        NSString *m1 = In(h1, @"m1"), *m2 = In(h1, @"m2");
        Write(m1, @"M1");
        Write(m2, @"M2");
        MMUndoRecord *family = Begin(@"trash", @"undo: a family");
        MMRemovalDecision *keep = MMRemovalDecide(MMRemovalClutter, nil, nil);
        MMRemovalNote(family, keep, nil);
        MMRemovalAsk(family, @[In(h1, @"undo family")]);
        NSInteger went = MMRemovalApplyHeld(@[m1, m2], nil, @"undo family", keep, family, [NSMutableArray new], NULL);
        MMRemovalDone(family, nil);
        family = Done(family);
        to = Or(MMRecordString(MMRecordDict(family.payload, @"held"), @"to"));
        for (NSString *shut in @[MMTrashFolder(), to]) {
            (void)chmod(shut.fileSystemRepresentation, 0);
            said = Or([MMUndo.shared restore:family.rid]);
            (void)chmod(shut.fileSystemRepresentation, 0700);
            Said([NSString stringWithFormat:@"%ld %@ %@ %@", (long)went, YN([said containsString:to]), Read(In(to, @"m1")), Read(In(to, @"m2"))]);
        }
        Said([NSString stringWithFormat:@"%@ %@ %@", Or([MMUndo.shared restore:family.rid]), Read(m1), Read(m2)]);
    } else if ([which isEqualToString:@"undo-checked"] || [which isEqualToString:@"undo-clone"]) {
        BOOL clone = [which isEqualToString:@"undo-clone"];
        TwoFolders(tree);
        if (!clone) Said(ThereAndBack(tree, a, Passing(a, NO), nil));
        else {
            // A Chrome clone that was not looked at in the Trash gets no record. It is listed there, and stays whole.
            MMUndoRecord *c = nil;
            unsigned long long ino = InodeAt(a);
            NSString *words = TrashUnseen(tree, a, Passing(a, YES), nil, nil, &c), *in = WhereIs(MMTrashFolder(), ino);
            Said([NSString stringWithFormat:@"%@ %@ %@ %@ %@", [words substringToIndex:2], YN([words containsString:in]), YN(SavedPlace(c) != nil), Read(in),
                  YN([MMRemovalTrashStrandedWords(@[[MMUndo.shared record:c.rid]]) containsString:in])]);
            [fm removeItemAtPath:in error:nil];
        }
        // Another file takes the name between the check and the move.
        MMUndoRecord *r = nil;
        TwoFolders(tree);
        unsigned long long other = InodeAt(b);
        NSString *said = TrashUnseen(tree, a, Passing(a, clone), ^(const char *at) { if (!strcmp(at, "after-final-check")) Swap(a, b); }, nil, &r);
        NSString *at = WhereIs(MMTrashFolder(), other);
        Said([NSString stringWithFormat:@"%@ %@ %@ %@", TwoSay(tree), [said substringToIndex:2], YN([said containsString:at]), YN(SavedPlace(r) != nil)]);
        [fm removeItemAtPath:at error:nil];
    } else if ([which isEqualToString:@"undo-links"]) {
        [fm createDirectoryAtPath:away withIntermediateDirectories:YES attributes:nil error:nil];
        MMUndoRecord *r = nil;
        TwoFolders(tree);
        unsigned long long other = InodeAt(b);
        MMRemovalTestAtPoint = ^(const char *at) {
            if (!strcmp(at, "trash-move")) Swap(a, b);
            if (!strcmp(at, "put-back")) turn();
        };
        NSString *said = AskThenAct(tree, a, SwapTrash, nil, &r);
        MMRemovalTestAtPoint = nil;
        NSString *at = WhereIs(MMTrashFolder(), other);
        Said([NSString stringWithFormat:@"%@ %@ %@ %@", Read(In(away, @"a.txt")), Read(b), [said substringToIndex:2], YN([said containsString:at])]);
        [fm removeItemAtPath:at error:nil];
        // A link that led to the item when it was asked for is no new one: the other file goes back where it was.
        TwoFolders(tree);
        (void)symlink(h1.fileSystemRepresentation, h3.fileSystemRepresentation);
        __block NSString *through = nil;
        SwapAt("trash-move", ^{ Swap(a, b); }, ^{ through = AskThenAct(tree, In(h3, @"a.txt"), SwapTrash, nil, NULL); });
        Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), through]);
        // A family's member whose name another file took: a new link, then a new file, keeps that one from going back.
        for (int file = 0; file < 2; file++) {
            TwoFolders(tree);
            NSString *m1 = In(h1, @"m1");
            Write(m1, @"M1");
            MMUndoRecord *family = Begin(@"trash", @"undo: a family member that stays");
            MMRemovalDecision *keep = MMRemovalDecide(MMRemovalClutter, nil, nil);
            MMRemovalNote(family, keep, nil);
            MMRemovalAsk(family, @[In(h1, @"link family")]);
            NSMutableArray<NSString *> *refused = [NSMutableArray new];
            MMRemovalTestAtPoint = ^(const char *point) {
                if (!strcmp(point, "member-move")) Swap(m1, b);
                if (strcmp(point, "put-back") != 0) return;
                if (file) Write(m1, @"NEW"); else turn();
            };
            NSInteger went = MMRemovalApplyHeld(@[m1], nil, @"link family", keep, family, refused, NULL);
            MMRemovalTestAtPoint = nil;
            MMRemovalDone(family, nil);
            family = Done(family);
            NSString *to = In(Or(MMRecordString(MMRecordDict(family.payload, @"held"), @"to")), @"m1");
            Said([NSString stringWithFormat:@"%ld %@ %@ %@ %@ %@", (long)went, Read(m1), Read(In(away, @"m1")), Read(b), Read(to), YN([refused.firstObject containsString:to])]);
            if ([to hasPrefix:[MMTrashFolder() stringByAppendingString:@"/"]]) [fm removeItemAtPath:to.stringByDeletingLastPathComponent error:nil];
        }
        // The staging folder itself moves on while another file waits in it: the words say where that one is now.
        TwoFolders(tree);
        other = InodeAt(b);
        NSString *aside = In(tree, @"staged-aside");
        MMRemovalTestAtPoint = ^(const char *point) {
            if (!strcmp(point, "stage-move")) Swap(a, b);
            if (strcmp(point, "put-back") != 0) return;
            Write(a, @"NEW");
            for (NSString *name in [fm contentsOfDirectoryAtPath:StagedRoot() error:nil])
                if (![WhereIs(In(StagedRoot(), name), other) isEqualToString:@"nowhere"]) (void)rename(In(StagedRoot(), name).fileSystemRepresentation, aside.fileSystemRepresentation);
        };
        said = AskThenAct(tree, a, SwapStage, nil, &r);
        MMRemovalTestAtPoint = nil;
        Said([NSString stringWithFormat:@"%@ %@ %@", TwoSay(tree), [said substringToIndex:2], YN([said containsString:Or(MMRemovalRealPath(WhereIs(aside, other)))])]);
    } else if ([which isEqualToString:@"undo-unwritten"]) {
        // The log takes no more rows once the item went: it goes back, and nothing names it.
        MMUndoRecord *r = nil;
        TwoFolders(tree);
        MMRemovalTestAtPoint = ^(const char *at) { if (!strcmp(at, "trash-moved")) { [MMLog.shared setTestCommitHook:RefuseCommit]; } };
        NSString *said = AskThenAct(tree, a, SwapTrash, nil, &r);
        MMRemovalTestAtPoint = nil;
        [MMLog.shared setTestCommitHook:NULL];
        Said([NSString stringWithFormat:@"%@ %@ %lu %lu", TwoSay(tree), said, (unsigned long)MMRecordList(r.payload, @"trashed").count, (unsigned long)MMRemovalTrashListItems(r.rid, NULL).count]);
        // Something new at its old name keeps it in the Trash: that is not written over, and the words say where it is.
        TwoFolders(tree);
        unsigned long long ino = InodeAt(a);
        MMRemovalTestAtPoint = ^(const char *at) { if (!strcmp(at, "after-list")) { Write(a, @"NEW"); [MMLog.shared setTestCommitHook:RefuseCommit]; } };
        said = AskThenAct(tree, a, SwapTrash, nil, &r);
        MMRemovalTestAtPoint = nil;
        [MMLog.shared setTestCommitHook:NULL];
        NSString *at = WhereIs(MMTrashFolder(), ino);
        Said([NSString stringWithFormat:@"%@ %@ %@", TwoSay(tree), [said substringToIndex:2], YN([said containsString:at])]);
        [fm removeItemAtPath:at error:nil];
        // The same while the id of its volume cannot be read: the words say that, and never that another item lies there.
        TwoFolders(tree);
        ino = InodeAt(a);
        MMRemovalTestAtPoint = ^(const char *point) { if (!strcmp(point, "after-list")) { setenv("MINMACS_TEST_NO_VOLUME_UUID", "1", 1); [MMLog.shared setTestCommitHook:RefuseCommit]; } };
        said = AskThenAct(tree, a, SwapTrash, nil, &r);
        MMRemovalTestAtPoint = nil;
        [MMLog.shared setTestCommitHook:NULL];
        unsetenv("MINMACS_TEST_NO_VOLUME_UUID");
        at = WhereIs(MMTrashFolder(), ino);
        Said([NSString stringWithFormat:@"%@ %@ %@ %@", [said substringToIndex:2], YN([said containsString:at]), YN([said containsString:@"the id of its volume cannot be read now"]), YN([said containsString:@"another item"])]);
        [fm removeItemAtPath:at error:nil];
        // MinMacs's own list takes no second write: Undo would not believe the record, so the item goes back.
        TwoFolders(tree);
        NSString *lists = [MMExpertDir(@"core") stringByAppendingPathComponent:@"trashed"];
        MMRemovalTestAtPoint = ^(const char *point) { if (!strcmp(point, "trash-moved")) (void)chmod(lists.fileSystemRepresentation, 0500); };
        said = AskThenAct(tree, a, SwapTrash, nil, &r);
        MMRemovalTestAtPoint = nil;
        (void)chmod(lists.fileSystemRepresentation, 0700);
        Said([NSString stringWithFormat:@"%@ %@ %@", TwoSay(tree), said, YN(MMRemovalTrashStrandedWords(@[[MMUndo.shared record:r.rid]]) != nil)]);
        // Nor does it take the mark that keeps the purge from a family's folder: then no member moves.
        MMUndoRecord *family = Begin(@"trash", @"undo: a family with no mark");
        MMRemovalDecision *keep = MMRemovalDecide(MMRemovalClutter, nil, nil);
        MMRemovalNote(family, keep, nil);
        MMRemovalAsk(family, @[In(h1, @"unmarked family")]);
        MMRemovalTestAtPoint = ^(const char *point) { if (!strcmp(point, "after-list")) (void)chmod(lists.fileSystemRepresentation, 0500); };
        NSError *e = nil;
        NSInteger went = MMRemovalApplyHeld(@[a], nil, @"unmarked family", keep, family, [NSMutableArray new], &e);
        MMRemovalTestAtPoint = nil;
        (void)chmod(lists.fileSystemRepresentation, 0700);
        [MMUndo.shared finish:family ok:NO freed:0 error:@"test"];
        Said([NSString stringWithFormat:@"%ld %@ %@", (long)went, Read(a), Or(e.localizedDescription)]);
    } else return 2;
    return 0;
}

static void UndoCases(void) {
    NSString *back = @"yes|nil yes no nil yes 0";
    PipeCase(@"undo-unseen", @[
        @[@"undo, no look in the Trash: a file is named by the record and the list, is not stranded, and comes back", back],
        @[@"undo, no look in the Trash: so does a folder", back],
        @[@"undo, no look in the Trash: so does one whose name an item in the Trash had, and that one stays", [back stringByAppendingString:@" MINE"]],
        @[@"undo, no look in the Trash: so does one name of a file with two", [back stringByAppendingString:@" yes"]],
        @[@"undo, no look in the Trash: so does one the Trash holds in another case", back],
        @[@"undo, no look in the Trash: so does one with accents, held in the composed form", back],
        @[@"undo, no look in the Trash: and in the decomposed form", back]]);
    PipeCase(@"undo-unknown", @[
        @[@"undo, not known: a pipe, which is never opened, gets no record, the words say where it is, and it is listed", @"no yes no yes"],
        @[@"undo, not known: the same for a file its owner may not read", @"no yes no yes"],
        @[@"undo, not known: the same for one name of a file when the other was just asked for, and the other name stays", @"no yes no yes SAME"],
        @[@"undo, not known: the asked pipe lies in another folder that refuses a look: what went is never recorded as it, and the words say where that is", @"no yes no pipe"],
        @[@"undo, not known: the same for a file in another folder with the Trash's name", @"no yes no ODD"]]);
    PipeCase(@"undo-refused", @[
        @[@"undo while the Trash refuses a look: the words say where the item is, never that it is gone, and it stays", @"yes no A"],
        @[@"undo: something new at the old place is not written over, and the words say where the item waits", @"yes NEW A"],
        @[@"undo: with the look allowed and the place free the same Undo brings it back", @"nil A"],
        @[@"undo while the Trash refuses a look: a second name at the old place does not say the one in the Trash is gone, and the list keeps it", @"yes 1 A A"],
        @[@"undo while the Trash refuses a look: a file with one name that is at its old place is back", @"nil 0 A"],
        @[@"undo while the Trash refuses a look: a family's words say where its folder is, and it stays", @"2 yes M1 M2"],
        @[@"undo while the family's folder refuses a look: the same, and no member is called missing", @"2 yes M1 M2"],
        @[@"undo: with the look allowed the same Undo brings the family back", @"nil M1 M2"]]);
    PipeCase(@"undo-checked", @[
        @[@"undo, an item with a check, no look in the Trash: it is named and comes back", back],
        @[@"undo, an item with a check, no look in the Trash: another file that went is never recorded, and the words say where it is", @"(none) A no yes no"]]);
    PipeCase(@"undo-clone", @[
        @[@"undo, a Chrome clone, no look in the Trash: no record names it, the words say where it is, and it is listed once a look is allowed", @"no yes no A yes"],
        @[@"undo, a Chrome clone, no look in the Trash: another file that went is never recorded, and the words say where it is", @"(none) A no yes no"]]);
    PipeCase(@"undo-links", @[
        @[@"undo, links: a file put back never goes through a new link: it waits in the Trash, and the words say where", @"(none) A no yes"],
        @[@"undo, links: through a link that led there all along it goes back where it was", @"B A no|it changed since MinMacs looked"],
        @[@"undo, links: nor does a family's member, and the words name its path", @"0 (none) (none) M1 B yes"],
        @[@"undo, links: a new file at the member's name is not written over, and the words name the path", @"0 NEW (none) M1 B yes"],
        @[@"undo, staging: when the staging folder moved too, the words name the path where the other file is now", @"NEW A no yes"]]);
    PipeCase(@"undo-unwritten", @[
        @[@"undo, a log that takes no more rows: the item goes back, and nothing names it", @"A B no|MinMacs could not write the record that Undo reads, so it put the item back where it was 0 0"],
        @[@"undo, a log that takes no more rows: a new file at the old name is not written over, and the words say where the item is", @"NEW B no yes"],
        @[@"undo, a log that takes no more rows and a volume whose id cannot be read: the words say so and where the item is", @"no yes yes no"],
        @[@"undo, a list that takes no second write: the item goes back, and nothing is called stranded", @"A B no|MinMacs could not write its own list of where the item went, so it put the item back where it was no"],
        @[@"undo, a list that takes no mark: no member of a family moves", [@"0 A " stringByAppendingString:MMRemovalTrashListUnwritten]]]);
}
