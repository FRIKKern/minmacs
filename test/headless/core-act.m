#import "Core/Act/MMAct.h"
#import "Core/Act/MMClutterAct.h"
#import "Core/Act/MMNotice.h"
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMWorktreeAct.h"
#import "Core/Know/MMGit.h"
#import "Core/Store/MMLog.h"
#import "Core/Store/MMStore.h"
#import "Experts/WorkForest/MMWorkForest.h"
#include <sqlite3.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <sys/wait.h>

static NSUInteger passed, failed;

static void Check(BOOL ok, NSString *name) {
    if (ok) passed++;
    else { failed++; fprintf(stderr, "FAIL %s\n", name.UTF8String); }
}

static void Require(BOOL ok, NSString *setup) {
    if (!ok) { fprintf(stderr, "Fixture setup failed: %s\n", setup.UTF8String); exit(2); }
}

static NSString *Path(NSString *name) { return [MMSupportDir() stringByAppendingPathComponent:name]; }
static NSString *Read(NSString *path) { return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]; }

static void Directory(NSString *path) {
    Require([NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil], path);
}

static void Write(NSString *path, NSString *contents) {
    Directory(path.stringByDeletingLastPathComponent);
    Require([contents writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil], path);
}

static BOOL Exists(NSString *path) { struct stat st; return lstat(path.fileSystemRepresentation, &st) == 0; }

static void Rename(NSString *from, NSString *to) {
    Require(renamex_np(from.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) == 0, from);
}

static void Link(NSString *target, NSString *at) {
    Require(symlink(target.fileSystemRepresentation, at.fileSystemRepresentation) == 0, at);
}

static MMUndoRecord *Record(NSString *kind, NSString *parent, NSDictionary *payload) {
    MMUndoRecord *r = [MMUndo.shared begin:@"core" kind:kind finding:@"fixture" subject:kind why:@"fixture" by:@"manual" parent:parent payload:payload];
    Require(r != nil, @"undo record");
    return r;
}

