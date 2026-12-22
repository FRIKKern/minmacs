// Included by pipes.m. MinMacs's own delete, RemoveAt in MMRemovalApply.m, beside the one it took the place of,
// -[NSFileManager removeItemAtPath:error:]. Each case makes the same thing twice, has the system delete one and MinMacs
// the other, and says of both whether it went and what is left:
//
//   <system: yes or no> <what is left>|<MinMacs: yes or no> <what is left>|<MinMacs's words, or nil>
//
// So a line shows what the system does, and where MinMacs does another thing. Every file is a fixture under <dir>,
// inside $MINMACS_HOME, and the one volume is a disk image made and mounted there.
#import <sys/resource.h>
#import <sys/xattr.h>

static int Tool(NSString *path, NSArray<NSString *> *args) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:path];
    t.arguments = args;
    t.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    t.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![t launchAndReturnError:nil]) return -1;
    [t waitUntilExit];
    return t.terminationStatus;
}
/// Lets go of every flag, ACL and mode a case set below path, so it can be removed.
static void Unlock(NSString *path) {
    (void)Tool(@"/usr/bin/chflags", @[@"-R", @"nouchg", path]);
    (void)Tool(@"/bin/chmod", @[@"-R", @"-N", path]);
    (void)Tool(@"/bin/chmod", @[@"-R", @"u+rwx", path]);
}

/// Makes what make makes, in a folder of its own, for the system and for MinMacs, and deletes "it" there with each.
/// left says what is left in that folder. *partial, when given, gets whether MinMacs's record says it went in part.
static NSString *Twice(NSString *tree, void (^make)(NSString *in), NSString *(^left)(NSString *in), BOOL *partial) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *said = [NSMutableArray new];
    NSString *words = nil;
    for (NSString *who in @[@"system", @"minmacs"]) {
        NSString *in = In(tree, who), *it = In(in, @"it");
        [fm createDirectoryAtPath:in withIntermediateDirectories:YES attributes:nil error:nil];
        make(in);
        BOOL ok;
        if ([who isEqualToString:@"system"]) ok = [fm removeItemAtPath:it error:nil];
        else {
            MMUndoRecord *r = nil;
            NSArray<NSString *> *got = [AskThenAct(tree, it, SwapDelete, nil, &r) componentsSeparatedByString:@"|"];
            ok = [got[0] isEqualToString:@"yes"];
            words = got[1];
            if (partial) *partial = MMRecordFlag(MMRecordList(r.payload, @"deleted").firstObject, @"partial");
        }
        [said addObject:[NSString stringWithFormat:@"%@ %@", YN(ok), left(in)]];
        Unlock(in);
        [fm removeItemAtPath:in error:nil];
    }
    return [NSString stringWithFormat:@"%@|%@", [said componentsJoinedByString:@"|"], words];
}

