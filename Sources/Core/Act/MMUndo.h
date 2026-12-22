// Undo records, the Trash, git bundles, restore and tool commands. Patterns P52 and P53 of SYNTHESIS.md section 1.7.
// Principle 5: nothing is lost unless the person chose so. The record is written before the action, an item MinMacs
// sent to the Trash keeps its way back for its whole undo window, MMTrashPurge.h, and what cannot be verified is kept. Where a removed thing goes is MMRemoval.h's one decision.
#import <Foundation/Foundation.h>
@class MMClutterTrashCheck;

/// P52. The states of one undo record. Each change is a new row in the log of P38.
typedef NS_ENUM(NSInteger, MMUndoState) { MMUndoPending, MMUndoDone, MMUndoFailed, MMUndoRestored };

/// P52. One action and how to take it back. Starts from the records of WFRemove and WFRestore, WF Forest.m:274,
/// and NN's record-first rule and Grave.
@interface MMUndoRecord : NSObject
@property (readonly, copy) NSString *rid;               // the log's record id
/// kind: an action's kind, MMAction in MMAct.h: "stop", "remove", "trash", "clean", "tool", "quit", "trim", "tabs", "quiet",
/// "lid", "hold" or "setting". A Wrap Up's own record, the parent of its parts, is "wrapup", MMWrapUp.m.
@property (readonly, copy) NSString *expert, *kind;
@property (readonly, copy) NSString *findingID, *subject, *why, *by;   // by: "manual", "window", "cli", "url", "proactive", "eager", "migration", "guard"
/// The record of a Wrap Up that this record is one part of, PLAN.md section 6. nil for a single action.
@property (readonly, copy) NSString *parentRid;
@property (readonly) MMUndoState state;
@property (readonly) NSDate *at;
/// What restore needs: a restart command, cwd and env; a git bundle path and commit; trashed URLs and their old paths;
/// the tool command's dry-run output.
@property (readonly) NSDictionary *payload;
/// The TCP port of a stopped server, or 0 when its record has no port.
@property (readonly) NSInteger restartPort;
/// A restart on a done record, when it is starting, expired or failed.
@property (readonly, copy) NSString *restartState;
/// The saved process group when the launch identity belongs to the current boot.
@property (readonly) NSNumber *restartGroup;
/// Verifies listener ownership for a saved attempt. Use off main.
@property (readonly) BOOL restartOwnsListener;
@property (readonly) int64_t freedBytes;                // from MMSizer freedOnVolume, the statfs delta
@property (readonly, copy) NSString *error;
/// NO for a failed stop or quit, which changed nothing, for a thing that was deleted at once with no way back kept,
/// and for every removal an older MinMacs ran under the Delete choice.
/// A pending family record can restore its members once its own move lock is free, when its body and "held" read:
/// the same question its Undo asks, so a record listed as restorable is one Undo acts on.
@property (readonly) BOOL canRestore;
/// YES when the payload's "removal" says the thing was deleted, MMRemoval.h. It says so only once the thing is gone:
/// a record that failed, or a Wrap Up part whose item still waits in the staging folder, says NO. MinMacs no longer deletes at once,
/// so only a record an older MinMacs wrote under Smart or Delete says so. A merged worktree deleted under Smart can still
/// be restored, since git holds it. Anything else deleted cannot.
@property (readonly) BOOL deletedNow;
/// Why this record cannot be read, or nil: a field MinMacs acts on has another shape than MinMacs writes, such as a
/// "staged" that is no list or a time that is no number. Such a record is never acted on: restore refuses it, and
/// recovery and the sweep of MMRemoval.h skip its Wrap Up and name it once in the log. A damaged "owner" is not
/// counted here: it reads as no owner. A "kind", "state" or "parentRid" that is no text is damage too, and so is a
/// state that is none of the four MinMacs writes.
@property (readonly, copy) NSString *damage;
/// Why what this record moved aside cannot be moved back, or nil: its body, or its "staged" or "trashed" list, cannot
/// be read. A record whose damage lies elsewhere, such as in its "deleted" list, still has those items moved back by
/// -[MMUndo moveBackOnly:], and is acted on in no other way.
@property (readonly, copy) NSString *moveDamage;
/// YES when the record names a state that is no text, or text that is none of the four MinMacs writes. Such a record
/// reads as pending, and is damage too: whether it had ended cannot be told.
@property (readonly) BOOL stateUnread;
/// The record one row of the log holds, read as -recent: reads it. parts says whether a part names it as its Wrap Up,
/// which decides canRestore for a Wrap Up. For a reader of the log's rows, such as the menu window's log.
+ (instancetype)fromBody:(NSDictionary *)body hasParts:(BOOL)parts;
@end

