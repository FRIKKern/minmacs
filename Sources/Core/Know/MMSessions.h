// Agent sessions and agent events. Patterns P19 to P22 and P64 of SYNTHESIS.md sections 1.3 and 1.9.
// No hooks are installed in 2.0, decision 11. Status files, cmux events and Codex's SQLite cover Claude Code and Codex.
#import <Foundation/Foundation.h>

/// P19. One agent session, from any agent.
@interface MMSession : NSObject
@property (readonly, copy) NSString *agent;             // registry harnessID: claude-code, codex, pi, cursor
@property (readonly, copy) NSString *sessionID, *title, *cwd, *branch, *transcript;
@property (readonly) NSDate *started, *lastActive;
@property (readonly) pid_t pid;                         // 0 when no process runs it now
@property (readonly) uint64_t pidStart;                  // start time in seconds of that process, or 0
/// P20. Claude Code's live status from ~/.claude/sessions/<pid>.json: "busy", "waiting", "idle" or "shell", nil when
/// there is no file or its pid no longer runs with the start time the file names. TESTS.md question 9: "shell" is no
/// turn while a background shell runs, so it counts as idle. The file is undocumented.
/// P21. For Codex, the status of the thread's newest turn, such as "inProgress" or "completed".
@property (readonly, copy) NSString *liveStatus;
/// YES while liveStatus says a turn runs: busy, waiting or inProgress. "shell" is not working.
@property (readonly) BOOL stillWorking;
/// Claude Code only, from the transcript's tail that the title is read from, nil for other agents: what it did in the
/// hour before its newest line. The time of each tool use, and each file an edit tool wrote with when it last did.
/// activityFrom is the time of the tail's first whole line when the tail is not the whole file: nothing before it
/// was read, so a count over a span that starts earlier is a count since then. nil when the whole file was read.
@property (readonly, copy) NSArray<NSNumber *> *toolUseTimes;
@property (readonly, copy) NSDictionary<NSString *, NSNumber *> *edits;
@property (readonly) NSDate *activityFrom;
@end

/// P19, P20 and P21. One index of every session for every folder, built in one pass and refreshed by FSEvents.
/// Starts from Sessions in WF Trees.m:545.
/// P20 reads ~/.claude/sessions and ~/.claude/projects, both under $CLAUDE_CONFIG_DIR when it is set.
/// P21 reads Codex's state_5.sqlite and thread_history_1.sqlite under $CODEX_HOME, read-only. TESTS.md question 10:
/// mode=ro when the -shm file exists, which means Codex has the file open, and immutable=1 when it does not,
/// because a read-only connection cannot create the -shm file and nothing writes then.
/// Issue #114: SQLite reads each Codex file only through a descriptor opened with O_NONBLOCK and no links followed,
/// once fstat says it is a regular file of this user's, so nothing swapped in after the check is read and no pipe waits.
/// It never walks the rollout folders and never writes Codex's notify setting.
/// pi sessions come from $PI_CODING_AGENT_SESSION_DIR, $PI_CODING_AGENT_DIR/sessions or ~/.pi/agent/sessions.
/// How long a transcript that only grew keeps the facts of its last parse: a minute, and 15 seconds while someone
/// looks, MMSomeoneLooks, decision D11. Its last write comes from its modification time at every read.
NSTimeInterval MMSessionsGrownParseEvery(void);

/// How long a refresh waits for its read: 2 seconds once startWatching ran, as in the app, 20 in the CLI.
NSTimeInterval MMSessionsReadWait(BOOL watching);

/// Why the last read could not read a harness's sessions, in plain words such as "its folder is in Documents", or nil
/// when it read them or there were none to read. harness: claude-code, codex or pi. Memory only: it opens nothing, so
/// an agent's story asks it on any queue, issue #183, and tells a session it could not read from one it never had.
NSString *MMSessionsUnreadWhy(NSString *harness);
#ifdef MM_TESTS
/// Compiled only with -DMM_TESTS. Sets what MMSessionsUnreadWhy answers for harness until the next read sets it.
void MMSessionsSetUnreadWhy(NSString *harness, NSString *why);
#endif
#ifdef MM_TESTS
/// Compiled only with -DMM_TESTS. hook runs on the read queue before each folder or file a read opens, so a check
/// can hold one there as macOS holds an open() for a prompt. nil removes it.
void MMSessionsUseOpenHook(void (^)(NSString *path));
#endif

