// Included by pipes.m. Issue #98 and its follow-up: MinMacs never acts on another item than the one it was asked for,
// whoever swaps names meanwhile. Each swap is made at a fixed point, never by luck, and a file is told by what it says.
//
//   removaltest --pipe swap-<case> <dir> ──▶ one line per check, ended by the same alarm as the pipe cases
//
// The points, in the order an act passes them:
//   after the paths were asked for, or while the item is read for the act ... no hook needed
//   after the last look by path ............... +[MMRemovalPlaces placesFor:], which the wall asks last
//   while the Trash is emptied ................ +[MMSizer quick:], between the move aside and the delete
//   inside MMRemovalRealPath, and between the last look and a rename ... MMRemovalTestAtPoint
// Every file is a fixture under <dir> or in the test home's own Trash, inside $MINMACS_HOME.
#import <objc/runtime.h>

static void PipeCase(NSString *which, NSArray<NSArray<NSString *> *> *checks);

static NSString *const kStays = @"another item lies there than the one MinMacs was to remove, so it stays";

static void Swap(NSString *a, NSString *b) { (void)renamex_np(a.fileSystemRepresentation, b.fileSystemRepresentation, RENAME_SWAP); }
static NSString *In(NSString *tree, NSString *name) { return [tree stringByAppendingPathComponent:name]; }

/// h1/a.txt says A and h2/a.txt says B, made anew.
static void TwoFolders(NSString *tree) {
    for (NSString *h in @[@"h1", @"h2", @"h3"]) [NSFileManager.defaultManager removeItemAtPath:In(tree, h) error:nil];
    Write(In(tree, @"h1/a.txt"), @"A");
    Write(In(tree, @"h2/a.txt"), @"B");
}
/// What lies at the two names now.
static NSString *TwoSay(NSString *tree) { return [NSString stringWithFormat:@"%@ %@", Read(In(tree, @"h1/a.txt")), Read(In(tree, @"h2/a.txt"))]; }

typedef NS_ENUM(int, SwapAct) { SwapDelete, SwapStage, SwapTrash };

/// Asks for path, runs between, and acts. "<yes or no>|<why not, or nil>". An item that could not be staged says why in
/// the record's "unstaged". *rec gets the record.
static NSString *AskThenAct(NSString *tree, NSString *path, SwapAct act, void (^between)(void), MMUndoRecord **rec) {
    MMUndoRecord *parent = act == SwapStage ? Unfinished(@"swaps: a Wrap Up", tree, nil) : nil;
    MMUndoRecord *r = parent ? Part(parent.rid, @"swaps: a part") : Begin(@"trash", @"swaps");
    MMRemovalDecision *d = act == SwapTrash ? MMRemovalDecide(MMRemovalClutter, nil, nil) : MMRemovalTestDeleteDecision(MMRemovalClutter);
    MMRemovalNote(r, d, nil);
    MMRemovalAsk(r, @[path]);
    if (between) between();
    NSError *e = nil;
    BOOL ok = MMRemovalApply(path, d, r, &e);
    NSString *why = e.localizedDescription ?: MMRecordString(MMRecordList(r.payload, @"unstaged").firstObject, @"why");
    [MMUndo.shared finish:r ok:ok freed:0 error:ok ? nil : @"test"];
    if (parent) [MMUndo.shared finish:parent ok:NO freed:0 error:@"test"];
    if (rec) *rec = r;
    return [NSString stringWithFormat:@"%@|%@", YN(ok), Or(why)];
}