static NSString *Git(NSString *dir, NSArray<NSString *> *args) {
    NSData *out = nil, *err = nil;
    NSDictionary *env = @{@"HOME": MMSupportDir(), @"GIT_CONFIG_GLOBAL": Path(@"gitconfig"), @"GIT_CONFIG_NOSYSTEM": @"1",
                          @"GIT_AUTHOR_NAME": @"Fixture", @"GIT_AUTHOR_EMAIL": @"fixture@example.com",
                          @"GIT_COMMITTER_NAME": @"Fixture", @"GIT_COMMITTER_EMAIL": @"fixture@example.com"};
    MMRunResult r = MMRun(MMGitPath(), args, nil, env, dir, 10, &out, &err);
    Require(r.didRun && !r.timedOut && r.status == 0, [[NSString alloc] initWithData:err encoding:NSUTF8StringEncoding] ?: args.description);
    return [[[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
}

static void Worktree(void) {
    NSString *repo = Path(@"repo"), *tree = Path(@"worktree-parent/checkout"), *alias = Path(@"repo-alias");
    Directory(repo);
    Git(repo, @[@"init", @"-q", @"-b", @"main"]);
    Write([repo stringByAppendingPathComponent:@".gitignore"], @".env*\nnode_modules/\n");
    Git(repo, @[@"add", @".gitignore"]);
    Git(repo, @[@"commit", @"-qm", @"first"]);
    NSString *head = Git(repo, @[@"rev-parse", @"HEAD"]);
    Git(repo, @[@"worktree", @"add", @"-qb", @"branch", tree]);
    Git(repo, @[@"commit", @"--allow-empty", @"-qm", @"second"]);
    NSString *tip = Git(repo, @[@"rev-parse", @"HEAD"]);
    Require(symlink(repo.fileSystemRepresentation, alias.fileSystemRepresentation) == 0, alias);

    NSString *error = nil;
    Check(!MMWorktreeRemove(repo, alias, nil, NO, NULL, &error) && Exists(repo), @"a symlink to the main checkout is refused");
    NSString *ignored = @".env-é\nline ", *untracked = @" leading tab\t\ntrailing ";
    Write([tree stringByAppendingPathComponent:ignored], @"private config");
    Write([tree stringByAppendingPathComponent:@"node_modules/cache"], @"cache");
    Write([tree stringByAppendingPathComponent:untracked], @"untracked");
    NSString *linkPath = [tree stringByAppendingPathComponent:@".env.link"];
    Require(symlink("absent", linkPath.fileSystemRepresentation) == 0, linkPath);
    NSArray *listed = MMWorktreeIgnoredFiles(tree, @[@"node_modules"]);
    Check(listed.count == 2 && [listed containsObject:ignored] && [listed containsObject:@".env.link"], @"Git lists ignored names exactly and filters cache directories");
    Check([MMWorktreeUntrackedFiles(tree) isEqualToArray:@[untracked]], @"Git lists untracked names with whitespace and newlines");
    Check(!MMWorktreeRemove(repo, tree, nil, NO, NULL, &error) && Exists(tree), @"Git refuses a checkout with untracked files");
    Rename([tree stringByAppendingPathComponent:untracked], Path(@"saved-untracked"));

    MMUndoRecord *r = Record(@"remove", nil, @{@"worktree": @{@"repo": repo, @"worktree": tree, @"head": head, @"branch": @"branch"}});
    NSString *backup = [MMUndo.shared recover:@[ignored, @".env.link"] from:tree record:r error:&error];
    Require(backup != nil, @"recovery directory");
    Check([Read([backup stringByAppendingPathComponent:ignored]) isEqualToString:@"private config"], @"the ignored file is backed up under its exact name");
    Check(Exists([backup stringByAppendingPathComponent:@".env.link"]), @"the dangling ignored symlink is backed up");
    NSString *missing = Path(@"missing-recovery-copy");
    Rename([backup stringByAppendingPathComponent:ignored], missing);
    Require(MMWorktreeRemove(repo, tree, nil, NO, NULL, &error), error);
    Git(repo, @[@"update-ref", @"refs/heads/branch", tip]);
    [MMUndo.shared finish:r ok:YES freed:0 error:nil];

    NSString *parent = tree.stringByDeletingLastPathComponent, *original = Path(@"original-worktree-parent");
    NSString *decoy = Path(@"decoy-worktree-parent"), *decoyTree = [decoy stringByAppendingPathComponent:tree.lastPathComponent];
    Directory(decoy);
    Rename(parent, original);
    Link(decoy, parent);
    NSString *worktrees = Git(repo, @[@"worktree", @"list", @"--porcelain"]);
    Check([[MMUndo.shared restore:r.rid] isEqualToString:@"it did not run"],
          @"Undo refuses to recreate a removed worktree through a symlinked parent");
    Check(!Exists(decoyTree) && [Git(repo, @[@"worktree", @"list", @"--porcelain"]) isEqualToString:worktrees],
          @"a symlinked parent leaves both the decoy and the repository unchanged");
    Rename(parent, Path(@"worktree-parent-link"));

    NSString *problem = [MMUndo.shared restore:r.rid];
    Check([problem containsString:@"could not be put back"], @"Undo reports an unavailable recovery copy");
    Check(Exists(tree) && [Git(tree, @[@"rev-parse", @"HEAD"]) isEqualToString:head], @"Undo recreates the recorded commit after the branch advances");
    Check([Git(repo, @[@"rev-parse", @"refs/heads/branch"]) isEqualToString:tip], @"Undo preserves the advancing branch tip");
    Rename(missing, [backup stringByAppendingPathComponent:ignored]);
    Check([MMUndo.shared restore:r.rid] == nil, @"Undo can retry the remaining copies after checkout recreation");
    Check([Read([tree stringByAppendingPathComponent:ignored]) isEqualToString:@"private config"] && Exists(linkPath), @"retry restores the ignored file and dangling link");

    NSString *elsewhere = Path(@"other-recovery-folder"), *linked = [tree stringByAppendingPathComponent:@"redirected"];
    Write([elsewhere stringByAppendingPathComponent:@"config"], @"outside the checkout");
    Require(symlink(elsewhere.fileSystemRepresentation, linked.fileSystemRepresentation) == 0, linked);
    r = Record(@"remove", nil, nil);
    [MMUndo.shared recover:@[@"redirected/config"] from:tree record:r error:&error];
    Check([MMRecordStrings(MMRecordDict(r.payload, @"recovery"), @"skipped") isEqualToArray:@[@"redirected/config"]], @"recovery skips a path through a symlink inside the checkout");
}

static void WorktreeParentSwap(void) {
    NSString *repo = Path(@"bound-repo"), *tree = Path(@"bound-ancestor/parent/checkout");
    NSString *heldTree = Path(@"bound-moved/parent/checkout"), *decoyTree = Path(@"bound-decoy/parent/checkout");
    Directory(repo);
    Directory(tree.stringByDeletingLastPathComponent);
    Directory(decoyTree.stringByDeletingLastPathComponent);
    Git(repo, @[@"init", @"-q", @"-b", @"main"]);
    Write([repo stringByAppendingPathComponent:@"tracked"], @"recorded contents");
    Git(repo, @[@"add", @"tracked"]);
    Git(repo, @[@"commit", @"-qm", @"first"]);
    NSString *head = Git(repo, @[@"rev-parse", @"HEAD"]);
    Git(repo, @[@"worktree", @"add", @"--detach", tree, head]);
    MMUndoRecord *r = Record(@"remove", nil, @{@"worktree": @{@"repo": repo, @"worktree": tree, @"head": head}});
    NSString *error = nil;
    Require(MMWorktreeRemove(repo, tree, nil, NO, NULL, &error), error);
    [MMUndo.shared finish:r ok:YES freed:0 error:nil];

    // Swap an ancestor in the Git child after Undo's last check, just before real Git starts.
    NSString *wrapper = Path(@"git-swap-ancestor");
    Write(Path(@"real-git"), [MMGitPath() stringByAppendingString:@"\n"]);
    Write(wrapper, @"#!/bin/sh\n"
          "set -eu\n"
          "root=${0%/*}\n"
          "IFS= read -r git < \"$root/real-git\"\n"
          "prev=''\n"
          "for arg do\n"
          "  if [ \"$prev:$arg\" = worktree:add ]; then\n"
          "    /bin/mv \"$root/bound-ancestor\" \"$root/bound-moved\"\n"
          "    /bin/ln -s \"$root/bound-decoy\" \"$root/bound-ancestor\"\n"
          "    break\n"
          "  fi\n"
          "  prev=$arg\n"
          "done\n"
          "exec \"$git\" \"$@\"\n");
    Require(chmod(wrapper.fileSystemRepresentation, 0700) == 0, wrapper);
    NSString *oldGit = NSProcessInfo.processInfo.environment[@"MINMACS_GIT"];
    Require(setenv("MINMACS_GIT", wrapper.fileSystemRepresentation, 1) == 0 && [MMGitPath() isEqualToString:wrapper], wrapper);
    NSString *problem = [MMUndo.shared restore:r.rid];
    if (oldGit) setenv("MINMACS_GIT", oldGit.fileSystemRepresentation, 1);
    else unsetenv("MINMACS_GIT");

    Check([problem isEqualToString:@"it did not run"] && [MMUndo.shared record:r.rid].state == MMUndoDone,
          @"Undo leaves the record retryable when its checkout path moves during Git");
    Check(!Exists(decoyTree) && [Read([heldTree stringByAppendingPathComponent:@"tracked"]) isEqualToString:@"recorded contents"],
          @"after the late ancestor swap Git checks out files under the held parent");
    NSArray *worktrees = [Git(repo, @[@"worktree", @"list", @"--porcelain"]) componentsSeparatedByString:@"\n"];
    Check([worktrees containsObject:[@"worktree " stringByAppendingString:heldTree]]
          && ![worktrees containsObject:[@"worktree " stringByAppendingString:tree]]
          && ![worktrees containsObject:[@"worktree " stringByAppendingString:decoyTree]],
          @"Git registers the checkout under the held parent");
}

static void WorktreeBacklinkSwap(void) {
    NSString *repo = Path(@"backlink/repo"), *tree = Path(@"backlink/original/parent/checkout");
    NSString *heldTree = Path(@"backlink/moved/parent/checkout"), *decoy = Path(@"backlink/decoy");
    NSString *decoyTree = [decoy stringByAppendingPathComponent:@"parent/checkout"];
    Directory(repo);
    Git(repo, @[@"init", @"-q", @"-b", @"main"]);
    Write([repo stringByAppendingPathComponent:@"tracked"], @"recorded contents");
    Git(repo, @[@"add", @"tracked"]);
    Git(repo, @[@"commit", @"-qm", @"first"]);
    NSString *head = Git(repo, @[@"rev-parse", @"HEAD"]);
    Git(repo, @[@"worktree", @"add", @"--detach", tree, head]);
    MMUndoRecord *r = Record(@"remove", nil, @{@"worktree": @{@"repo": repo, @"worktree": tree, @"head": head}});
    NSString *error = nil;
    Require(MMWorktreeRemove(repo, tree, nil, NO, NULL, &error), error);
    [MMUndo.shared finish:r ok:YES freed:0 error:nil];

    Git(repo, @[@"worktree", @"add", @"--detach", decoyTree, head]);
    NSString *decoyRegistration = Git(decoyTree, @[@"rev-parse", @"--absolute-git-dir"]);
    NSString *decoyBacklink = [decoyRegistration stringByAppendingPathComponent:@"gitdir"];
    NSString *oldDecoyBacklink = Read(decoyBacklink);
    Write([decoyTree stringByAppendingPathComponent:@"sentinel"], @"decoy contents");

    // Real Git calls this after writing gitdir, while worktree add is still running. The rename makes
    // the pathname Git wrote resolve to the decoy just as a swap before the write would.
    NSString *hooks = Path(@"backlink/hooks"), *hook = [hooks stringByAppendingPathComponent:@"post-checkout"];
    Write(hook, @"#!/bin/sh\n"
          "set -eu\n"
          "root=$(dirname \"$(dirname \"$0\")\")\n"
          "registration=$(sed 's/^gitdir: //' .git)\n"
          "cat \"$registration/gitdir\" > \"$root/written-backlink\"\n"
          "/bin/mv \"$root/original\" \"$root/moved\"\n"
          "/bin/ln -s \"$root/decoy\" \"$root/original\"\n");
    Require(chmod(hook.fileSystemRepresentation, 0700) == 0, hook);
    Git(repo, @[@"config", @"core.hooksPath", hooks]);
    NSString *problem = [MMUndo.shared restore:r.rid];
    NSString *oldBacklink = [tree stringByAppendingPathComponent:@".git\n"];
    Check([Read(Path(@"backlink/written-backlink")) isEqualToString:oldBacklink],
          @"Git wrote a backlink that the in-flight ancestor swap redirected to the decoy");
    Check([problem isEqualToString:@"it did not run"] && [MMUndo.shared record:r.rid].state == MMUndoDone,
          @"Undo leaves the record retryable after a swap inside Git");
    NSString *reg = Git(heldTree, @[@"rev-parse", @"--absolute-git-dir"]);
    NSString *backlink = [reg stringByAppendingPathComponent:@"gitdir"];
    Check([Read(backlink) isEqualToString:[heldTree stringByAppendingPathComponent:@".git\n"]],
          @"Undo repairs the new backlink to the held checkout");
    Check([Read(decoyBacklink) isEqualToString:oldDecoyBacklink]
          && [Read([decoyTree stringByAppendingPathComponent:@"sentinel"]) isEqualToString:@"decoy contents"],
          @"Undo leaves the decoy checkout and its separate registration intact");

    Rename(Path(@"backlink/original"), Path(@"backlink/alias"));
    Rename(Path(@"backlink/moved"), Path(@"backlink/original"));
    Check([MMUndo.shared restore:r.rid] == nil && [Read(backlink) isEqualToString:oldBacklink]
          && !Exists([reg stringByAppendingPathComponent:@"locked"]),
          @"a retry repairs and unlocks the same registration once the original path is back");
}

static NSString *SavedRootPath(NSString *path) {
    if ([path hasPrefix:@"/private/var/"] || [path hasPrefix:@"/private/tmp/"])
        path = [path substringFromIndex:@"/private".length];
    return [path stringByAppendingString:@"/"];
}

static void RecoveryLinks(void) {
    NSString *tree = Path(@"restore-checkout");
    NSString *file = [tree stringByAppendingPathComponent:@".env"];
    NSString *archivedTree = Path(@"archived-checkout"), *archivedBackup = Path(@"archived-recovery");
    NSString *outside = Path(@"outside-recovery"), *sentinel = [outside stringByAppendingPathComponent:@".env"];
    Write(file, @"saved config");
    Write([tree stringByAppendingPathComponent:@"ignored/deep/file"], @"saved directory");
    Write([tree stringByAppendingPathComponent:@"nested/deep/config"], @"saved nested file");
    Write(sentinel, @"outside both roots");
    MMUndoRecord *r = Record(@"remove", nil, nil);
    NSString *backup = [MMUndo.shared recover:@[@".env", @"ignored", @"nested/deep/config"] from:tree record:r error:nil];
    Require(backup != nil, @"make the copy before substituting a link");
    NSMutableDictionary *recovery = [MMRecordDict(r.payload, @"recovery") mutableCopy];
    recovery[@"dir"] = SavedRootPath(backup);
    recovery[@"root"] = SavedRootPath(tree);
    Require([MMUndo.shared note:r payload:@{@"recovery": recovery}], @"record the directory paths with trailing slashes");
    [MMUndo.shared finish:r ok:YES freed:0 error:nil];
    Rename(tree, archivedTree);
    Directory(tree);

    Rename(backup, archivedBackup);
    Link(outside, backup);
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back"] && !Exists(file), @"Undo rejects a symlink at the recovery root");
    Rename(backup, Path(@"recovery-root-link"));
    Rename(archivedBackup, backup);

    Rename(tree, Path(@"empty-checkout"));
    NSString *elsewhere = Path(@"outside-checkout");
    Directory(elsewhere);
    Link(elsewhere, tree);
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back"] && !Exists([elsewhere stringByAppendingPathComponent:@".env"]),
          @"Undo rejects a symlink at the checkout root");
    Rename(tree, Path(@"checkout-root-link"));
    Rename(Path(@"empty-checkout"), tree);

    NSString *savedFile = [backup stringByAppendingPathComponent:@".env"];
    Rename(savedFile, Path(@"saved-recovery-file"));
    Link(sentinel, savedFile);
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back"] && !Exists(file), @"Undo refuses a symlink substituted for a top-level saved file");
    Rename(savedFile, Path(@"saved-file-link"));
    Rename(Path(@"saved-recovery-file"), savedFile);

    Link(sentinel, file);
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back"] && [Read(sentinel) isEqualToString:@"outside both roots"],
          @"Undo refuses a symlink at a top-level destination");
    Rename(file, Path(@"destination-file-link"));
    NSString *nested = [tree stringByAppendingPathComponent:@"nested"];
    Rename(nested, Path(@"restored-nested"));
    Link(elsewhere, nested);
    Check([[MMUndo.shared restore:r.rid] containsString:@"nested/deep/config"] && !Exists([elsewhere stringByAppendingPathComponent:@"deep"]),
          @"Undo refuses a symlink in the destination's relative parent path");
    Rename(nested, Path(@"destination-parent-link"));
    Check([MMUndo.shared restore:r.rid] == nil && [Read(file) isEqualToString:@"saved config"]
          && [Read([tree stringByAppendingPathComponent:@"ignored/deep/file"]) isEqualToString:@"saved directory"]
          && [Read([tree stringByAppendingPathComponent:@"nested/deep/config"]) isEqualToString:@"saved nested file"],
          @"Undo restores the saved entries after the substitutions are removed");
}

static void RecoveryRootAncestors(void) {
    for (NSString *side in @[@"recovery", @"checkout"]) {
        BOOL source = [side isEqualToString:@"recovery"];
        NSString *area = Path([@"ancestor-" stringByAppendingString:side]);
        NSString *tree = [area stringByAppendingPathComponent:@"parent/checkout"];
        NSString *file = [tree stringByAppendingPathComponent:@".env"];
        Write(file, @"saved config");
        MMUndoRecord *r = Record(@"remove", nil, nil);
        NSString *backup = [MMUndo.shared recover:@[@".env"] from:tree record:r error:nil];
        Require(backup != nil, @"capture the file before swapping an ancestor");
        [MMUndo.shared finish:r ok:YES freed:0 error:nil];
        Rename(file, [area stringByAppendingPathComponent:@"original-config"]);

        NSString *root = source ? backup : tree;
        NSString *parent = root.stringByDeletingLastPathComponent;
        NSString *original = [area stringByAppendingPathComponent:@"original-parent"];
        NSString *decoy = [area stringByAppendingPathComponent:@"decoy"];
        NSString *decoyRoot = [decoy stringByAppendingPathComponent:root.lastPathComponent];
        NSString *decoyFile = [decoyRoot stringByAppendingPathComponent:@".env"];
        Directory(decoyRoot);
        if (source) Write(decoyFile, @"redirected source");
        Rename(parent, original);
        Link(decoy, parent);
        Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back"] && !Exists(source ? file : decoyFile),
              [NSString stringWithFormat:@"Undo rejects a symlink above the %@ root", side]);
        Rename(parent, [area stringByAppendingPathComponent:@"ancestor-link"]);
        Rename(original, parent);
    }
}