/// P52. The one undo engine for every expert.
@interface MMUndo : NSObject
+ (instancetype)shared;
/// Writes a pending record and returns it, or nil if it could not be written. Called before the action starts.
/// parent is the rid of a Wrap Up record, or nil. A Wrap Up is one record with a part for each action in it.
- (MMUndoRecord *)begin:(NSString *)expert kind:(NSString *)kind finding:(NSString *)findingID subject:(NSString *)subject
                    why:(NSString *)why by:(NSString *)by parent:(NSString *)parent payload:(NSDictionary *)payload;
/// Adds to the payload of a pending record, such as the trashed URL once it is known.
- (void)note:(MMUndoRecord *)record payload:(NSDictionary *)more;
/// Writes the complete payload, including removal of keys from a previous note.
- (void)replacePayload:(NSDictionary *)payload forRecord:(MMUndoRecord *)record;
/// Returns whether the final record was committed.
- (BOOL)finish:(MMUndoRecord *)record ok:(BOOL)ok freed:(int64_t)bytes error:(NSString *)error;
/// Moves item to the Trash with NSFileManager trashItemAtURL and notes where it went. It deletes nothing: MMTrashPurge.h
/// deletes it from there once its undo window passed.
/// With MINMACS_HOME set it moves item into MMTrashFolder() instead, so a test never touches the person's Trash.
- (NSURL *)trash:(NSURL *)item record:(MMUndoRecord *)record error:(NSError **)error;
/// The same, only while the item is the one asked names, MMRemovalAskedIdentity, with nil for the item there now. The
/// item and its folder are held open across the move. The system's call takes a name, so what went is looked at right
/// after it: another item that took the name goes back, and the error says the item changed.
/// macOS may refuse that look without Full Disk Access. The held item then says where it lies, MMRemovalWhatWent, and the
/// record names it as it does after a look, so an Undo brings it back once the Trash can be looked in.
/// nil with *error whenever no Undo would bring the item back: it is at its old place, or the error says where it is.
/// When the record or MinMacs's own list cannot be written after the move, as on a full disk, the item goes back.
- (NSURL *)trash:(NSURL *)item asked:(NSDictionary *)asked record:(MMUndoRecord *)record error:(NSError **)error;
- (NSURL *)trash:(NSURL *)item checked:(MMClutterTrashCheck *)check record:(MMUndoRecord *)record error:(NSError **)error;
/// A temp-folder family's members, all in one folder, to the Trash as one folder, so 45,000 empty folders are one
/// item in the Trash and one entry in MinMacs's list and the record, not 45,000. A new empty folder named name is made
/// beside them and goes to the Trash as -trash: sends an item, through MinMacs's own list. The record's "held" then
/// names that folder, {from, to, ino, dev, vol}, and every member by name and inode, in a committed row before the
/// first one moves. The plan can be used for Undo if the clean stops before it can write its final record. Each
/// member then moves into the folder in the Trash with one rename that never replaces anything, only when it is still
/// the file the record names; one on another volume than the Trash fails the rename and is never copied. One that cannot is left where it is and named in refused.
/// The record's list is written again with only what went. Returns how many went.
/// -restore: and -moveBackOnly: move each member back from that folder to its old name, the very file only and never
/// over something there, once the folder passes the checks a "trashed" entry passes. The empty folder stays in the
/// Trash, and nothing is deleted.
- (NSInteger)trashMembers:(NSArray<NSString *> *)paths checked:(NSDictionary<NSString *, MMClutterTrashCheck *> *)checks
                 asFolder:(NSString *)name record:(MMUndoRecord *)record
                  refused:(NSMutableArray<NSString *> *)refused error:(NSError **)error;