/// Runs act, with swap made once, right after the wall's places were read: the last thing asked by path.
static void SwapAfterWall(void (^swap)(void), void (^act)(void)) {
    Method m = class_getClassMethod(MMRemovalPlaces.class, @selector(placesFor:));
    IMP was = method_getImplementation(m);
    MMRemovalPlaces *(*call)(id, SEL, NSString *) = (void *)was;
    __block BOOL did = NO;
    IMP mine = imp_implementationWithBlock(^MMRemovalPlaces *(id me, NSString *path) {
        MMRemovalPlaces *p = call(me, @selector(placesFor:), path);
        if (!did) { did = YES; swap(); }
        return p;
    });
    method_setImplementation(m, mine);
    @try { act(); } @finally { method_setImplementation(m, was); imp_removeBlock(mine); }
}
/// The same with swap made once, right after the first size was read.
static void SwapAfterSize(void (^swap)(void), void (^act)(void)) {
    Method m = class_getClassMethod(MMSizer.class, @selector(quick:));
    IMP was = method_getImplementation(m);
    MMSize (*call)(id, SEL, NSString *) = (void *)was;
    __block BOOL did = NO;
    IMP mine = imp_implementationWithBlock(^MMSize(id me, NSString *root) {
        MMSize s = call(me, @selector(quick:), root);
        if (!did) { did = YES; swap(); }
        return s;
    });
    method_setImplementation(m, mine);
    @try { act(); } @finally { method_setImplementation(m, was); imp_removeBlock(mine); }
}
/// Runs act with swap made once, the first time it passes point.
static void SwapAt(const char *point, void (^swap)(void), void (^act)(void)) {
    __block BOOL did = NO;
    MMRemovalTestAtPoint = ^(const char *at) { if (!did && !strcmp(at, point)) { did = YES; swap(); } };
    @try { act(); } @finally { MMRemovalTestAtPoint = nil; }
}

/// A catalog that has something swapped while it reads an item, and lets the item go.
@interface MMSwapCatalog : MMClutterCatalog
@property (copy) void (^during)(void);
@property (strong) MMClutterItem *gives;
@end
@implementation MMSwapCatalog
- (MMClutterItem *)inspect:(MMClutterItem *)item { if (self.during) self.during(); return self.gives; }
- (NSString *)whyNot:(NSString *)path kind:(MMClutterKind *)kind { return nil; }
@end

/// The real path of leaf in the folder asked, with the two folders swapped at each point whose digit in plan is 1.
static NSString *PathWithPlan(NSString *tree, NSString *asked, NSString *leaf, const char *plan) {
    NSString *a = In(tree, @"h1"), *b = In(tree, @"h2"), *real = MMRemovalRealPath(tree);
    unsigned long long first = InodeAt(a);
    __block size_t n = 0;
    MMRemovalTestAtPoint = ^(const char *at) {
        if (strncmp(at, "path-", 5) != 0 || n >= strlen(plan)) return;
        if (plan[n++] == '1') Swap(a, b);
    };
    NSString *got = MMRemovalRealPath(In(In(tree, asked), leaf));
    MMRemovalTestAtPoint = nil;
    if (InodeAt(a) != first) Swap(a, b);
    // An answer that is nil already at the folder never comes to the pipe's last point. No point at all is no check.
    if (n < 2) return [NSString stringWithFormat:@"only %zu points", n];
    return got ? [got substringFromIndex:real.length + 1] : @"nil";
}