static void RecoveryDirectoryLinks(void) {
    NSString *tree = Path(@"directory-link-checkout");
    NSString *fileName = @"ignored/deep/file", *linkName = @"ignored/deep/link";
    NSString *linkTarget = @"../absent";
    Write([tree stringByAppendingPathComponent:fileName], @"saved file");
    Link(linkTarget, [tree stringByAppendingPathComponent:linkName]);
    NSString *otherFile = [tree stringByAppendingPathComponent:@"other-file"];
    Write(otherFile, @"another saved file");
    MMUndoRecord *r = Record(@"remove", nil, nil);
    NSString *backup = [MMUndo.shared recover:@[@"ignored", @"other-file"] from:tree record:r error:nil];
    Require(backup != nil, @"capture a whole directory");
    NSDictionary *recovery = MMRecordDict(r.payload, @"recovery");
    NSString *target = [[linkTarget dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    Check([MMRecordStrings(recovery, @"saved") isEqualToArray:@[@"ignored", @"other-file"]]
          && [MMRecordString(MMRecordDict(recovery, @"links"), linkName) isEqualToString:target],
          @"a whole-directory capture records the nested link target");
    [MMUndo.shared finish:r ok:YES freed:0 error:nil];
    Rename([tree stringByAppendingPathComponent:@"ignored"], Path(@"original-ignored-directory"));
    Rename(otherFile, Path(@"original-other-file"));
    NSString *savedOther = [backup stringByAppendingPathComponent:@"other-file"];
    Rename(savedOther, Path(@"saved-other-file"));
    NSString *restored = [tree stringByAppendingPathComponent:@"ignored"];

    NSString *savedFile = [backup stringByAppendingPathComponent:fileName];
    Rename(savedFile, Path(@"original-directory-file"));
    Link(linkTarget, savedFile);
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back"] && !Exists(restored),
          @"Undo refuses an unrecorded symlink substituted for a saved child");
    Rename(savedFile, Path(@"substituted-directory-file"));
    Rename(Path(@"original-directory-file"), savedFile);

    NSString *savedLink = [backup stringByAppendingPathComponent:linkName];
    Rename(savedLink, Path(@"original-directory-link"));
    Link(@"../different", savedLink);
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back"] && !Exists(restored),
          @"Undo refuses a changed target for a recorded nested link");
    Rename(savedLink, Path(@"substituted-directory-link"));
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back: ignored"] && !Exists(restored),
          @"Undo refuses a directory whose backup is missing a recorded nested link");
    if (Exists(restored)) Rename(restored, Path(@"incomplete-directory"));
    Rename(Path(@"original-directory-link"), savedLink);

    NSString *restoredLink = [tree stringByAppendingPathComponent:linkName];
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back: other-file"] && Exists(restoredLink),
          @"a blocked saved entry leaves the restored directory in place for retry");
    Rename(Path(@"saved-other-file"), savedOther);
    Rename(restoredLink, Path(@"restored-directory-link"));
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back: ignored"] && !Exists(restoredLink),
          @"a retry refuses a missing recorded link in an already restored directory");
    Link(@"../different", restoredLink);
    Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back: ignored"]
          && [[NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:restoredLink error:nil] isEqualToString:@"../different"],
          @"a retry refuses a changed recorded link without overwriting it");
    Rename(restoredLink, Path(@"changed-restored-directory-link"));
    Rename(Path(@"restored-directory-link"), restoredLink);

    Check([MMUndo.shared restore:r.rid] == nil
          && [Read([tree stringByAppendingPathComponent:fileName]) isEqualToString:@"saved file"]
          && [Read(otherFile) isEqualToString:@"another saved file"]
          && [[NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:restoredLink error:nil] isEqualToString:linkTarget],
          @"Undo finishes after the recorded nested link is put back");
}

