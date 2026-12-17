// Included by trashlinks.m. Issue #98: a nil real path means the item is gone, or that its folder could not be listed
// or searched. Only a look the disk answers with "no such entry" may say "gone". An item in a folder that cannot be
// searched, mode 0600, may well be there, so it is refused as unverified and stays. Every file is a fixture under
// <dir>, inside $MINMACS_HOME.

static void Unsearchable(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *tree = Path(@"unsearchable/Wt"), *locked = [tree stringByAppendingPathComponent:@"locked"];
    NSString *item = [locked stringByAppendingPathComponent:@"cache"];
    Write(item, @"KEEP=1");
    MMRemovalDecision *del = MMRemovalTestDeleteDecision(MMRemovalClutter);

    // A delete at once: the folder above it cannot be searched, so lstat fails with EACCES, not ENOENT.
    chmod(locked.fileSystemRepresentation, 0600);
    struct stat st;
    int looked = lstat(item.fileSystemRepresentation, &st), e0 = looked == 0 ? 0 : errno;
    MMUndoRecord *r = Begin(@"trash", @"unsearchable: a delete at once");
    MMRemovalAsk(r, @[item]);
    NSError *e = nil;
    BOOL ok = MMRemovalApply(item, del, r, &e);
    chmod(locked.fileSystemRepresentation, 0700);
    T(@"unsearchable: a file in a folder that cannot be searched is refused as unverified, never called gone, and stays",
      @"EACCES no MinMacs never deletes it: cannot verify where it lies: its folder could not be read KEEP=1",
      [NSString stringWithFormat:@"%@ %@ %@ %@", e0 == EACCES ? @"EACCES" : [NSString stringWithFormat:@"errno %d", e0], YN(ok),
       e.localizedDescription ?: @"no error", Read(item)]);
    T(@"unsearchable: the refusal left no deleted entry", @"0", @([[MMUndo.shared record:r.rid].payload[@"deleted"] count]).stringValue);
    (void)Done(r);

    // Gone for sure: a name above it is a plain file, ENOTDIR, so nothing can be at the path.
    NSString *plain = Path(@"unsearchable/plain"), *under = [plain stringByAppendingPathComponent:@"cache"];
    Write(plain, @"PLAIN=1");
    r = Begin(@"trash", @"unsearchable: under a plain file");
    MMRemovalAsk(r, @[under]);
    e = nil;
    ok = MMRemovalApply(under, del, r, &e);
    T(@"unsearchable: a path under a plain file is gone", @"no it is gone", [NSString stringWithFormat:@"%@ %@", YN(ok), e.localizedDescription ?: @"no error"]);
    (void)Done(r);

    // A staged item whose staging folder cannot be searched: it waits there, so it is not called gone from it.
    NSString *env = [tree stringByAppendingPathComponent:@".env"];
    Write(env, @"API=1");
    MMUndoRecord *wrapUp = Unfinished(@"unsearchable: staged", tree, nil);
    MMUndoRecord *part = StageMany(wrapUp, @"unsearchable: staged, its folder unsearchable", @[env], YES);
    NSString *to = StagedTo(part), *folder = MMRecordString(part.payload, @"stagedIn");
    chmod(folder.fileSystemRepresentation, 0600);
    NSString *why = to ? MMRemovalStagedItemWhyNot(part, to) : @"not staged";
    chmod(folder.fileSystemRepresentation, 0700);
    T(@"unsearchable: a staged file in a staging folder that cannot be searched is not called gone from it, and still waits there",
      @"cannot verify where it lies: its folder could not be read API=1", [NSString stringWithFormat:@"%@ %@", Or(why), to ? Read(to) : @"(none)"]);
    T(@"unsearchable: once the folder can be searched again, the file goes back to its old path", @"nil API=1",
      [NSString stringWithFormat:@"%@ %@", Or(MMRemovalPutBack(@[part])), Read(env)]);
    [MMUndo.shared finish:wrapUp ok:NO freed:0 error:@"test"];
    [fm removeItemAtPath:Path(@"unsearchable") error:nil];
}