static int SwapChild(NSString *which, NSString *tree) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *h1 = In(tree, @"h1"), *h2 = In(tree, @"h2"), *a = In(h1, @"a.txt"), *b = In(h2, @"a.txt");
    [fm createDirectoryAtPath:tree withIntermediateDirectories:YES attributes:nil error:nil];
    if ([which isEqualToString:@"swap-asked"]) {
        for (int act = SwapDelete; act <= SwapTrash; act++) {
            TwoFolders(tree);
            NSString *said = AskThenAct(tree, a, act, ^{ Swap(h1, h2); }, NULL);
            Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
            TwoFolders(tree);
            said = AskThenAct(tree, a, act, ^{ Swap(a, b); }, NULL);
            Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
            TwoFolders(tree);
            said = AskThenAct(tree, b, act, ^{ Swap(h1, h2); }, NULL);
            Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
        }
        // Swapped and swapped back, the asked item lies where it was asked, and only it goes.
        TwoFolders(tree);
        NSString *said = AskThenAct(tree, a, SwapDelete, ^{ Swap(h1, h2); Swap(h1, h2); }, NULL);
        Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
    } else if ([which isEqualToString:@"swap-late"]) {
        // The direct delete, swapped once every look by path has passed.
        __block NSString *said = nil;
        TwoFolders(tree);
        SwapAfterWall(^{ Swap(a, b); }, ^{ said = AskThenAct(tree, a, SwapDelete, nil, NULL); });
        Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
        // The delete of what a Wrap Up staged: a file, then a whole folder.
        for (NSString *item in @[a, h1]) {
            TwoFolders(tree);
            NSString *other = [item isEqualToString:a] ? b : h2;
            MMUndoRecord *parent = Unfinished(@"swaps: finish", tree, nil), *part = StageMany(parent, @"swaps: finish, part", @[item], YES);
            NSString *to = StagedTo(part), *file = [item isEqualToString:a] ? to : In(to, @"a.txt");
            SwapAfterWall(^{ Swap(to, other); }, ^{ (void)MMRemovalFinishStaged(@[part]); });
            NSDictionary *left = MMRecordList([MMUndo.shared record:part.rid].payload, @"staged").firstObject;
            Said([NSString stringWithFormat:@"%@ %@ %@", Read(file), Read(b), Or(MMRecordString(left, @"why"))]);
            Swap(to, other);
            (void)MMRemovalPutBack(@[[MMUndo.shared record:part.rid]]);
            [MMUndo.shared finish:parent ok:NO freed:0 error:@"test"];
        }
        // The Trash emptied of what MinMacs put there: a file, then a whole folder.
        for (NSString *inside in @[@"", @"/a.txt"]) {
            NSString *mine = [MMTrashFolder() stringByAppendingPathComponent:@"swap-mine"], *theirs = [MMTrashFolder() stringByAppendingPathComponent:@"swap-theirs"];
            [fm removeItemAtPath:mine error:nil];
            [fm removeItemAtPath:theirs error:nil];
            Write([mine stringByAppendingString:inside], @"A");
            Write([theirs stringByAppendingString:inside], @"B");
            NSDictionary *identity = MMFileIdentity(mine);
            NSString *aside = [MMTrashFolder() stringByAppendingPathComponent:[NSString stringWithFormat:@".minmacs-purge-swap-%@", identity[@"ino"]]];
            __block NSString *why = nil;
            SwapAfterSize(^{ Swap(aside, theirs); }, ^{ why = MMRemovalPurgeTrashed(mine, identity, @"swap", 0, NO, NULL, NULL); });
            Said([NSString stringWithFormat:@"%@ %@ %@", Read([theirs stringByAppendingString:inside]), Read([aside stringByAppendingString:inside]), Or(why)]);
            for (NSString *p in @[mine, theirs, aside]) [fm removeItemAtPath:p error:nil];
        }
    } else if ([which isEqualToString:@"swap-twin"]) {
        // One file with a name in each folder has one id, so only the folder tells which name was asked for. Then two
        // copies that say the same, which only the id tells apart.
        for (NSNumber *linked in @[@YES, @NO]) for (int act = SwapDelete; act <= SwapTrash; act++) {
            TwoFolders(tree);
            NSString *one = In(h1, @"twin"), *two = In(h2, @"twin");
            Write(one, @"SAME");
            if (linked.boolValue) (void)link(one.fileSystemRepresentation, two.fileSystemRepresentation);
            else Write(two, @"SAME");
            unsigned long long asked = InodeAt(one), other = InodeAt(two);
            NSString *said = AskThenAct(tree, one, act, ^{ Swap(h1, h2); }, NULL);
            Said([NSString stringWithFormat:@"%@ %@ %@", YN(InodeAt(two) == asked && asked), YN(InodeAt(one) == other && other), said]);
        }
    } else if ([which isEqualToString:@"swap-link"]) {
        // The asked file gives way to a link to another file, and the asked folder to a link to another folder.
        TwoFolders(tree);
        NSString *said = AskThenAct(tree, a, SwapDelete, ^{
            (void)rename(a.fileSystemRepresentation, In(h1, @"was").fileSystemRepresentation);
            (void)symlink(b.fileSystemRepresentation, a.fileSystemRepresentation);
        }, NULL);
        Said([NSString stringWithFormat:@"%@ %@ %@ %@", YN(Exists(a)), Read(In(h1, @"was")), Read(b), said]);
        for (int act = SwapDelete; act <= SwapTrash; act++) {
            TwoFolders(tree);
            said = AskThenAct(tree, a, act, ^{
                (void)rename(h1.fileSystemRepresentation, In(tree, @"h3").fileSystemRepresentation);
                (void)symlink(h2.fileSystemRepresentation, h1.fileSystemRepresentation);
            }, NULL);
            Said([NSString stringWithFormat:@"%@ %@ %@", Read(In(tree, @"h3/a.txt")), Read(b), said]);
        }
        // A link above the item that stays as it is leads to the asked item, and only that goes.
        TwoFolders(tree);
        (void)symlink(h1.fileSystemRepresentation, In(tree, @"h3").fileSystemRepresentation);
        said = AskThenAct(tree, In(tree, @"h3/a.txt"), SwapDelete, nil, NULL);
        Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
    } else if ([which isEqualToString:@"swap-gone"]) {
        // The folder disappears: after the item was asked for, and once every look by path has passed.
        NSString *h3 = In(tree, @"h3");
        for (int act = SwapDelete; act <= SwapTrash; act++) {
            TwoFolders(tree);
            NSString *said = AskThenAct(tree, a, act, ^{ (void)rename(h1.fileSystemRepresentation, h3.fileSystemRepresentation); }, NULL);
            Said([NSString stringWithFormat:@"%@ %@ %@", Read(In(h3, @"a.txt")), Read(b), said]);
        }
        __block NSString *said = nil;
        __block MMUndoRecord *r = nil;
        TwoFolders(tree);
        SwapAfterWall(^{ (void)rename(h1.fileSystemRepresentation, h3.fileSystemRepresentation); }, ^{
            MMUndoRecord *got = nil;
            said = AskThenAct(tree, a, SwapDelete, nil, &got);
            r = got;
        });
        Said([NSString stringWithFormat:@"%@ %@ %@ %lu", Read(In(h3, @"a.txt")), Read(b), said, (unsigned long)MMRecordList(r.payload, @"deleted").count]);
    } else if ([which isEqualToString:@"swap-scan"]) {
        // The action reads its item again right before it acts, and the files swap names while it reads.
        NSString *rows = In(tree, @"rows");
        Write(In(rows, @"swap-row.json"), @"{\"id\": \"swap-row\", \"title\": \"Swap\", \"group\": \"x\", \"class\": \"cache\", \"paths\": [\"~/.swap/x\"], \"every\": 600}");
        for (int k = 0; k < 2; k++) {
            TwoFolders(tree);
            MMSwapCatalog *catalog = [[MMSwapCatalog alloc] initWithRowDirectories:@[rows]];
            MMClutterItem *item = [MMClutterItem new];
            [item setValue:[catalog kind:@"swap-row"] forKey:@"kind"];
            [item setValue:a forKey:@"path"];
            [item setValue:@[a] forKey:@"members"];
            [item setValue:@(MMClutterFree) forKey:@"state"];
            catalog.gives = item;
            if (k == 0) catalog.during = ^{ Swap(a, b); };
            MMClutterAction *action = [MMClutterAction actionFor:[MMFinding new] item:item catalog:catalog];
            MMUndoRecord *r = Begin(@"trash", @"swaps: a scan");
            NSString *why = nil;
            BOOL ok = item.kind && [action perform:r error:&why];
            Said([NSString stringWithFormat:@"%@ %@|%@", TwoSay(tree), YN(ok), Or(why)]);
            [MMUndo.shared finish:r ok:ok freed:0 error:ok ? nil : @"test"];
        }
    } else if ([which isEqualToString:@"swap-path"]) {
        for (NSString *h in @[@"h1", @"h2"]) {
            Write(In(In(tree, h), @"a.txt"), h);
            Write(In(In(tree, h), @"deep/a.txt"), h);
            MakePipe(In(In(tree, h), @"a.pipe"));
        }
        // The points of a file: it is open, it was named, its folder is open, that was named. Of a pipe, never opened:
        // its folder is open, that was named, it is open again.
        Said([NSString stringWithFormat:@"%@ %@", PathWithPlan(tree, @"h1", @"a.txt", "0000"), PathWithPlan(tree, @"h1", @"a.pipe", "000")]);
        Said([NSString stringWithFormat:@"%@ %@", PathWithPlan(tree, @"h1", @"a.txt", "1110"), PathWithPlan(tree, @"h2", @"a.txt", "1110")]);
        Said([NSString stringWithFormat:@"%@ %@", PathWithPlan(tree, @"h1", @"a.txt", "1011"), PathWithPlan(tree, @"h2", @"a.txt", "1011")]);
        Said([NSString stringWithFormat:@"%@ %@", PathWithPlan(tree, @"h1", @"a.pipe", "111"), PathWithPlan(tree, @"h1", @"a.pipe", "101")]);
        Said([NSString stringWithFormat:@"%@ %@", PathWithPlan(tree, @"h1", @"deep/a.txt", "1110"), PathWithPlan(tree, @"h1", @"deep/a.txt", "1011")]);
    } else if ([which isEqualToString:@"swap-wall"]) {
        // MinMacs's own folder is renamed while its real path is read, and back. With no answer for it the wall could not
        // tell what holds it. The home folder is read first, with one point for it and one for its folder.
        TwoFolders(tree);
        NSString *real = MMRemovalRealPath(a), *own = MMSupportDir(), *aside = [own stringByAppendingString:@".aside"];
        Said(MMRemovalWallWhyNot(real, @[real], [MMRemovalPlaces placesFor:real]) ?: @"may go");
        __block int opened = 0, renamed = 0;
        MMRemovalTestAtPoint = ^(const char *at) {
            if (!strcmp(at, "path-opened") && ++opened == 3) renamed += rename(own.fileSystemRepresentation, aside.fileSystemRepresentation) == 0;
            else if (!strcmp(at, "path-named") && renamed == 1) renamed += rename(aside.fileSystemRepresentation, own.fileSystemRepresentation) == 0;
        };
        MMRemovalPlaces *places = [MMRemovalPlaces placesFor:real];
        MMRemovalTestAtPoint = nil;
        if (renamed == 1) (void)rename(aside.fileSystemRepresentation, own.fileSystemRepresentation);
        Said([NSString stringWithFormat:@"%d %@ %@", renamed, YN(places.support != nil), MMRemovalWallWhyNot(real, @[real], places) ?: @"may go"]);
    } else if ([which isEqualToString:@"swap-window"]) {
        // The window that is left, between the last look and the call that takes a name.
        __block NSString *said = nil;
        __block MMUndoRecord *r = nil;
        void (^act)(SwapAct) = ^(SwapAct how) { MMUndoRecord *got = nil; said = AskThenAct(tree, a, how, nil, &got); r = got; };
        TwoFolders(tree);
        SwapAt("stage-move", ^{ Swap(a, b); }, ^{ act(SwapStage); });
        Said([NSString stringWithFormat:@"%@ %@ %lu", TwoSay(tree), said, (unsigned long)MMRecordList(r.payload, @"staged").count]);
        // The move to the staging folder is relative to the held folder, so a swap of folders cannot turn it.
        TwoFolders(tree);
        SwapAt("stage-move", ^{ Swap(h1, h2); }, ^{ act(SwapStage); });
        Said([NSString stringWithFormat:@"%@ %@ %@", TwoSay(tree), said, Read(StagedTo(r))]);
        Swap(h1, h2);
        (void)MMRemovalPutBack(@[[MMUndo.shared record:r.rid]]);
        for (NSArray<NSString *> *pair in @[@[a, b], @[h1, h2]]) {
            TwoFolders(tree);
            SwapAt("trash-move", ^{ Swap(pair[0], pair[1]); }, ^{ act(SwapTrash); });
            Said([NSString stringWithFormat:@"%@ %@ %lu", TwoSay(tree), said, (unsigned long)MMRecordList(r.payload, @"trashed").count]);
        }
        // Something comes to the old name before the other file can go back: nothing is written over, and the words say
        // where that file waits. In the Trash, then in the staging folder.
        for (int how = SwapTrash; how >= SwapStage; how--) {
            TwoFolders(tree);
            const char *move = how == SwapTrash ? "trash-move" : "stage-move";
            MMRemovalTestAtPoint = ^(const char *at) {
                if (!strcmp(at, move)) Swap(a, b);
                if (!strcmp(at, "put-back")) Write(a, @"NEW");
            };
            act(how);
            MMRemovalTestAtPoint = nil;
            NSString *folder = how == SwapTrash ? MMTrashFolder() : [StagedRoot() stringByAppendingPathComponent:r.parentRid], *at = @"nowhere";
            for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil])
                if ([Read(In(folder, name)) isEqualToString:@"B"]) at = In(folder, name);
            Said([NSString stringWithFormat:@"%@ %@ %@ %@", TwoSay(tree), [said substringToIndex:2], YN([said containsString:at]), YN([said containsString:@"File exists"])]);
            [fm removeItemAtPath:how == SwapTrash ? at : folder error:nil];
        }
        // Another item that takes the name right before the delete stays, a file and a folder.
        TwoFolders(tree);
        SwapAt("delete-now", ^{ Swap(a, b); }, ^{ act(SwapDelete); });
        Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
        TwoFolders(tree);
        SwapAt("delete-now", ^{ Swap(h1, h2); }, ^{ said = AskThenAct(tree, h1, SwapDelete, nil, NULL); });
        Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
        // A folder is emptied through its own descriptor: the other one, swapped in once it is open, keeps all it holds.
        TwoFolders(tree);
        SwapAt("delete-tree", ^{ Swap(h1, h2); }, ^{ said = AskThenAct(tree, h1, SwapDelete, nil, NULL); });
        Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
        // What is left, not what is wanted: a file that takes the name between the look at it and the one call after.
        TwoFolders(tree);
        SwapAt("delete-name", ^{ Swap(a, b); }, ^{ act(SwapDelete); });
        Said([NSString stringWithFormat:@"%@ %@", TwoSay(tree), said]);
        // macOS may refuse a look in the Trash. That alone does not make a right move wrong: the record names the item, so
        // an Undo can bring it back. When another one went, the words still say so and where it waits.
        for (int wrong = 0; wrong < 2; wrong++) {
            TwoFolders(tree);
            MMRemovalTestAtPoint = ^(const char *at) {
                if (wrong && !strcmp(at, "trash-move")) Swap(a, b);
                if (!strcmp(at, "trash-moved")) (void)chmod(MMTrashFolder().fileSystemRepresentation, 0);
                if (!strcmp(at, "after-move")) (void)chmod(MMTrashFolder().fileSystemRepresentation, 0700);
            };
            act(SwapTrash);
            MMRemovalTestAtPoint = nil;
            (void)chmod(MMTrashFolder().fileSystemRepresentation, 0700);
            Said([NSString stringWithFormat:@"%@ %@ %lu %@", TwoSay(tree), [said componentsSeparatedByString:@"|"][0], (unsigned long)MMRecordList(r.payload, @"trashed").count,
                  YN([said containsString:@"it waits in the Trash at"])]);
            for (NSString *name in [fm contentsOfDirectoryAtPath:MMTrashFolder() error:nil])
                if ([Read(In(MMTrashFolder(), name)) isEqualToString:wrong ? @"B" : @"A"]) [fm removeItemAtPath:In(MMTrashFolder(), name) error:nil];
        }
        // One file with a name in each folder: the name that went is the other folder's, though its id is the asked one.
        TwoFolders(tree);
        NSString *one = In(h1, @"twin"), *two = In(h2, @"twin");
        Write(one, @"SAME");
        (void)link(one.fileSystemRepresentation, two.fileSystemRepresentation);
        SwapAt("trash-move", ^{ Swap(h1, h2); }, ^{ said = AskThenAct(tree, one, SwapTrash, nil, NULL); });
        Said([NSString stringWithFormat:@"%@ %@ %@", YN(Exists(one)), YN(Exists(two)), said]);
        // Two members of a family, the first one's name taken by another file right before its rename.
        TwoFolders(tree);
        NSString *m1 = In(h1, @"m1"), *m2 = In(h1, @"m2");
        Write(m1, @"M1");
        Write(m2, @"M2");
        MMUndoRecord *family = Begin(@"trash", @"swaps: a family");
        MMRemovalDecision *keep = MMRemovalDecide(MMRemovalClutter, nil, nil);
        MMRemovalNote(family, keep, nil);
        MMRemovalAsk(family, @[In(h1, @"swap family")]);
        NSMutableArray<NSString *> *refused = [NSMutableArray new];
        __block NSInteger went = 0;
        SwapAt("member-move", ^{ Swap(m1, b); }, ^{ went = MMRemovalApplyHeld(@[m1, m2], nil, @"swap family", keep, family, refused, NULL); });
        Said([NSString stringWithFormat:@"%ld %@ %@ %@ %@", (long)went, Read(m1), Read(b), YN(Exists(m2)), [refused componentsJoinedByString:@","]]);
        MMRemovalDone(family, nil);
        family = Done(family);
        Said([NSString stringWithFormat:@"%@ %@", Or([MMUndo.shared restore:family.rid]), Read(m2)]);
    } else return 2;
    return 0;
}