static void LegacyRecoveryLinks(void) {
    NSString *tree = Path(@"legacy-recovery/checkout"), *backup = Path(@"legacy-recovery/files");
    NSString *link = @"ignored/nested/link", *target = @"../../outside";
    Directory([backup stringByAppendingPathComponent:@"ignored/nested"]);
    Link(target, [backup stringByAppendingPathComponent:link]);
    Write([backup stringByAppendingPathComponent:@"outside"], @"target contents");
    Directory(tree);
    NSDictionary *recovery = @{@"dir": backup, @"root": tree, @"saved": @[@"ignored"]};
    for (id links in @[@{}, NSNull.null]) {
        NSMutableDictionary *newer = [recovery mutableCopy];
        newer[@"links"] = links;
        MMUndoRecord *r = Record(@"remove", nil, @{@"recovery": newer});
        [MMUndo.shared finish:r ok:YES freed:0 error:nil];
        Check([[MMUndo.shared restore:r.rid] containsString:@"could not be put back"] && !Exists([tree stringByAppendingPathComponent:link]),
              @"present links metadata cannot opt into legacy symlink recovery");
    }
    MMUndoRecord *r = Record(@"remove", nil, @{@"recovery": recovery});
    [MMUndo.shared finish:r ok:YES freed:0 error:nil];
    Check([MMUndo.shared restore:r.rid] == nil
          && [[NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:[tree stringByAppendingPathComponent:link] error:nil] isEqualToString:target]
          && !Exists([tree stringByAppendingPathComponent:@"outside"]),
          @"an older recovery record restores its nested symlink without following it");
}