/// P52. `git bundle create` of every commit in the worktree that is on no remote, into <expert>/bundles/<rid>.bundle.
/// Returns the bundle path, or nil with *error. An action that needs a bundle does not run without one.
- (NSString *)bundle:(NSString *)worktree record:(MMUndoRecord *)record error:(NSString **)error;
/// The recovery folder. Copies each file, a path relative to root, into <expert>/recovery/<rid>/ and notes them.
/// For files an action would lose that the Trash does not hold, such as a worktree's ignored .env.local.
/// File size never excludes an entry. A folder that holds a pipe, a socket
/// or a device, or whose whole copy failed, is copied one entry at a time: each plain file and symlink is saved by
/// itself, and the payload names each entry that was not saved by its own path. Returns the folder, or nil with *error.
- (NSString *)recover:(NSArray<NSString *> *)files from:(NSString *)root record:(MMUndoRecord *)record
                error:(NSString **)error;
/// Reads files in a staged checkout and records where they belong after Undo. Each plain file is held by a hard link
/// where the recovery folder shares its volume, as -linkTracked: holds tracked files, and copied where it does not,
/// issue #305. A folder is saved entry by entry, and the payload names each entry.
- (NSString *)recover:(NSArray<NSString *> *)files from:(NSString *)root restoreTo:(NSString *)original
               record:(MMUndoRecord *)record error:(NSString **)error;
/// Hold the original inodes of tracked files while Git removes their checkout names. Requires the same volume.
- (BOOL)linkTracked:(NSArray<NSString *> *)files from:(NSString *)root record:(MMUndoRecord *)record;
/// Undoes a done record: restarts, moves back from the Trash, recreates a worktree from its bundle,
/// and copies back what the recovery folder holds.
/// An interrupted family clean uses its committed member list to move back what reached the Trash.
/// A family's member that can never come back, as one that is neither in the folder in the Trash nor at its old
/// path, does not hold the record open: once the rest is back the record is restored and the answer names each such
/// member and why. A family record is restored only under its own lock, refused while its clean or another Undo of
/// it runs.
/// A Wrap Up record restores each of its parts, newest first. A tool command's record cannot be restored.
/// Returns nil on success, else the problem in words.
- (NSString *)restore:(NSString *)rid;
/// On startup, verify already-launched servers without starting any command. Runs off main.
- (void)resumeRestartAttempts;
/// Only what the record moved aside goes back: its "staged", "trashed" and "held" items, each as restore moves them. Unlike
/// restore it also runs for a record with a damaged field, as long as -[MMUndoRecord moveDamage] is nil, and it never
/// deletes, restarts, recreates or copies anything. A record whose every item is back is marked restored.
/// Returns nil, or what is not back, in words.
- (NSString *)moveBackOnly:(NSString *)rid;
/// Moves each {from, to, ino, vol} back from to, its place in the Trash or in MinMacs's staging folder, to from. Each
/// item on its own, only the very file that was moved away, MMFileIsEntry, and never over something at from. place
/// names where it waits, for the words. Returns nil when every item is back, else what is not, in words.
/// A look at its place that is refused, as without Full Disk Access, says so and never that the item is gone.
/// It does not ask where to lies. restore and moveBackOnly ask first, issue #70: a "trashed" entry goes back only
/// from directly in a Trash, MMPathLiesInTrash, and only when it says which file it is. A "staged" one goes back
/// only from the staging folder MinMacs made for the record's Wrap Up, and only to the old path that folder's own
/// list holds for it, MMRemovalStagedEntryWhyNot. An entry that fails stays where it is and is reported. restore
/// asks every entry before it does anything else, and one refusal stops it. Any other caller asks too.
- (NSString *)moveBack:(NSArray<NSDictionary *> *)items from:(NSString *)place;
- (NSArray<MMUndoRecord *> *)recent:(NSString *)expert limit:(NSUInteger)limit;   // newest first, expert nil means all
- (MMUndoRecord *)record:(NSString *)rid;
@end

#if defined(MM_TESTS) || defined(MM_RESTART_TESTS)
void MMSetRestartTestTimeout(NSTimeInterval seconds);
void MMSetRestartBeforeReleaseForTest(dispatch_block_t block);
#endif
#ifdef MM_TESTS
NSString *MMUndoTailForTests(NSString *s, NSUInteger max);   // the tail of git and tool output kept in a record
#endif

#pragma mark The one checked reader