@interface MMSessions : NSObject
+ (instancetype)shared;
/// The graph queue calls this. Issue #52: once startWatching ran, it reads the folders again only
/// when FSEvents saw a change under them, when a live status file's process ended, or after a minute.
/// Before startWatching, as in the CLI and the tools, every call reads them.
/// The read runs on MMQueue(@"core", @"sessions.read"), and the caller waits for it at most MMSessionsReadWait: an
/// open() that macOS holds for a privacy prompt holds up only the read, never the graph or the socket, D3. A caller
/// that comes while a read is under way joins it. A read that ended after its callers stopped waiting posts
/// MMSessionsDidChangeNotification, so Core builds with what it found.
/// A folder on a removable or network volume, or in Desktop, Documents, Downloads or iCloud Drive, is read only
/// with Full Disk Access, MMBackgroundReadWhyNot in Senses/MMVolumes.h.
- (void)refresh;
/// Reads every folder and database now, for fresh facts, with the same bounded wait.
- (void)refreshAll;
/// One FSEvents stream over Claude Code's, Codex's and pi's folders. A change posts MMSessionsDidChangeNotification.
/// A missing folder is watched from the nearest folder above it, but never from the home folder or above.
/// Such a folder costs a stat on each refresh, and the watch starts again once it exists.
- (void)startWatching;
- (void)stopWatching;
/// How many refresh calls read the folders, and how many found nothing new and returned at once.
@property (readonly) NSUInteger readCount, skipCount;
- (NSArray<MMSession *> *)all;
- (MMSession *)latestIn:(NSString *)folder;             // the newest session whose cwd is folder or inside it
- (MMSession *)openAt:(NSDate *)t inFolders:(NSArray<NSString *> *)folders;
- (MMSession *)forPid:(pid_t)pid;
- (MMSession *)withID:(NSString *)sessionID;
@end

/// Hermes Agent's running turns: the pid in each unexpired row of session_turn_leases, in state.db under HERMES_HOME
/// (else ~/.hermes) and in each profiles/*/state.db. Read-only, holder and expires_at only. Kept 2 seconds. Any queue.
NSSet<NSNumber *> *MMHermesTurnPids(void);

/// Posted on the sessions watch queue after FSEvents saw a change in a session folder. Core asks for a rebuild.
extern NSNotificationName const MMSessionsDidChangeNotification;
/// In the post's userInfo: @YES when every change was inside Claude Code's projects folder, its transcripts, and no
/// event was dropped. Issue #52: Core then leaves the change to the next pass's build, at most 30 seconds apart.
extern NSString *const MMSessionsTranscriptsOnlyKey;

/// P22. One agent event, kept small: the event name, session id, cwd, parent pid and time. Nothing else is kept.
@interface MMAgentEvent : NSObject
@property (readonly, copy) NSString *agent, *event, *sessionID, *cwd;   // event: "Stop", "UserPromptSubmit", ...
@property (readonly) pid_t ppid;
@property (readonly) NSDate *at;
@end

/// P22. The one reader of agent events: `cmux events --category agent --cursor-file ... --reconnect`,
/// with its cursor in Store/cmux.cursor, plus the spool in Store/events/*.jsonl.
/// New code. It replaces the 2 MB tail of workstream.jsonl that MM Hosts.m:142-238 reads.
@interface MMAgentEvents : NSObject
+ (instancetype)shared;
/// A no-op when cmux is not installed, when cmux is not in automation mode, or when the flag is off.
/// Phase 1 keeps the reader behind the pref core.cmuxEvents or MINMACS_CMUX_EVENTS=1. MINMACS_CMUX names the CLI.
- (void)start;
- (void)stop;                                           // ends the cmux child this object started
@property (readonly, copy) NSString *unavailableReason; // why start did nothing, for a dimmed reason; nil while it reads
/// block runs on MMQueue(@"core", @"events"). Returns a token for -stopObserving:.
- (id)observe:(void (^)(MMAgentEvent *event))block;
- (void)stopObserving:(id)token;
@end

/// P64. The body of `minmacs hook <agent>`: reads the hook payload on stdin, appends at most 512 bytes to the spool
/// and sends one datagram to the app. It always returns 0, so a hook never blocks the agent.
/// New code. No verb calls it in 2.0, because no hooks ship. It is here so opt-in hooks can come later.
int MMHookIngest(NSString *agent, NSFileHandle *input);