static NSURL *Trash(NSString *name, MMUndoRecord *r) {
    NSString *path = Path(name);
    Write(path, name);
    NSURL *url = [MMUndo.shared trash:[NSURL fileURLWithPath:path] record:r error:nil];
    Require(url != nil, name);
    return url;
}

static void TrashUndo(void) {
    MMUndoRecord *parent = Record(@"wrapup", nil, nil);
    MMUndoRecord *first = Record(@"trash", parent.rid, @{@"part": @0});
    MMUndoRecord *second = Record(@"trash", parent.rid, @{@"part": @1});
    NSURL *a = Trash(@"undo-first", first), *b = Trash(@"undo-second", second);
    [MMUndo.shared finish:first ok:YES freed:0 error:nil];
    [MMUndo.shared finish:second ok:YES freed:0 error:nil];
    [MMUndo.shared finish:parent ok:YES freed:0 error:nil];
    NSString *original = Path(@"moved-original"), *replacement = Path(@"stashed-replacement");
    Rename(a.path, original);
    Write(a.path, @"replacement");
    Check([MMUndo.shared restore:parent.rid] != nil, @"Undo refuses a part with a substituted Trash item");
    Check(Exists(b.path) && !Exists(Path(@"undo-second")), @"the other Wrap Up part stays in the Trash during refusal");
    Check([Read(a.path) isEqualToString:@"replacement"], @"the substitute stays in place");
    Rename(a.path, replacement);
    Rename(original, a.path);
    Check([MMUndo.shared restore:parent.rid] == nil, @"Undo succeeds after the original Trash item is returned");
    Check(Exists(Path(@"undo-first")) && Exists(Path(@"undo-second")), @"both authentic entries went back");

    NSString *from = Path(@"interrupted"), *to = [MMTrashFolder() stringByAppendingPathComponent:@"interrupted"];
    Write(from, @"waiting");
    MMUndoRecord *stranded = Record(@"trash", nil, @{@"asked": @[from], @"removal": @{@"choice": @"trash"}});
    NSDictionary *identity = MMFileIdentity(from);
    Require(MMRemovalTrashListNote(stranded.rid, from, nil, identity) != nil, @"write the interrupted Trash list");
    Rename(from, to);
    [MMUndo.shared finish:stranded ok:NO freed:0 error:nil];
    MMUndoRecord *forged = Record(@"trash", parent.rid, @{@"staged": @[@{@"from": from, @"to": to}]});
    [MMUndo.shared finish:forged ok:NO freed:0 error:nil];
    NSString *itemID = [stranded.rid stringByAppendingString:@":trash:interrupted"];
    MMRemovalWaitingItem *waiting = MMRemovalWaitingFind(itemID);
    Check(waiting && waiting.why == MMRemovalWaitInTrash, @"an unrelated staged entry cannot hide a stranded Trash item");
    Check(waiting && !waiting.canDelete && !waiting.canPutBack && Exists(to), @"a stranded Trash item is listed without an operation");
}