/// Every field Act reads from a record goes through these. A record comes from disk, so any field may have another
/// shape than MinMacs wrote. A value of the wrong type reads as absent, nil or NO, and never raises.
/// from is a payload, a body or an entry of a list. Anything that is no dictionary has no fields.
NSString *MMRecordString(id from, NSString *key);
NSNumber *MMRecordNumber(id from, NSString *key);                  // a number, never a boolean
BOOL MMRecordFlag(id from, NSString *key);                         // YES only for a boolean that is true
BOOL MMRecordIsFlag(id from, NSString *key);                       // YES for a boolean, true or false
BOOL MMRecordHas(id from, NSString *key);                          // YES when the key holds anything, of any type
NSDictionary *MMRecordDict(id from, NSString *key);
NSArray<NSDictionary *> *MMRecordList(id from, NSString *key);     // a list, with only its dictionaries
NSArray<NSString *> *MMRecordStrings(id from, NSString *key);      // a list, with only its strings
/// What a payload names in the Trash: its "trashed" entries, and the folder of a family's members, "held", as one more
/// entry {from, to, ino, dev, vol}. For whoever asks what a record sent there. The members come back through "held".
NSArray<NSDictionary *> *MMRecordTrashed(id payload);

/// The very file at path, for a "staged" or "trashed" entry: {ino, vol, dev}. vol is the UUID of the volume that
/// holds it, which stays the same across a replug or a restart. The device number does not, so it is kept only to
/// say the entry knew its file. A symlink is named, never followed. nil when nothing is there.
NSDictionary *MMFileIdentity(NSString *path);
/// Whether the file at path is the one the entry names: 1 yes, 0 another file or nothing, -1 the entry does not say.
/// The inode must match. With "vol" the volume's UUID must match too. An entry with "dev" and no "vol", as one
/// build wrote them, is matched by its inode alone at that path. An entry with neither does not say.
int MMFileIsEntry(NSString *path, NSDictionary *entry);
/// The same, and *uuidUnread YES when it answers 0 only because the UUID of the volume that holds path cannot be read
/// now: then MinMacs cannot tell it is the same file, so it counts as not, and the words say why. An entry with no
/// UUID, written on a volume that has none, is matched by its inode alone at that path.
int MMFileIsEntryCheck(NSString *path, NSDictionary *entry, BOOL *uuidUnread);

/// A payload key whose restore an expert does, such as MinMacs's "reopen", which opens closed tabs again through its
/// tab bridge. -[MMUndo restore:] of a done record that holds key calls the block with the value, after its own steps,
/// and a record that holds only such a key can be restored. The block runs on the restoring queue, never on main, and
/// returns nil or the problem in words. A part whose payload has "restoreLast" set comes back after the other parts
/// of its Wrap Up, so tabs reopen once their servers run again.
void MMUndoRestoreKey(NSString *key, NSString *(^)(id value));

/// The Trash as a rule on strings: YES when the real path lies directly in the person's Trash, <home>/.Trash, or in
/// their Trash on another volume, /Volumes/<volume>/.Trashes/<uid>. With testTrash given, the Trash of a test run,
/// only directly in that. A folder that is merely named .Trash somewhere else is no Trash.
BOOL MMPathLiesInTrash(NSString *real, NSString *home, uid_t uid, NSString *testTrash);

/// The Trash of a test run: <MINMACS_HOME>/Trash when MINMACS_HOME is set, else nil for the real Trash.
/// -[MMUndo trash:record:error:] moves items there, and restore moves them back from there.
NSString *MMTrashFolder(void);

