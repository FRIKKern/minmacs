// Included by trashlinks.m. Issue #113, the lows still open after #124: what MinMacs says when a folder it relies on is
// refused, and where it looks for a volume's Trash. Each case goes red on the code before it:
//   - an Undo whose core/trashed is a link, or a file, says that folder is refused, not that the list does not name it;
//   - a Trash that is a link, or a file, is said to be one, never "neither ... nor in the Trash" nor a Full Disk
//     Access refusal, and a Trash, or a volume's .Trashes above it, is opened with no link followed, and what
//     lies in it is looked up from that open folder, never through a recorded path;
//   - the volume whose Trash an old path can lie in comes from its real path, never from how it is spelled.
// Every file is a fixture under <dir>, and the Trash is the test home's own, MMTrashFolder(): never the person's.

static void TrashRefused(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *base = Path(@"trashrefused"), *cache = [base stringByAppendingPathComponent:@"cache/r.bin"], *folder = cache.stringByDeletingLastPathComponent;
    [fm createDirectoryAtPath:base withIntermediateDirectories:YES attributes:nil error:nil];

    // L3. An honest record, and core/trashed made a link, then a file: the Undo names the folder and why, and the item
    // stays in the Trash. With the folder back the same Undo brings it.
    Write(cache, @"REFUSED=1");
    MMUndoRecord *honest = TrashAlone(@"trash, a refused list folder", folder);
    NSString *at = TrashedTo(honest), *dir = TrashListOf(honest.rid).stringByDeletingLastPathComponent;
    NSString *aside = [base stringByAppendingPathComponent:@"lists-aside"];
    [fm moveItemAtPath:dir toPath:aside error:nil];
    symlink(aside.fileSystemRepresentation, dir.fileSystemRepresentation);
    NSString *linked = [MMUndo.shared restore:honest.rid] ?: @"";
    [fm removeItemAtPath:dir error:nil];
    Write(dir, @"NOT A FOLDER");
    NSString *file = [MMUndo.shared restore:honest.rid] ?: @"";
    NSString *gone = YN(!Exists(cache)), *still = YN(Exists(at));
    [fm removeItemAtPath:dir error:nil];
    [fm moveItemAtPath:aside toPath:dir error:nil];
    NSString *word = @"MinMacs refuses the folder of its own list of what it sent to the Trash, ";
    T(@"trash refused, an Undo whose core/trashed is a link or a file: it says that folder is refused and why, never that the list does not name it, and the item stays",
      @"yes yes no | yes yes no | yes yes",
      [NSString stringWithFormat:@"%@ %@ %@ | %@ %@ %@ | %@ %@",
       Has(linked, [NSString stringWithFormat:@"%@%@, since it is a link", word, dir]), Has(linked, at), Has(linked, @"does not name it"),
       Has(file, [NSString stringWithFormat:@"%@%@, since it is not a folder", word, dir]), Has(file, at), Has(file, @"does not name it"), gone, still]);
    NSString *back = [MMUndo.shared restore:honest.rid];
    T(@"trash refused, and with the folder back the same Undo brings the item", @"nil REFUSED=1 no", [NSString stringWithFormat:@"%@ %@ %@", Or(back), Read(cache), YN(Exists(at))]);

    // Wording. A stop after the list's second write leaves the item in the Trash, named only there. The Trash is then
    // made a link to a folder that holds it, and after a second such stop a file: the words say which, and never that
    // MinMacs looked in a Trash and did not find it, nor that macOS refused the look. Each stop is its own Wrap Up,
    // since recovery settles a Wrap Up once.
    NSString *tree = [base stringByAppendingPathComponent:@"wt"], *env = [tree stringByAppendingPathComponent:@".env.refused"];
    NSString *trash = MMTrashFolder(), *real = [base stringByAppendingPathComponent:@"trash-aside"];
    setenv("MINMACS_STAGE_RECOVER_AFTER", "0", 1);
    (void)MMRemovalRecoverStaged();
    Write(env, @"REFUSED=2");
    NSString *(^stopped)(BOOL) = ^NSString *(BOOL asLink) {
        NSNumber *ino = MMFileIdentity(env)[@"ino"];
        NSString *wrap = [StopInTrash(tree, env, @"after-list").firstObject componentsSeparatedByString:@" "].firstObject ?: @"";
        NSString *inTrash = TrashedByIno(ino);
        [fm moveItemAtPath:trash toPath:real error:nil];
        if (asLink) symlink(real.fileSystemRepresentation, trash.fileSystemRepresentation);
        else Write(trash, @"NOT A FOLDER");
        (void)MMRemovalRecoverStaged();
        NSString *words = [MMUndo.shared record:wrap].error ?: @"";
        NSString *stays = YN(inTrash && Exists([real stringByAppendingPathComponent:inTrash.lastPathComponent]));
        [fm removeItemAtPath:trash error:nil];
        [fm moveItemAtPath:real toPath:trash error:nil];
        if (inTrash && Exists(inTrash)) [fm moveItemAtPath:inTrash toPath:env error:nil];
        return [NSString stringWithFormat:@"%@\n%@", stays, words];
    };
    NSArray<NSString *> *linkSaid = [stopped(YES) componentsSeparatedByString:@"\n"], *flat = [stopped(NO) componentsSeparatedByString:@"\n"];
    NSString *viaLink = linkSaid.count > 1 ? linkSaid[1] : @"", *asFile = flat.count > 1 ? flat[1] : @"";
    T(@"trash refused, a Trash that is a link: the words say so, never neither ... nor in the Trash, never Full Disk Access, and the item stays",
      @"yes no no no yes",
      [NSString stringWithFormat:@"%@ %@ %@ %@ %@", Has(viaLink, [NSString stringWithFormat:@"the Trash, %@, is a link, so MinMacs does not look in it", trash]),
       Has(viaLink, @"neither at its old path nor in the Trash"), Has(viaLink, @"Full Disk Access"), Has(viaLink, @"put back"), linkSaid.firstObject]);
    T(@"trash refused, a Trash that is a file: the words say it is not a folder, never that it could not be read without Full Disk Access",
      @"yes no no no",
      [NSString stringWithFormat:@"%@ %@ %@ %@", Has(asFile, [NSString stringWithFormat:@"the Trash, %@, is not a folder", trash]),
       Has(asFile, @"neither at its old path nor in the Trash"), Has(asFile, @"Full Disk Access"), Has(asFile, @"put back")]);
    T(@"trash refused, and in both the item stays where it lies in the Trash, and goes back to its old path once the Trash is a folder again",
      @"yes yes REFUSED=2", [NSString stringWithFormat:@"%@ %@ %@", linkSaid.firstObject, flat.firstObject, Read(env)]);

    // A recorded "to" spelled through a link to the Trash: MinMacs never looks through it. It opens the Trash itself,
    // finds the item there by its id, and names it at the Trash's own path, never at the link's.
    NSString *via = [base stringByAppendingPathComponent:@"trash-via"];
    symlink(trash.fileSystemRepresentation, via.fileSystemRepresentation);
    Write(env, @"REFUSED=3");
    NSNumber *viaIno = MMFileIdentity(env)[@"ino"];
    NSArray<NSString *> *viaRids = [StopInTrash(tree, env, @"after-list").firstObject componentsSeparatedByString:@" "];
    NSString *viaWrap = viaRids.firstObject ?: @"", *viaPart = viaRids.count > 1 ? viaRids[1] : @"";
    NSString *viaAt = TrashedByIno(viaIno) ?: @"(none)", *spelled = [via stringByAppendingPathComponent:viaAt.lastPathComponent];
    NSMutableDictionary *forged = [TrashListed(viaPart).firstObject mutableCopy] ?: [NSMutableDictionary new];
    forged[@"to"] = spelled;
    ForgeTrashList(viaPart, @[forged]);
    (void)MMRemovalRecoverStaged();
    NSString *viaWords = [MMUndo.shared record:viaWrap].error ?: @"";
    T(@"trash refused, a recorded Trash path through a link to the Trash: MinMacs never looks through the link, and names the item at the Trash's own path",
      @"yes no yes", [NSString stringWithFormat:@"%@ %@ %@", Has(viaWords, [NSString stringWithFormat:@"it is in the Trash at %@,", viaAt]), Has(viaWords, spelled), YN(Exists(viaAt))]);
    if (Exists(viaAt)) [fm moveItemAtPath:viaAt toPath:env error:nil];
    [fm removeItemAtPath:via error:nil];
    [fm removeItemAtPath:env error:nil];
    unsetenv("MINMACS_STAGE_RECOVER_AFTER");

    // Each Trash is opened name by name with no link followed: a volume's .Trashes that is a link, a Trash that is a
    // link or a file, a volume with no .Trashes, and a home's .Trash that is a link.
    NSString *uid = [NSString stringWithFormat:@"%u", (unsigned)getuid()], *v = [base stringByAppendingPathComponent:@"V"];
    NSString *away = [base stringByAppendingPathComponent:@"away/.Trashes"];
    NSString *(^opened)(NSString *) = ^NSString *(NSString *t) {
        NSString *why = nil;
        int fd = MMRemovalTrashOpen(t, &why);
        if (fd >= 0) { close(fd); return @"open"; }
        return why ?: @"none";
    };
    NSString *(^under)(NSString *) = ^NSString *(NSString *volume) { return [NSString stringWithFormat:@"%@/%@/.Trashes/%@", v, volume, uid]; };
    [fm createDirectoryAtPath:under(@"Ext") withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:[away stringByAppendingPathComponent:uid] withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:[v stringByAppendingPathComponent:@"Lnk"] withIntermediateDirectories:YES attributes:nil error:nil];
    symlink(away.fileSystemRepresentation, [v stringByAppendingPathComponent:@"Lnk/.Trashes"].fileSystemRepresentation);
    [fm createDirectoryAtPath:[v stringByAppendingPathComponent:@"Flat/.Trashes"] withIntermediateDirectories:YES attributes:nil error:nil];
    symlink([away stringByAppendingPathComponent:uid].fileSystemRepresentation, under(@"Flat").fileSystemRepresentation);
    Write(under(@"File"), @"NOT A FOLDER");
    [fm createDirectoryAtPath:[v stringByAppendingPathComponent:@"None"] withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *homeTrash = [base stringByAppendingPathComponent:@"H/.Trash"];
    [fm createDirectoryAtPath:homeTrash.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    symlink([away stringByAppendingPathComponent:uid].fileSystemRepresentation, homeTrash.fileSystemRepresentation);
    NSString *linkWords = @"is a link, so MinMacs does not look in it and cannot say whether it is there";
    T(@"trash refused, each Trash opened with no link followed: a real one opens, a linked .Trashes, a linked or flat Trash and a linked home .Trash are refused in their own words, a missing one holds nothing",
      [NSString stringWithFormat:@"open | the folder %@/Lnk/.Trashes that holds the Trash %@ | the Trash, %@, %@ | the Trash, %@, is not a folder, so MinMacs cannot say whether it is there | none | the Trash, %@, %@",
       v, linkWords, under(@"Flat"), linkWords, under(@"File"), homeTrash, linkWords],
      [NSString stringWithFormat:@"%@ | %@ | %@ | %@ | %@ | %@", opened(under(@"Ext")), opened(under(@"Lnk")), opened(under(@"Flat")), opened(under(@"File")),
       opened(under(@"None")), opened(homeTrash)]);

    // A volume's .Trashes as macOS makes it, 01333: its owner may search it and never list it. The Trash below it
    // still opens, so a real volume's Trash is looked in, not refused.
    NSString *sticky = under(@"Sticky");
    [fm createDirectoryAtPath:sticky withIntermediateDirectories:YES attributes:nil error:nil];
    chmod(sticky.stringByDeletingLastPathComponent.fileSystemRepresentation, 01333);
    NSString *stickyOpened = opened(sticky);
    BOOL unlisted = [fm contentsOfDirectoryAtPath:sticky.stringByDeletingLastPathComponent error:nil] == nil;
    chmod(sticky.stringByDeletingLastPathComponent.fileSystemRepresentation, 0700);
    T(@"trash refused, a volume's .Trashes at 01333, which cannot be listed: the Trash below it opens", @"yes open", [NSString stringWithFormat:@"%@ %@", YN(unlisted), stickyOpened]);

    // L5. A volumes folder of the check's own, Volumes/Ext, reached by a link from elsewhere, and Volumes/Boot, a link
    // to a folder outside it, as /Volumes/Macintosh HD is a link to /.
    NSString *vols = [base stringByAppendingPathComponent:@"Volumes"], *ext = [vols stringByAppendingPathComponent:@"Ext"];
    NSString *elsewhere = [base stringByAppendingPathComponent:@"elsewhere"], *root = [base stringByAppendingPathComponent:@"root"];
    [fm createDirectoryAtPath:[ext stringByAppendingPathComponent:@"sub"] withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:elsewhere withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"Users"] withIntermediateDirectories:YES attributes:nil error:nil];
    symlink(ext.fileSystemRepresentation, [elsewhere stringByAppendingPathComponent:@"ext-link"].fileSystemRepresentation);
    symlink(root.fileSystemRepresentation, [vols stringByAppendingPathComponent:@"Boot"].fileSystemRepresentation);
    NSString *home = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
    NSString *extTrash = [NSString stringWithFormat:@"%@/Ext/.Trashes/%u", MMRemovalRealPath([vols stringByAppendingString:@"/."]), (unsigned)getuid()];
    NSString *(^trashes)(NSString *) = ^NSString *(NSString *from) {
        NSMutableArray<NSString *> *out = [NSMutableArray new];
        for (NSString *t in MMRemovalTrashesOf(from, vols)) [out addObject:[t isEqualToString:home] ? @"home" : [t isEqualToString:extTrash] ? @"ext" : t];
        return [out componentsJoinedByString:@","];
    };
    // A folder that folds case finds Ext under volumes/ext too; one that does not finds no such folder.
    long sensitive = pathconf(base.fileSystemRepresentation, _PC_CASE_SENSITIVE);
    T(@"trash refused, a volume's Trash by real path: through a link into a volume, a gone folder in it, a volume that is a link out, another case, and a path in no volume",
      [NSString stringWithFormat:@"home,ext | home,ext | home | %@ | home", sensitive == 0 ? @"home,ext" : @"home"],
      [NSString stringWithFormat:@"%@ | %@ | %@ | %@ | %@", trashes([elsewhere stringByAppendingPathComponent:@"ext-link/sub/a.txt"]),
       trashes([ext stringByAppendingPathComponent:@"gone/deeper/a.txt"]), trashes([vols stringByAppendingPathComponent:@"Boot/Users/a.txt"]),
       trashes([base stringByAppendingPathComponent:@"volumes/ext/sub/a.txt"]), trashes([elsewhere stringByAppendingPathComponent:@"a.txt"])]);
}