static void PathsAndOutput(void) {
    NSString *file = Path(@"entry"), *linkPath = Path(@"entry-link"), *hard = Path(@"entry-hardlink");
    Write(file, @"file");
    Require(symlink(file.fileSystemRepresentation, linkPath.fileSystemRepresentation) == 0, linkPath);
    Require(link(file.fileSystemRepresentation, hard.fileSystemRepresentation) == 0, hard);
    Check([MMRemovalRealPath(linkPath) isEqualToString:linkPath], @"the real path names a symlink itself");
    Check([MMRemovalRealPath(hard) isEqualToString:hard], @"the real path names the requested hard link");
    unichar tail[] = {0, 'x'};
    NSString *embedded = [file stringByAppendingString:[NSString stringWithCharacters:tail length:2]];
    Check(MMRemovalOpenItem(embedded, NULL) == -1 && !MMRemovalRealPath(embedded), @"embedded NUL does not alias an existing item");
    Check([MMNoticeLines((id)@[@"bad", @[@1, NSNull.null], @[@"a", @"busy"], @[@"b", @"busy"], @[@"c", @"busy"], @[@"d", @"busy"]])
           isEqualToString:@"something: it failed\na, b and 2 more: busy"], @"notices handle damaged rows and keep the subject bound");
    Check(MMClutterFreedFromOutput(@"would free 9223372036854775808 B") == -1, @"a cleanup size above INT64_MAX is rejected");
    Check(MMClutterFreedFromOutput(@"would free 1.5 KiB") == 1536, @"a representable cleanup size is parsed");
}