static void SwapCases(void) {
    NSMutableArray *asked = [NSMutableArray new], *twins = [NSMutableArray new];
    NSString *no = [@"no|" stringByAppendingString:kStays];
    for (NSString *how in @[@"the delete at once", @"the move to the staging folder", @"the move to the Trash"]) {
        [asked addObject:@[[@"swap: two folders swapped names after one's file was asked for: both files stay, " stringByAppendingString:how], [@"B A " stringByAppendingString:no]]];
        [asked addObject:@[[@"swap: two files swapped names: both stay, " stringByAppendingString:how], [@"B A " stringByAppendingString:no]]];
        [asked addObject:@[[@"swap: the same from the other side: both files stay, " stringByAppendingString:how], [@"B A " stringByAppendingString:no]]];
    }
    [asked addObject:@[@"swap: swapped and swapped back, the asked file goes and the other stays", @"(none) B yes|nil"]];
    PipeCase(@"swap-asked", asked);
    PipeCase(@"swap-late", @[
        @[@"swap, late: a file that takes the name once the wall has passed is not deleted", [@"B A " stringByAppendingString:no]],
        @[@"swap, late: nor one that takes a staged file's place, and the record says why it waits", @"B A it is not the file that was staged"],
        @[@"swap, late: nor a folder that takes a staged folder's place, with nothing in it touched", @"B A it is not the file that was staged"],
        @[@"swap, late: emptying the Trash never deletes a file that takes the aside name before the delete", [@"A B it could not be deleted: " stringByAppendingString:kStays]],
        @[@"swap, late: nor a folder, with nothing in it touched", [@"A B it could not be deleted: " stringByAppendingString:kStays]]]);
    for (NSString *kind in @[@"one file with a name in both folders", @"two copies that say the same"])
        for (NSString *how in @[@"the delete at once", @"the move to the staging folder", @"the move to the Trash"])
            [twins addObject:@[[NSString stringWithFormat:@"swap, twins: %@, the folders swapped: both names stay, %@", kind, how], [@"yes yes " stringByAppendingString:no]]];
    PipeCase(@"swap-twin", twins);
    PipeCase(@"swap-link", @[
        @[@"swap, links: a link that took the file's name stays, and so does what it points at", [@"yes A B " stringByAppendingString:no]],
        @[@"swap, links: a link that took the folder's name never leads the delete to the other folder's file", [@"A B " stringByAppendingString:no]],
        @[@"swap, links: nor the move to the staging folder", [@"A B " stringByAppendingString:no]],
        @[@"swap, links: nor the move to the Trash", [@"A B " stringByAppendingString:no]],
        @[@"swap, links: through a link that was there when it was asked, only the asked file goes", @"(none) B yes|nil"]]);
    PipeCase(@"swap-gone", @[
        @[@"swap, gone: the folder disappeared, and the delete at once touches nothing and says so", @"A B no|it is gone"],
        @[@"swap, gone: nor does the move to the staging folder", @"A B no|it is gone"],
        @[@"swap, gone: nor the move to the Trash", @"A B no|it is gone"],
        @[@"swap, gone: it disappears once the wall has passed: nothing is touched, and the record lists no delete", @"A B no|it is gone 0"]]);
    PipeCase(@"swap-scan", @[
        @[@"swap, scan: a file that takes the name while the item is read never goes to the Trash", [@"B A no|a.txt: " stringByAppendingString:kStays]],
        @[@"swap, scan: with nothing swapped the item goes, and the other file stays", @"(none) B yes|nil"]]);
    PipeCase(@"swap-path", @[
        @[@"swap, path: with no swap, a file and a pipe are named where they were asked", @"h1/a.txt h1/a.pipe"],
        @[@"swap, path: swapped at each step but the last, from either side, the answer is nil, issue #98", @"nil nil"],
        @[@"swap, path: swapped around the folder's own look, from either side, the answer is nil, issue #98", @"nil nil"],
        @[@"swap, path: the same for a pipe, both ways, issue #98", @"nil nil"],
        @[@"swap, path: the same one folder further down, both ways, issue #98", @"nil nil"]]);
    PipeCase(@"swap-wall", @[
        @[@"swap, wall: with MinMacs's own folder read, the file may go", @"may go"],
        @[@"swap, wall: with no real path for MinMacs's own folder, nothing may go", @"2 no cannot verify where it lies"]]);
    PipeCase(@"swap-window", @[
        @[@"swap, window: a file moved to the staging folder in the asked one's place goes back, and nothing is staged", [NSString stringWithFormat:@"B A yes|%@ 0", kStays]],
        @[@"swap, window: folders swapped there cannot turn the move: the asked file is staged, the other stays", @"B (none) yes|nil A"],
        @[@"swap, window: a file moved to the Trash in the asked one's place goes back, and the record lists none", @"B A no|it changed since MinMacs looked 0"],
        @[@"swap, window: the same when the folders swapped", @"B A no|it changed since MinMacs looked 0"],
        @[@"swap, window: with something new at its name it is never written over: the other file waits in the Trash, and the words say where", @"NEW A no yes yes"],
        @[@"swap, window: the same in the staging folder", @"NEW A no yes yes"],
        @[@"swap, window: a file that takes the name right before the delete stays", [@"B A " stringByAppendingString:no]],
        @[@"swap, window: and so does a folder, with all it holds", [@"B A " stringByAppendingString:no]],
        @[@"swap, window: a folder swapped in while the asked one is emptied keeps all it holds", [@"B (none) " stringByAppendingString:no]],
        @[@"swap, window, still open: a file that takes the name between the look at it and the delete goes, and MinMacs says so", @"(none) A no|it is still there after the delete, so another item that took its name in that moment may have been deleted"],
        @[@"swap, window: a look in the Trash that macOS refuses does not make a right move wrong, and the record names the item", @"(none) B yes 1 no"],
        @[@"swap, window: when another file went and the look is refused, the words say so and where it waits", @"(none) A no 0 yes"],
        @[@"swap, window: the other folder's name of one and the same file goes back too", @"yes yes no|it changed since MinMacs looked"],
        @[@"swap, window: a family member whose name was taken goes back, is named, and the next one still goes", @"1 B M1 no m1: it changed since MinMacs looked"],
        @[@"swap, window: and an Undo of that family brings back what went", @"nil M2"]]);
}