/// Issue #74. MinMacs's own list of what record rid sent to the Trash, <support>/core/trashed/<rid>.json, in
/// MMRemovalTrashList.m. -[MMUndo trash:record:error:] writes an entry before the move, with to nil, from and the
/// identity at from, and again after it, with to and the identity in the Trash. Returns the identity the list now holds
/// for it, which the record's entry takes too, or nil when the list could not be written or something MinMacs did not
/// write holds its name, which is never written over.
NSDictionary *MMRemovalTrashListNote(NSString *rid, NSString *from, NSString *to, NSDictionary *identity);
/// Takes the entry for from and to out of rid's list: one written before a move that did not happen, to nil, or one
/// whose item is back at from, so a record written again never takes the same file out of the Trash a second time.
void MMRemovalTrashListDrop(NSString *rid, NSString *from, NSString *to);
/// Why the "trashed" entry of record rid is not one MinMacs's own list names, or nil when it is: the same from and to,
/// and the same file by inode and volume UUID. A record names a file in the Trash; this list says MinMacs put it there.
/// When the list's folder, core/trashed, is a link, not a folder or another user's, the words name that folder and why,
/// issue #113, never that the list does not name the entry.
NSString *MMRemovalTrashListWhyNot(NSString *rid, NSDictionary *entry);
/// The words a move to the Trash fails with when that list cannot be written: the item stays where it is.
extern NSString *const MMRemovalTrashListUnwritten;
/// Before a run moves anything to the Trash: nil when MinMacs can write that list now, made 0700 when it is not there
/// yet, else why not, MMRemovalTrashListUnwritten: a folder that is a link, another user's, or whose mode or volume
/// refuses the list's writes, as a core/ at 0600 did. A run that gets a why moves none of its
/// items, and says so once, rather than trying each. Any queue but main.
NSString *MMRemovalTrashListCannot(void);
/// The one notice of a run that moved none of paths to the Trash, since MMRemovalTrashListCannot gave a why:
/// "Could Not Move 169 Groups to the Trash. MinMacs could not write its own list of what it sends to the Trash, so
/// they stay where they are." A group is a family, a path with a * in its name; anything else is a leftover. run names
/// the run in the text, "Fix Everything" or the rule of a mode pass. Any queue.
void MMNoticeTrashUnwritten(NSString *expert, NSArray<NSString *> *paths, NSString *run);
/// Every entry of rid's list, for MMRemovalTrashStranded, issue #113: an empty list when it has none, or nil, and
/// *unread YES, when something is there that is not a list MinMacs wrote, or one of its entries is not one MinMacs
/// writes: an old path or a Trash path that is no real path, or no inode. Then nothing in it is believed.
NSArray<NSDictionary *> *MMRemovalTrashListItems(NSString *rid, BOOL *unread);
/// The rid of every list in that folder, sorted, or none when the folder is not one of this user's.
NSArray<NSString *> *MMRemovalTrashListRids(void);
/// Adds marks to the entry for from and to, such as {"purged": time} once Act/MMTrashPurge.h deleted it, or
/// {"purgeSkipped": why} once its identity no longer held, so it is never tried again. Never changes from, to, the
/// identity or the time it moved. NO when the list has no such entry or cannot be written.
BOOL MMRemovalTrashListMark(NSString *rid, NSString *from, NSString *to, NSDictionary *marks);
/// Takes marks, by key, off that entry again. The same rules and the same answer.
BOOL MMRemovalTrashListUnmark(NSString *rid, NSString *from, NSString *to, NSArray<NSString *> *marks);

/// P53. A tool's own cleanup command, run first in its dry-run form.
/// New code. uv says direct edits to its cache are never safe, and Go's module cache is read-only on this Mac.
/// Decision 1 lists the commands: `xcrun simctl`, `brew cleanup`, `pnpm store prune`, `docker system prune`.
@interface MMToolCommand : NSObject
@property (readonly, copy) NSString *tool, *path;       // the row id and the resolved binary
@property (readonly) NSArray<NSString *> *args, *dryRunArgs;
@property (readonly) NSDictionary<NSString *, NSString *> *env;
@property (readonly) NSTimeInterval timeout;
+ (instancetype)tool:(NSString *)tool path:(NSString *)path args:(NSArray<NSString *> *)args
          dryRunArgs:(NSArray<NSString *> *)dryRunArgs env:(NSDictionary<NSString *, NSString *> *)env;
/// dryRunArgs nil means the tool has no dry-run form, such as `docker system prune`.
/// Runs the dry-run form and returns its output, or nil with *error. With no dry-run form it returns nil and
/// leaves *error nil.
- (NSString *)dryRun:(NSString **)error;
/// Runs the dry run, keeps its output in record's payload, then runs the command. NO when either part failed.
/// With no dry-run form the payload keeps the full command line in place of the dry-run output.
- (BOOL)runWithRecord:(MMUndoRecord *)record output:(NSString **)output error:(NSString **)error;
@end