static void Lid(void) {
    __block BOOL installed, on;
    __block NSString *error;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *local = nil;
        installed = [MMLidOverride installRule:&local];
        on = [MMLidOverride set:YES error:&local];
        error = local;
        dispatch_semaphore_signal(done);
    });
    Require(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)) == 0, @"lid fake answers");
    Check(installed && [Read(Path(@"script")) containsString:@"printf '%s\\\\n'"], @"the AppleScript preserves the shell printf escape");
    Check(!on && error.length == 4096, @"lid command failure includes bounded stderr");
    [MMLidOverride clearWithoutWaiting];
    for (NSUInteger i = 0; i < 100 && !Read(Path(@"cleared")).intValue; i++) usleep(20000);
    pid_t child = Read(Path(@"cleared")).intValue;
    Check(child > 1, @"clearing the lid override launches only the fixture command");
    // waitid with WNOWAIT observes the child without reaping it on behalf of the code under test.
    int status = 0;
    for (NSUInteger i = 0; child > 1 && i < 100; i++) {
        siginfo_t info = {0};
        status = waitid(P_PID, (id_t)child, &info, WEXITED | WNOHANG | WNOWAIT);
        if (status < 0 && errno == ECHILD) break;
        usleep(20000);
    }
    Check(child > 1 && status < 0 && errno == ECHILD, @"the detached lid command is reaped");
}

@interface MMHeadlessAction : NSObject <MMAction, MMExpertPolicy, MMFactSource>
@property (strong) MMFinding *finding;
@property BOOL performed;
@end

@implementation MMHeadlessAction
- (NSString *)kind { return @"trash"; }
- (NSString *)recheck { return nil; }
- (NSString *)dryRun { return @"fixture"; }
- (BOOL)perform:(MMUndoRecord *)record error:(NSString **)error { self.performed = YES; return YES; }
- (NSString *)workKeeps:(MMFinding *)finding facts:(MMFacts *)facts { return nil; }
- (NSString *)reviewKeeps:(MMFinding *)finding review:(MMReview *)review { return nil; }
- (MMFacts *)factsFor:(uint64_t)generation {
    return [MMFacts generation:generation sample:nil power:nil agents:nil sessions:nil worktrees:nil clutter:nil git:nil];
}
- (MMFacts *)freshFactsFor:(MMFinding *)finding { return [self factsFor:0]; }
@end

static atomic_uint rejectedCommits;

static int RejectCommit(void *context) {
    atomic_fetch_add(&rejectedCommits, 1);
    return 1;
}

static void CheckUndoWriteRefused(NSString *phase) {
    MMHeadlessAction *action = [MMHeadlessAction new];
    action.finding = [MMFinding expert:@"core" kind:@"cache" stableKey:@"fixture" build:^(MMFindingBuilder *b) {
        b.title = @"fixture";
        b.path = Path(@"audit-target");
    }];
    MMGraph.shared.source = action;
    __block MMUndoRecord *r;
    __block NSString *error;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *local = nil;
        r = MMRunAction(action, action, nil, @"window", @"fixture", &local);
        error = local;
        dispatch_semaphore_signal(done);
    });
    Require(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)) == 0, @"action handles the refused write");
    Check(r == nil && !action.performed, [@"the action does not run when the undo write fails " stringByAppendingString:phase]);
    Check([error isEqualToString:@"it did not run"], [@"the undo write failure uses the existing notice reason " stringByAppendingString:phase]);
}

static void UnwritableUndoLog(void) {
    sqlite3 *db = NULL;
    Require(sqlite3_open(Path(@"minmacs.sqlite").fileSystemRepresentation, &db) == SQLITE_OK, @"open the fixture log");
    const char *sql = "CREATE TRIGGER fixture_reject_undo BEFORE INSERT ON rows WHEN NEW.tbl='undo' "
                      "BEGIN SELECT RAISE(ABORT, 'fixture write refused'); END;";
    Require(sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK, @"make the fixture reject new undo rows");
    CheckUndoWriteRefused(@"before RETURNING");
    Require(sqlite3_exec(db, "DROP TRIGGER fixture_reject_undo", NULL, NULL, NULL) == SQLITE_OK, @"remove the insert trigger");
    sqlite3_close(db);

    // The commit hook runs when SQLite finishes the statement, after it has handed back the RETURNING row.
    [MMLog.shared setTestCommitHook:RejectCommit];
    CheckUndoWriteRefused(@"at commit");
    [MMLog.shared setTestCommitHook:NULL];
    Check(atomic_load(&rejectedCommits) == 1, @"SQLite attempts and rejects the undo commit");
    Check([MMLog.shared latest:@"undo" expert:@"core" subject:@"fixture" since:nil limit:1].count == 0,
          @"the rejected undo write leaves no record in the log");
}