static int RemoveAtChild(NSString *which, NSString *tree) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:tree withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *(^there)(NSString *) = ^(NSString *in) { return YN(Exists(In(in, @"it"))); };
    NSString *(^withOther)(NSString *) = ^(NSString *in) { return [NSString stringWithFormat:@"%@ %@", YN(Exists(In(in, @"it"))), Read(In(in, @"other/x"))]; };
    if ([which isEqualToString:@"removeat-kinds"]) {
        Said(Twice(tree, ^(NSString *in) {
            for (int i = 0; i < 400; i++) Write(In(in, [NSString stringWithFormat:@"it/%@f%d", i % 9 ? @"" : @"deep/er/", i]), @"x");
            Write(In(in, @"it/.hidden"), @"x");
            [fm createDirectoryAtPath:In(in, @"it/empty") withIntermediateDirectories:YES attributes:nil error:nil];
            MakePipe(In(in, @"it/pipe"));
        }, there, NULL));
        // A link to a file, to a folder and to nothing: the link goes, never what it points at.
        for (NSString *to in @[@"other/x", @"other", @"nothing"])
            Said(Twice(tree, ^(NSString *in) {
                Write(In(in, @"other/x"), @"X");
                [fm createSymbolicLinkAtPath:In(in, @"it") withDestinationPath:to error:nil];
            }, withOther, NULL));
        Said(Twice(tree, ^(NSString *in) {
            Write(In(in, @"other/x"), @"X");
            Write(In(in, @"it/y"), @"Y");
            [fm createSymbolicLinkAtPath:In(in, @"it/file") withDestinationPath:@"../other/x" error:nil];
            [fm createSymbolicLinkAtPath:In(in, @"it/folder") withDestinationPath:@"../other" error:nil];
            (void)link(In(in, @"other/x").fileSystemRepresentation, In(in, @"it/second-name").fileSystemRepresentation);
        }, withOther, NULL));
    } else if ([which isEqualToString:@"removeat-refused"]) {
        // Locked, uchg: a file, a file in a folder, and a folder.
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it"), @"x"); (void)lchflags(In(in, @"it").fileSystemRepresentation, UF_IMMUTABLE); }, there, NULL));
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it/x"), @"x"); (void)lchflags(In(in, @"it/x").fileSystemRepresentation, UF_IMMUTABLE); },
                   ^(NSString *in) { return Read(In(in, @"it/x")); }, NULL));
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it/x"), @"x"); (void)lchflags(In(in, @"it").fileSystemRepresentation, UF_IMMUTABLE); },
                   ^(NSString *in) { return Read(In(in, @"it/x")); }, NULL));
        // No permission: a folder that cannot be written, one that cannot be read, and an empty one that cannot be read.
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it/sub/x"), @"x"); chmod(In(in, @"it/sub").fileSystemRepresentation, 0500); },
                   ^(NSString *in) { return Read(In(in, @"it/sub/x")); }, NULL));
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it/sub/x"), @"x"); chmod(In(in, @"it/sub").fileSystemRepresentation, 0); },
                   ^(NSString *in) { chmod(In(in, @"it/sub").fileSystemRepresentation, 0700); return Read(In(in, @"it/sub/x")); }, NULL));
        Said(Twice(tree, ^(NSString *in) {
            [fm createDirectoryAtPath:In(in, @"it/sub") withIntermediateDirectories:YES attributes:nil error:nil];
            chmod(In(in, @"it/sub").fileSystemRepresentation, 0);
        }, ^(NSString *in) { return YN(Exists(In(in, @"it/sub"))); }, NULL));
        // A file that cannot be read, in a folder that can be written, goes: a delete asks the folder.
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it/x"), @"x"); chmod(In(in, @"it/x").fileSystemRepresentation, 0); }, there, NULL));
        // Stopped halfway: what cannot go stays with its folders, and the record says it went in part.
        BOOL partial = NO;
        NSString *said = Twice(tree, ^(NSString *in) {
            for (int i = 0; i < 5; i++) Write(In(in, [NSString stringWithFormat:@"it/f%d", i]), @"x");
            Write(In(in, @"it/sub/x"), @"x");
            chmod(In(in, @"it/sub").fileSystemRepresentation, 0500);
        }, ^(NSString *in) { return Read(In(in, @"it/sub/x")); }, &partial);
        Said([NSString stringWithFormat:@"%@|%@", said, YN(partial)]);
    } else if ([which isEqualToString:@"removeat-acl"]) {
        int (^deny)(NSString *, NSString *) = ^(NSString *what, NSString *path) { return Tool(@"/bin/chmod", @[@"+a", [@"everyone deny " stringByAppendingString:what], path]); };
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it"), @"x"); (void)deny(@"delete", In(in, @"it")); }, there, NULL));
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it/x"), @"x"); (void)deny(@"delete", In(in, @"it/x")); }, ^(NSString *in) { return Read(In(in, @"it/x")); }, NULL));
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it/x"), @"x"); (void)deny(@"delete_child", In(in, @"it")); }, ^(NSString *in) { return Read(In(in, @"it/x")); }, NULL));
        Said(Twice(tree, ^(NSString *in) { Write(In(in, @"it/x"), @"x"); (void)deny(@"write", In(in, @"it/x")); }, there, NULL));
        // Extended attributes and a resource fork go with their file and folder.
        Said(Twice(tree, ^(NSString *in) {
            Write(In(in, @"it/x"), @"x");
            for (NSString *p in @[@"it", @"it/x"]) (void)setxattr(In(in, p).fileSystemRepresentation, "no.guerrilla.test", "v", 1, 0, XATTR_NOFOLLOW);
            (void)setxattr(In(in, @"it/x").fileSystemRepresentation, XATTR_RESOURCEFORK_NAME, "fork", 4, 0, XATTR_NOFOLLOW);
        }, there, NULL));
    } else if ([which isEqualToString:@"removeat-deep"]) {
        // 300 folders in each other, in a process that may hold 256 files open. MinMacs holds one for each level. The hard
        // limit is set too, for this process alone, so nothing it calls can raise the number again.
        struct rlimit few = {.rlim_cur = 256, .rlim_max = 256}, got = {0};
        (void)setrlimit(RLIMIT_NOFILE, &few);
        (void)getrlimit(RLIMIT_NOFILE, &got);
        NSString *deep = [@"it" stringByPaddingToLength:2 + 2 * 300 withString:@"/d" startingAtIndex:0];
        NSString *said = Twice(tree, ^(NSString *in) { [fm createDirectoryAtPath:In(in, deep) withIntermediateDirectories:YES attributes:nil error:nil]; }, there, NULL);
        Said([NSString stringWithFormat:@"%llu %@", (unsigned long long)got.rlim_cur, said]);
    } else if ([which isEqualToString:@"removeat-volume"]) {
        // Another volume mounted inside the folder, a disk image of this check's own. It is let go whatever happens.
        alarm(90);
        NSString *image = In(tree, @"other.dmg"), *hdiutil = @"/usr/bin/hdiutil";
        int made = Tool(hdiutil, @[@"create", @"-size", @"4m", @"-fs", @"HFS+", @"-volname", @"MMOther", @"-quiet", image]);
        __block int mounts = 0;
        NSString *said = Twice(tree, ^(NSString *in) {
            NSString *at = In(in, @"it/vol");
            [fm createDirectoryAtPath:at withIntermediateDirectories:YES attributes:nil error:nil];
            if (Tool(hdiutil, @[@"attach", @"-nobrowse", @"-noverify", @"-noautofsck", @"-mountpoint", at, image]) == 0) mounts++;
            Write(In(at, @"x"), @"OTHER");
        }, ^(NSString *in) {
            NSString *at = In(in, @"it/vol"), *x = Read(In(at, @"x"));
            if (Tool(hdiutil, @[@"detach", at]) != 0) (void)Tool(hdiutil, @[@"detach", @"-force", at]);
            return x;
        }, NULL);
        Said([NSString stringWithFormat:@"%@ %d %@", YN(made == 0), mounts, said]);
    } else return 2;
    return 0;
}