static void WorkForestRemoval(void) {
    NSString *repo = Path(@"forest/repo"), *remote = Path(@"forest/remote.git"), *tree = Path(@"forest/checkout");
    Directory(repo);
    Git(repo, @[@"init", @"-q", @"-b", @"main"]);
    Git(repo, @[@"init", @"-q", @"--bare", remote]);
    Git(repo, @[@"commit", @"--allow-empty", @"-qm", @"first"]);
    Git(repo, @[@"remote", @"add", @"origin", remote]);
    Git(repo, @[@"push", @"-q", @"origin", @"main"]);
    NSString *head = Git(repo, @[@"rev-parse", @"HEAD"]);
    Git(repo, @[@"worktree", @"add", @"--detach", tree, head]);
    Require([Git(tree, @[@"rev-list", @"--count", @"HEAD", @"--not", @"--remotes"]) isEqualToString:@"0"]
            && [MMWorktreeIgnoredFiles(tree, @[]) isEqualToArray:@[]], @"the linked checkout needs neither a bundle nor a recovery copy");

    MMWFTree *worktree = [MMWFTree new];
    worktree.path = tree;
    worktree.repo = repo;
    worktree.head = head;
    MMFinding *finding = [MMFinding expert:@"workforest" kind:@"worktree" stableKey:tree build:^(MMFindingBuilder *b) {
        b.path = tree;
        b.title = @"checkout";
        b.facts = worktree.json;
    }];
    id<MMAction> action = MMWFRemoveAction(finding);
    MMUndoRecord *r = [MMUndo.shared begin:@"workforest" kind:action.kind finding:finding.findingID subject:tree
                                      why:@"fixture" by:@"manual" parent:nil payload:nil];
    Require(r != nil, @"the initial WorkForest record commits");
    sqlite3 *db = NULL;
    Require(sqlite3_open(Path(@"minmacs.sqlite").fileSystemRepresentation, &db) == SQLITE_OK, @"open the WorkForest fixture log");
    const char *sql = "CREATE TRIGGER fixture_reject_worktree BEFORE INSERT ON rows "
                      "WHEN NEW.tbl='undo' AND NEW.expert='workforest' AND json_type(NEW.body,'$.payload.worktree')='object' "
                      "BEGIN SELECT RAISE(ABORT, 'fixture worktree payload refused'); END;";
    Require(sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK, @"reject just the worktree restore payload");
    NSString *listed = Git(repo, @[@"worktree", @"list", @"--porcelain"]), *error = nil;
    Check(![action perform:r error:&error] && [error isEqualToString:@"it did not run"],
          @"WorkForest refuses removal when the worktree note fails");
    Check(Exists(tree) && [Git(repo, @[@"worktree", @"list", @"--porcelain"]) isEqualToString:listed],
          @"the checkout and its registration survive the failed note");
    Check(!MMRecordDict([MMUndo.shared record:r.rid].payload, @"worktree"), @"the failed restore payload is absent from the log");
    Require(sqlite3_exec(db, "DROP TRIGGER fixture_reject_worktree", NULL, NULL, NULL) == SQLITE_OK, @"accept the worktree note again");
    sqlite3_close(db);

    BOOL removed = [action perform:r error:&error];
    [MMUndo.shared finish:r ok:removed freed:0 error:removed ? nil : error];
    NSDictionary *payload = [MMUndo.shared record:r.rid].payload;
    Check(removed && !Exists(tree) && [MMRecordString(MMRecordDict(payload, @"worktree"), @"head") isEqualToString:head]
          && !MMRecordDict(payload, @"bundle") && !MMRecordDict(payload, @"recovery"),
          @"WorkForest removes the checkout once its worktree note commits");
    Check([MMUndo.shared restore:r.rid] == nil && [Git(tree, @[@"rev-parse", @"HEAD"]) isEqualToString:head],
          @"the committed note restores the checkout at its original commit");

    NSString *legacyHome = MMWFLegacyHome(), *legacyTree = Path(@"forest/legacy-checkout");
    Require([legacyHome isEqualToString:Path(@"forest-legacy")], @"the legacy import uses the fixture folder");
    NSArray *records = @[@{@"id": @"old", @"path": legacyTree, @"repo": repo, @"head": head, @"saved": @[@"ignored"]}];
    NSData *json = [NSJSONSerialization dataWithJSONObject:records options:0 error:nil];
    Write([legacyHome stringByAppendingPathComponent:@"removed.json"], [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]);
    NSString *link = @"ignored/nested/link", *target = @"../missing";
    Directory([legacyHome stringByAppendingPathComponent:@"removed/old/files/ignored/nested"]);
    Link(target, [legacyHome stringByAppendingPathComponent:@"removed/old/files/ignored/nested/link"]);
    Require(MMWFImportLegacy() == 1, @"import the legacy WorkForest removal record");
    MMUndoRecord *imported = [MMUndo.shared recent:@"workforest" limit:1].firstObject;
    Check([MMRecordString(imported.payload, @"legacyID") isEqualToString:@"old"]
          && !MMRecordDict(imported.payload, @"recovery")[@"links"] && [MMUndo.shared restore:imported.rid] == nil
          && [[NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:[legacyTree stringByAppendingPathComponent:link] error:nil] isEqualToString:target],
          @"WorkForest's importer keeps a legacy directory's nested symlink restorable");
}

int main(void) {
    @autoreleasepool {
        Require(NSProcessInfo.processInfo.environment[@"MINMACS_HOME"].length && NSProcessInfo.processInfo.environment[@"MINMACS_INSOMNIA_CMD"].length,
                @"run through core-act.sh");
        PathsAndOutput();
        Worktree();
        WorktreeParentSwap();
        WorktreeBacklinkSwap();
        RecoveryLinks();
        RecoveryRootAncestors();
        RecoveryDirectoryLinks();
        LegacyRecoveryLinks();
        TrashUndo();
        Lid();
        UnwritableUndoLog();
        printf("Core Act headless: %lu passed, %lu failed\n", (unsigned long)passed, (unsigned long)failed);
        NSUInteger corePassed = passed, coreFailed = failed;
        WorkForestRemoval();
        printf("WorkForest headless: %lu passed, %lu failed\n", (unsigned long)(passed - corePassed), (unsigned long)(failed - coreFailed));
        return failed ? 1 : 0;
    }
}