static void RemoveAtCases(void) {
    PipeCase(@"removeat-kinds", @[
        @[@"delete, beside the system's: a folder with 400 files, a hidden one, an empty folder and a pipe goes", @"yes no|yes no|nil"],
        @[@"delete, beside the system's: a link to a file goes, and the file stays", @"yes no X|yes no X|nil"],
        @[@"delete, beside the system's: a link to a folder goes, and the folder and what it holds stay", @"yes no X|yes no X|nil"],
        @[@"delete, beside the system's: a link to nothing goes", @"yes no X|yes no X|nil"],
        @[@"delete, beside the system's: links and a second name inside a folder go, and what they lead to stays", @"yes no X|yes no X|nil"]]);
    PipeCase(@"removeat-refused", @[
        @[@"delete, beside the system's: a locked file stays", @"no yes|no yes|Operation not permitted"],
        @[@"delete, beside the system's: a locked file in a folder stays", @"no x|no x|Operation not permitted"],
        @[@"delete, beside the system's: a locked folder keeps what it holds", @"no x|no x|Operation not permitted"],
        @[@"delete, beside the system's: a file in a folder that cannot be written stays", @"no x|no x|Permission denied"],
        @[@"delete, beside the system's: a file in a folder that cannot be read stays", @"no x|no x|Permission denied"],
        @[@"delete, beside the system's: an empty folder that cannot be read stays", @"no yes|no yes|Permission denied"],
        @[@"delete, beside the system's: a file that cannot be read goes with its folder", @"yes no|yes no|nil"],
        @[@"delete, beside the system's: stopped halfway, what cannot go stays, and the record says it went in part", @"no x|no x|Permission denied|yes"]]);
    PipeCase(@"removeat-acl", @[
        @[@"delete, beside the system's: a file whose ACL denies its delete stays", @"no yes|no yes|Permission denied"],
        @[@"delete, beside the system's: the same inside a folder", @"no x|no x|Permission denied"],
        @[@"delete, beside the system's: a folder whose ACL denies the delete of what it holds keeps it", @"no x|no x|Permission denied"],
        @[@"delete, beside the system's: an ACL that denies only writing does not stop it", @"yes no|yes no|nil"],
        @[@"delete, beside the system's: extended attributes and a resource fork go with their file", @"yes no|yes no|nil"]]);
    PipeCase(@"removeat-deep", @[
        @[@"delete, unlike the system's: 300 folders in each other are more than a process with 256 open files can hold, so they stay", @"256 yes no|no yes|Too many open files"]]);
    PipeCase(@"removeat-volume", @[
        @[@"delete, beside the system's: a volume mounted inside the folder keeps what it holds", @"yes 2 no OTHER|no OTHER|Cross-device link"]]);
}
