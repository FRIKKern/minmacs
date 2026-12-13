// MMSessions and MMAgentEvents, patterns P19 to P22. P64, MMHookIngest, stays a declaration: no hooks ship, decision 11.
// The index starts from Sessions in WorkForest's Trees.m and the session reads in LocoHost's Intel.m.
// New in 2.0: Claude Code's status files, TESTS.md question 9, and Codex's SQLite, question 10, in place of
// walking 30 days of rollout folders. cmux events follow research track E and TESTS.md question 8.
#import "Core/Know/MMSessions.h"
#import "Core/Runtime/MMRuntime.h"
#import "Core/Store/MMStore.h"
#import "Core/Know/MMFactCache.h"
#import "Core/Runtime/MMStall.h"
#import "Core/Senses/MMVolumes.h"
#import <sqlite3.h>
#import <sys/sysctl.h>
#import <time.h>
#import <dirent.h>
#import <os/lock.h>
#import <sys/stat.h>
#import <CoreServices/CoreServices.h>
#import <stdatomic.h>
#include <errno.h>
#include <unistd.h>


static const NSTimeInterval kSessionWindow = 30 * 86400;   // older transcripts are left out, as WorkForest does

@interface MMFactCache (MMKnowSave)
- (void)save;
@end

@interface MMSession ()
@property (readwrite, copy) NSString *agent, *sessionID, *title, *cwd, *branch, *transcript, *liveStatus;
@property (readwrite) NSDate *started, *lastActive;
@property (readwrite) pid_t pid;
@property (readwrite) uint64_t pidStart;
@property (readwrite, copy) NSArray<NSNumber *> *toolUseTimes;
@property (readwrite, copy) NSDictionary<NSString *, NSNumber *> *edits;
@property (readwrite) NSDate *activityFrom;
@end

@implementation MMSession
- (BOOL)stillWorking {
    return [@[@"busy", @"waiting", @"inProgress"] containsObject:self.liveStatus ?: @""];
}
@end

#pragma mark Helpers

/// One variable, through getenv: NSProcessInfo.environment builds the whole environment anew at every call, which was a
/// sixth of a session read, issue #52. getenv sees what setenv set, as the environment does.
static NSString *EnvVar(const char *name) { const char *v = getenv(name); return v ? @(v) : nil; }
/// MINMACS_CMUX counts only in a test home (MINMACS_HOME set), so the shipped app never runs a stray program for cmux.
static NSString *FakeCmux(void) { return EnvVar("MINMACS_HOME").length && EnvVar("MINMACS_CMUX").length ? EnvVar("MINMACS_CMUX") : nil; }

static NSString *ClaudeDir(void) {
    NSString *d = EnvVar("CLAUDE_CONFIG_DIR");
    return d.length ? d : [NSHomeDirectory() stringByAppendingPathComponent:@".claude"];
}
static NSString *CodexDir(void) {
    NSString *d = EnvVar("CODEX_HOME");
    return d.length ? d : [NSHomeDirectory() stringByAppendingPathComponent:@".codex"];
}
/// pi's own variables: PI_CODING_AGENT_SESSION_DIR, else PI_CODING_AGENT_DIR/sessions, else ~/.pi/agent/sessions.
static NSString *PiSessionsDir(void) {
    NSString *s = EnvVar("PI_CODING_AGENT_SESSION_DIR");
    if (s.length) return s;
    NSString *a = EnvVar("PI_CODING_AGENT_DIR");
    return [a.length ? a : [NSHomeDirectory() stringByAppendingPathComponent:@".pi/agent"] stringByAppendingPathComponent:@"sessions"];
}

/// Issue #96: every session file is read through MMReadPlain, so one that is a named pipe, a socket or a device is
/// no session file. NSFileHandle's open of a pipe waited for a writer, and held every refresh behind it.
static NSData *Head(NSString *path, NSUInteger max) { return MMReadPlain(path, max, MMPlainHead); }

/// The last bytes of a file, for keys an agent appends late, such as Claude Code's aiTitle.
static NSData *Tail(NSString *path, NSUInteger max) { return MMReadPlain(path, max, MMPlainTail); }

/// A status file is a few hundred bytes. One past this is no status file of Claude Code's.
static const NSUInteger kStatusFileMax = 1024 * 1024;

/// YES when path is a plain file, or a link to one. SQLite opens its files with no O_NONBLOCK, so a database, or its
/// -wal, -shm or -journal file, that is a named pipe would hold the open for ever: such a database is not opened at all.
/// For the Codex databases this is the early answer only: GuardedOpen checks what SQLite really opens, issue #114.
static BOOL PlainOrMissing(NSString *path, BOOL *exists) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) { if (exists) *exists = NO; return errno == ENOENT; }
    if (exists) *exists = YES;
    return S_ISREG(st.st_mode);
}

/// memmem with a Horspool skip. Every needle here starts with a quote, which JSON holds every few bytes, and libc's
/// memmem stops at each one, so a 512 KB tail took about 1 ms; this one skips by the needle's length, issue #52.
static const char *Find(const char *h, size_t hn, const char *n, size_t nn) {
    if (!nn || hn < nn) return NULL;
    if (nn < 4) return memmem(h, hn, n, nn);
    size_t skip[256];
    for (int i = 0; i < 256; i++) skip[i] = nn;
    for (size_t i = 0; i + 1 < nn; i++) skip[(unsigned char)n[i]] = nn - 1 - i;
    const unsigned char last = (unsigned char)n[nn - 1];
    for (size_t i = 0; i + nn <= hn; ) {
        unsigned char c = (unsigned char)h[i + nn - 1];
        if (c == last && !memcmp(h + i, n, nn - 1)) return h + i;
        i += skip[c];
    }
    return NULL;
}

static NSDictionary *Dict(id value) { return [value isKindOfClass:NSDictionary.class] ? value : nil; }

static NSDictionary *JSONLine(const char *line, const char *end) {
    if (line == end) return nil;
    NSData *bytes = [NSData dataWithBytesNoCopy:(void *)line length:(NSUInteger)(end - line) freeWhenDone:NO];
    return Dict([NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil]);
}

/// The form every agent writes, 2026-11-24T21:47:01.123Z or with an offset, read with timegm. NSISO8601DateFormatter
/// goes through ICU at about 20 us a call, and the tail of a transcript asks once for each line with a tool use.
/// NO for any other form, which the formatter reads.
static BOOL FastISO(NSString *s, double *out) {
    char b[40];
    if (s.length < 20 || s.length >= sizeof b || ![s getCString:b maxLength:sizeof b encoding:NSASCIIStringEncoding]) return NO;
    size_t n = strlen(b);
    if (n != s.length) return NO;
    int v[6]; const int at[6] = {0, 5, 8, 11, 14, 17}, len[6] = {4, 2, 2, 2, 2, 2};
    if (b[4] != '-' || b[7] != '-' || (b[10] != 'T' && b[10] != 't') || b[13] != ':' || b[16] != ':') return NO;
    for (int i = 0; i < 6; i++) {
        v[i] = 0;
        for (int j = 0; j < len[i]; j++) { char c = b[at[i] + j]; if (c < '0' || c > '9') return NO; v[i] = v[i] * 10 + (c - '0'); }
    }
    if (v[1] < 1 || v[1] > 12 || v[2] < 1 || v[2] > 31 || v[3] > 23 || v[4] > 59 || v[5] > 59) return NO;
    size_t i = 19;
    // Milliseconds, as the formatter keeps them: further digits are dropped.
    double frac = 0;
    if (i < n && b[i] == '.') {
        if (++i >= n || b[i] < '0' || b[i] > '9') return NO;
        int ms = 0, digits = 0;
        for (; i < n && b[i] >= '0' && b[i] <= '9'; i++, digits++) if (digits < 3) ms = ms * 10 + (b[i] - '0');
        for (int k = digits; k < 3; k++) ms *= 10;
        frac = ms / 1000.0;
    }
    int offset = 0;
    if (i < n && (b[i] == 'Z' || b[i] == 'z') && i + 1 == n) i++;
    else if (i + 6 == n && (b[i] == '+' || b[i] == '-') && b[i + 3] == ':') {
        for (int k = 1; k < 6; k++) if (k != 3 && (b[i + k] < '0' || b[i + k] > '9')) return NO;
        int h = (b[i + 1] - '0') * 10 + (b[i + 2] - '0'), m = (b[i + 4] - '0') * 10 + (b[i + 5] - '0');
        if (h > 23 || m > 59) return NO;
        offset = (b[i] == '-' ? -1 : 1) * (h * 3600 + m * 60);
        i += 6;
    } else return NO;
    // A day past the month's end, such as 02-30, is the formatter's.
    static const int kDays[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    BOOL leap = (v[0] % 4 == 0 && v[0] % 100 != 0) || v[0] % 400 == 0;
    if (v[2] > kDays[v[1] - 1] + (v[1] == 2 && leap)) return NO;
    // The days since 1970-01-01 by the civil calendar, as timegm counts them, with no time zone read: timegm checked
    // the zone with notify_check_tz on every call, a third of a session read with agents at work, issue #52.
    int64_t y = v[0] - (v[1] <= 2), era = (y >= 0 ? y : y - 399) / 400, yoe = y - era * 400;
    int64_t doy = (153 * (v[1] + (v[1] > 2 ? -3 : 9)) + 2) / 5 + v[2] - 1, doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    int64_t days = era * 146097 + doe - 719468;
    *out = (double)(days * 86400 + v[3] * 3600 + v[4] * 60 + v[5]) - offset + frac;
    return YES;
}

static NSDate *ISODate(NSString *s) {
    double fast;
    if (s && FastISO(s, &fast)) return [NSDate dateWithTimeIntervalSince1970:fast];
    static NSISO8601DateFormatter *f, *g; static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSISO8601DateFormatter new];
        f.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
        g = [NSISO8601DateFormatter new];
    });
    return s ? ([f dateFromString:s] ?: [g dateFromString:s]) : nil;
}

static BOOL Number(id v) {
    return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID() && isfinite([v doubleValue]);
}
static NSDate *Millis(id v) { return Number(v) && [v doubleValue] > 0 ? [NSDate dateWithTimeIntervalSince1970:[v doubleValue] / 1000] : nil; }
static NSString *Str(id v) { return [v isKindOfClass:NSString.class] && [v length] ? v : nil; }

static pid_t FilePid(NSString *s) {
    if (!s.length || s.length > 10) return 0;
    uint64_t pid = 0;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c < '0' || c > '9') return 0;
        pid = pid * 10 + c - '0';
    }
    return pid > 1 && pid <= INT_MAX ? (pid_t)pid : 0;
}

static pid_t JSONPid(id value) {
    if (!Number(value)) return 0;
    double pid = [value doubleValue];
    return pid > 1 && pid <= INT_MAX && floor(pid) == pid ? (pid_t)pid : 0;
}

/// The start time of a running pid in seconds, from the process table. 0 when no such process runs.
static uint64_t StartSec(pid_t pid) {
    struct kinfo_proc k; size_t len = sizeof k;
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    if (pid <= 0 || sysctl(mib, 4, &k, &len, NULL, 0) != 0 || len != sizeof k || k.kp_proc.p_pid != pid) return 0;
    return (uint64_t)k.kp_proc.p_starttime.tv_sec;
}

/// procStart as Claude Code writes it, such as "Wed Oct 21 09:13:03 2026". The files on this Mac hold UTC: a session
/// that ps shows starting at 11:13:03 local time, UTC+2, holds 09:13:03. utc picks the reading. 0 when it does not parse.
static uint64_t ParseProcStart(NSString *s, BOOL utc) {
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    const char *text = s.UTF8String;
    if (!text || strlen(text) != [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) return 0;
    struct tm tm; memset(&tm, 0, sizeof tm);
    const char *end = strptime(text, "%a %b %d %H:%M:%S %Y", &tm);
    if (!end || *end) return 0;
    tm.tm_isdst = -1;
    time_t t = utc ? timegm(&tm) : mktime(&tm);
    return t > 0 ? (uint64_t)t : 0;
}

/// YES when procStart names the process that runs now, read as UTC or as local time, within a second.
static BOOL SameStart(uint64_t running, id rawStart) {
    if (!running) return NO;
    if (!rawStart) return YES;   // Older status files name a pid without a start time.
    NSString *procStart = Str(rawStart);
    if (!procStart) return NO;
    uint64_t u = ParseProcStart(procStart, YES), l = ParseProcStart(procStart, NO);
    for (int i = 0; i < 2; i++) {
        uint64_t c = i ? l : u;
        if (c && (running > c ? running - c : c - running) <= 1) return YES;
    }
    return NO;
}

/// The modification time of path from one stat. NO when it is missing, or
/// when it is no plain file, issue #96: a named pipe, a socket or a device under a session's name is no session.
static BOOL StatOf(NSString *path, NSTimeInterval *mtime) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return NO;
    if (mtime) *mtime = st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9;
    return YES;
}

/// The read under way, so a stuck one names where it sits. Touched only on the read queue.
static MMStall *gReadStall;
#ifdef MM_TESTS
static void (^gOpenHook)(NSString *);
void MMSessionsUseOpenHook(void (^hook)(NSString *path)) { gOpenHook = [hook copy]; }
#endif

/// Called before each folder or file a read opens: the stall's path, and under MM_TESTS the check's hook.
static void Opening(NSString *path) {
    gReadStall.path = path;
#ifdef MM_TESTS
    void (^hook)(NSString *) = gOpenHook;
    if (hook) hook(path);
#endif
}

/// The names in one folder, with readdir. Hidden names are left out, as contentsOfDirectoryAtPath leaves none.
static NSArray<NSString *> *Names(NSString *dir) {
    Opening(dir);
    DIR *d = opendir(dir.fileSystemRepresentation);
    if (!d) return @[];
    NSMutableArray *out = [NSMutableArray new];
    struct dirent *e;
    while ((e = readdir(d))) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        NSString *n = [NSFileManager.defaultManager stringWithFileSystemRepresentation:e->d_name length:strlen(e->d_name)];
        if (n) [out addObject:n];
    }
    closedir(d);
    return out;
}

#pragma mark Why a harness's sessions went unread

static os_unfair_lock gUnreadLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary<NSString *, NSString *> *gUnread;

NSString *MMSessionsUnreadWhy(NSString *harness) {
    os_unfair_lock_lock(&gUnreadLock);
    NSString *why = harness ? gUnread[harness] : nil;
    os_unfair_lock_unlock(&gUnreadLock);
    return why;
}

static void SetUnread(NSString *harness, NSString *why) {
    os_unfair_lock_lock(&gUnreadLock);
    NSMutableDictionary *d = [gUnread ?: @{} mutableCopy];
    d[harness] = why;
    gUnread = d;
    os_unfair_lock_unlock(&gUnreadLock);
}

#ifdef MM_TESTS
void MMSessionsSetUnreadWhy(NSString *harness, NSString *why) { SetUnread(harness, why); }
#endif

/// Why a harness's folder, or its file, gave no sessions: guarded, a reason MMBackgroundReadWhyNot gave, or macOS
/// refusing the open. Called only when a read found none, so a read that finds sessions opens nothing more.
/// A folder that is not there is no fault: that harness is simply not used here.
static NSString *UnreadWhy(NSString *guarded, NSString *path, BOOL folder) {
    if (guarded) return [@"its folder is " stringByAppendingString:guarded];
    if (!path) return nil;
    int err = 0;
    // Record where the permission probe waits. The open hook belongs to the session read itself.
    gReadStall.path = path;
    if (folder) {
        DIR *d = opendir(path.fileSystemRepresentation);
        if (d) closedir(d); else err = errno;
    } else if (access(path.fileSystemRepresentation, R_OK) != 0) err = errno;
    if (err != EACCES && err != EPERM) return nil;
    return folder ? @"macOS did not let MinMacs open its folder" : @"macOS did not let MinMacs open its database";
}

#pragma mark Claude Code

static const NSUInteger kClaudeHeadBytes = 64 * 1024;
static const NSUInteger kTailBytes = 512 * 1024;

/// The tool names whose input names a file the agent wrote.
static BOOL EditTool(NSString *name) { return [@[@"Edit", @"Write", @"MultiEdit", @"NotebookEdit"] containsObject:name ?: @""]; }

/// Read whole JSON objects from the tail. Most lines have no tool use or title, so use the literal keys to
/// find candidates before decoding. A tool's input belongs to its own content block.
static void ClaudeTailFacts(NSData *tail, BOOL whole, NSMutableDictionary *f) {
    if (!tail.length) return;
    const char *start = tail.bytes, *end = start + tail.length, *line = start;
    if (!whole) {
        const char *nl = memchr(start, '\n', (size_t)(end - start));
        if (!nl) return;
        start = line = nl + 1;
    }
    static const char kTool[] = "\"tool_use\"", kTitle[] = "\"aiTitle\"", kTime[] = "\"timestamp\"";
    NSMutableArray<NSNumber *> *tools = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSNumber *> *edits = [NSMutableDictionary new];
    double newest = 0;
    const char *lastTimeLine = NULL;
    while (line < end) {
        const char *nl = memchr(line, '\n', (size_t)(end - line)) ?: end;
        size_t length = (size_t)(nl - line);
        BOOL tool = Find(line, length, kTool, sizeof kTool - 1) != NULL;
        BOOL title = Find(line, length, kTitle, sizeof kTitle - 1) != NULL;
        BOOL time = Find(line, length, kTime, sizeof kTime - 1) != NULL;
        if (time) lastTimeLine = line;
        if (tool || title || (time && !whole && !f[@"tailFrom"])) {
            @autoreleasepool {
                NSDictionary *j = JSONLine(line, nl);
                NSString *name = Str(j[@"aiTitle"]);
                if (name) f[@"title"] = name;
                double t = ISODate(Str(j[@"timestamp"])).timeIntervalSince1970;
                if (t > 0) {
                    if (!whole && !f[@"tailFrom"]) f[@"tailFrom"] = @(t);
                    newest = MAX(newest, t);
                    NSArray *content = Dict(j[@"message"])[@"content"];
                    if (tool && [content isKindOfClass:NSArray.class]) for (id value in content) {
                        NSDictionary *item = Dict(value);
                        if (![item[@"type"] isEqual:@"tool_use"]) continue;
                        [tools addObject:@(t)];
                        if (!EditTool(Str(item[@"name"]))) continue;
                        NSDictionary *input = Dict(item[@"input"]);
                        NSString *file = Str(input[@"file_path"]) ?: Str(input[@"notebook_path"]);
                        if (file) edits[file] = @(MAX(t, [edits[file] doubleValue]));
                    }
                }
            }
        }
        if (nl == end) break;
        line = nl + 1;
    }
    // The newest complete timestamp sets the window even when the last write was a user message.
    // A malformed or unfinished final object cannot hide the timestamp of the line before it.
    const char *lastEnd = end;
    for (line = lastTimeLine; line; ) {
        const char *nl = memchr(line, '\n', (size_t)(lastEnd - line)) ?: lastEnd;
        double t = ISODate(Str(JSONLine(line, nl)[@"timestamp"])).timeIntervalSince1970;
        if (t > 0) { newest = MAX(newest, t); break; }
        if (line == start) break;
        lastEnd = line - 1;
        line = lastEnd;
        while (line > start && line[-1] != '\n') line--;
    }
    double since = newest - 3600;
    NSMutableArray<NSNumber *> *recent = [NSMutableArray new];
    for (NSNumber *t in tools) if (t.doubleValue >= since) [recent addObject:t];
    NSMutableDictionary<NSString *, NSNumber *> *wrote = [NSMutableDictionary new];
    for (NSString *k in edits) if (edits[k].doubleValue >= since) wrote[k] = edits[k];
    f[@"toolTimes"] = recent;
    f[@"edits"] = wrote;
}

/// Close a cut object after its last complete top-level member. Decode that prefix with the same JSON parser
/// as whole records, so nested keys, escapes and malformed members are handled the same way.
static NSDictionary *ClaudeHeadPrefix(const char *line, const char *end) {
    const char *p = line;
    while (p < end && (*p == ' ' || *p == '\t' || *p == '\r')) p++;
    if (p == end || *p != '{') return nil;
    NSUInteger depth = 1;
    BOOL quoted = NO, value = NO;
    const char *memberEnd = NULL;
    for (p++; p < end; p++) {
        char c = *p;
        if (quoted) {
            if (c == '\\' && p + 1 < end) p++;
            else if (c == '"') {
                quoted = NO;
                if (depth == 1 && value) memberEnd = p + 1;
            }
        } else if (c == '"') quoted = YES;
        else if (c == '{' || c == '[') depth++;
        else if (c == '}' || c == ']') {
            if (--depth == 0) return nil;
        } else if (depth == 1 && c == ':') value = YES;
        else if (depth == 1 && c == ',') { memberEnd = p; value = NO; }
    }
    if (!memberEnd) return nil;
    NSMutableData *prefix = [NSMutableData dataWithBytes:line length:(NSUInteger)(memberEnd - line)];
    [prefix appendBytes:"}" length:1];
    return Dict([NSJSONSerialization JSONObjectWithData:prefix options:0 error:nil]);
}

/// One transcript's facts, read once per change of size or time through the fact cache.
static NSDictionary *ClaudeTranscriptFacts(NSString *path) {
    NSData *head = Head(path, kClaudeHeadBytes + 1);
    if (!head) return nil;
    NSMutableDictionary *f = [NSMutableDictionary new];
    f[@"id"] = path.lastPathComponent.stringByDeletingPathExtension;
    const char *line = head.bytes, *end = line ? line + MIN(head.length, kClaudeHeadBytes) : NULL;
    // The extra byte distinguishes a cut record from a complete line ending at the head limit.
    BOOL cut = head.length > kClaudeHeadBytes && *end != '\n';
    while (line && line < end && (!f[@"cwd"] || !f[@"branch"] || !f[@"started"])) {
        const char *nl = memchr(line, '\n', (size_t)(end - line)) ?: end;
        size_t length = (size_t)(nl - line);
        if ((!f[@"cwd"] && Find(line, length, "\"cwd\"", 5)) ||
            (!f[@"branch"] && Find(line, length, "\"gitBranch\"", 11)) ||
            (!f[@"started"] && Find(line, length, "\"timestamp\"", 11))) {
            @autoreleasepool {
                NSDictionary *j = JSONLine(line, nl);
                if (!j && cut && nl == end) j = ClaudeHeadPrefix(line, nl);
                if (!f[@"cwd"]) f[@"cwd"] = Str(j[@"cwd"]);
                if (!f[@"branch"]) f[@"branch"] = Str(j[@"gitBranch"]);
                NSDate *start = f[@"started"] ? nil : ISODate(Str(j[@"timestamp"]));
                if (start) f[@"started"] = @(start.timeIntervalSince1970);
            }
        }
        if (nl == end) break;
        line = nl + 1;
    }
    NSData *tail = Tail(path, kTailBytes + 1);
    ClaudeTailFacts(tail, tail.length <= kTailBytes, f);
    return f;
}

#pragma mark pi

/// The header line of a pi session: {"type":"session","id":...,"cwd":...,"timestamp":...}, as LocoHost's Intel reads it.
static NSDictionary *PiFacts(NSString *path) {
    NSData *head = Head(path, 16 * 1024);
    if (!head) return nil;
    NSDictionary *j = nil;
    if (head.length) {
        const char *first = head.bytes;
        const char *nl = memchr(first, '\n', head.length);
        j = JSONLine(first, nl ?: first + head.length);
    }
    NSMutableDictionary *f = [NSMutableDictionary new];
    if ([j isKindOfClass:NSDictionary.class] && [j[@"type"] isEqual:@"session"]) {
        if (Str(j[@"id"])) f[@"id"] = j[@"id"];
        if (Str(j[@"cwd"])) f[@"cwd"] = j[@"cwd"];
        NSDate *t = ISODate(Str(j[@"timestamp"]));
        if (t) f[@"started"] = @(t.timeIntervalSince1970);
    }
    if (!f[@"id"]) {
        // <time>_<uuid>.jsonl
        NSString *base = path.lastPathComponent.stringByDeletingPathExtension;
        NSRange u = [base rangeOfString:@"_" options:NSBackwardsSearch];
        f[@"id"] = u.location == NSNotFound ? base : [base substringFromIndex:u.location + 1];
    }
    return f;
}

#pragma mark Codex

/// A path as a SQLite URI path: only the characters a URI gives meaning to are escaped.
static NSString *URIPath(NSString *path) {
    NSMutableCharacterSet *allowed = [NSCharacterSet.URLPathAllowedCharacterSet mutableCopy];
    [allowed removeCharactersInString:@"%?#"];
    return [path stringByAddingPercentEncodingWithAllowedCharacters:allowed];
}

/// Issue #114: SQLite opens a database, Codex's or Hermes's state.db, and its -wal, -shm and -journal files by path,
/// so a pipe, a link or a file of someone else's put there after PlainOrMissing looked would still be opened, and a
/// pipe would hold the open for ever. Reading through /dev/fd/N, as MMMigrate does, would break mode=ro, since SQLite looks for -wal and -shm
/// beside the name it was given. So while gGuardOpens is set on this thread, every open() of the unix VFS goes
/// through GuardedOpen: it opens with O_NONBLOCK and O_NOFOLLOW_ANY, and hands SQLite the descriptor only when fstat
/// says it is a regular file this user owns. SQLite then reads only through the descriptor that was checked.
static _Thread_local BOOL gGuardOpens;
static int (*gVFSOpen)(const char *, int, int);
static int (*gVFSClose)(int);

static int GuardedOpen(const char *path, int flags, int mode) {
    if (!gGuardOpens) return gVFSOpen(path, flags, mode);
    // Darwin refuses O_NOFOLLOW together with O_NOFOLLOW_ANY with EINVAL; the second holds the first.
    int fd = gVFSOpen(path, (flags & ~O_NOFOLLOW) | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC, mode);
    if (fd < 0) return fd;
    struct stat st;
    int error = fstat(fd, &st) ? errno : !S_ISREG(st.st_mode) ? EFTYPE : st.st_uid != geteuid() ? EPERM : 0;
    if (!error) return fd;
    // Apple's SQLite opens guarded descriptors: a plain close() of one ends the process. Its own close is paired.
    gVFSClose(fd);
    errno = error;
    return -1;
}

/// The unix VFS with GuardedOpen in place, or NULL when it cannot be put there; then no Codex database is opened.
static sqlite3_vfs *GuardedVFS(void) {
    static sqlite3_vfs *vfs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sqlite3_vfs *posix = sqlite3_vfs_find("unix");
        if (!posix || posix->iVersion < 3 || !posix->xSetSystemCall || !posix->xGetSystemCall) return;
        gVFSOpen = (int (*)(const char *, int, int))posix->xGetSystemCall(posix, "open");
        gVFSClose = (int (*)(int))posix->xGetSystemCall(posix, "close");
        if (!gVFSOpen || !gVFSClose || posix->xSetSystemCall(posix, "open", (sqlite3_syscall_ptr)GuardedOpen) != SQLITE_OK) return;
        vfs = posix;
    });
    return vfs;
}

/// The Codex home with its links resolved, so the opens' O_NOFOLLOW_ANY still lets a linked ~/.codex be read.
static NSString *ResolvedDir(NSString *dir) {
    char resolved[PATH_MAX];
    if (!realpath(dir.fileSystemRepresentation, resolved)) return nil;
    return [NSFileManager.defaultManager stringWithFileSystemRepresentation:resolved length:strlen(resolved)];
}

/// TESTS.md question 10. mode=ro needs the -shm file, which exists while Codex has the database open.
/// Without it a read-only connection cannot create one, so immutable=1 is used, which is safe while nothing writes.
/// Call it, use the connection and close it with gGuardOpens set: SQLite opens -wal, -shm and -journal at its reads.
/// onReadQueue: the caller is the session read, so Opening names the file for the stall and the check's hook.
static sqlite3 *OpenCodexDB(NSString *path, NSString **modeOut, BOOL onReadQueue) {
    BOOL there = NO, shm = NO;
    sqlite3_vfs *vfs = GuardedVFS();
    if (!vfs || !gGuardOpens) return NULL;
    if (!PlainOrMissing(path, &there) || !there) return NULL;
    // With -shm there, the read is mode=ro, and SQLite's first read looks for a hot journal at -journal.
    for (NSString *x in @[@"-wal", @"-journal"])
        if (!PlainOrMissing([path stringByAppendingString:x], NULL)) return NULL;
    if (!PlainOrMissing([path stringByAppendingString:@"-shm"], &shm)) return NULL;
    NSString *mode = shm ? @"mode=ro" : @"immutable=1";
    if (modeOut) *modeOut = mode;
    if (onReadQueue) Opening(path);
    NSString *uri = [NSString stringWithFormat:@"file:%@?%@", URIPath(path), mode];
    sqlite3 *db = NULL;
    // SQLITE_OPEN_NOFOLLOW: SQLite refuses a link anywhere in the name rather than open what it points to.
    if (sqlite3_open_v2(uri.UTF8String, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW,
                        vfs->zName) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        return NULL;
    }
    sqlite3_busy_timeout(db, 200);
    return db;
}

static NSString *Col(sqlite3_stmt *st, int i) {
    const unsigned char *t = sqlite3_column_text(st, i);
    int length = sqlite3_column_bytes(st, i);
    return t && !memchr(t, 0, (size_t)length) ? [[NSString alloc] initWithBytes:t length:(NSUInteger)length encoding:NSUTF8StringEncoding] : nil;
}

/// Every thread updated in the window, with its newest turn's status. Read-only, and it never walks rollout folders.
static NSArray<MMSession *> *CodexSessionsGuarded(NSString *home, NSString **modeOut) {
    sqlite3 *db = OpenCodexDB([home stringByAppendingPathComponent:@"state_5.sqlite"], modeOut, YES);
    if (!db) return @[];
    NSMutableArray<MMSession *> *out = [NSMutableArray new];
    NSMutableDictionary<NSString *, MMSession *> *byID = [NSMutableDictionary new];
    sqlite3_stmt *st = NULL;
    long long since = (long long)(NSDate.date.timeIntervalSince1970 - kSessionWindow);
    const char *q = "SELECT id, cwd, title, git_branch, rollout_path, created_at, updated_at FROM threads "
                    "WHERE archived = 0 AND updated_at >= ? ORDER BY updated_at DESC LIMIT 1000";
    if (sqlite3_prepare_v2(db, q, -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(st, 1, since);
        while (sqlite3_step(st) == SQLITE_ROW) {
            MMSession *s = [MMSession new];
            s.agent = @"codex";
            s.sessionID = Str(Col(st, 0));
            s.cwd = Col(st, 1);
            s.title = Str(Col(st, 2));
            s.branch = Str(Col(st, 3));
            s.transcript = Str(Col(st, 4));
            s.started = [NSDate dateWithTimeIntervalSince1970:(double)sqlite3_column_int64(st, 5)];
            s.lastActive = [NSDate dateWithTimeIntervalSince1970:(double)sqlite3_column_int64(st, 6)];
            if (!s.sessionID) continue;
            [out addObject:s];
            byID[s.sessionID] = s;
        }
    }
    sqlite3_finalize(st);
    sqlite3_close(db);

    db = OpenCodexDB([home stringByAppendingPathComponent:@"thread_history_1.sqlite"], NULL, YES);
    if (db && byID.count) {
        // The newest turn of each thread. A live turn is written as inProgress and updated in place.
        const char *tq = "SELECT t.thread_id, t.status, t.started_at, t.completed_at FROM thread_turns t "
                         "WHERE t.rollout_ordinal = (SELECT MAX(rollout_ordinal) FROM thread_turns WHERE thread_id = t.thread_id)";
        st = NULL;
        if (sqlite3_prepare_v2(db, tq, -1, &st, NULL) == SQLITE_OK) {
            while (sqlite3_step(st) == SQLITE_ROW) {
                MMSession *s = byID[Col(st, 0) ?: @""];
                if (!s) continue;
                s.liveStatus = Col(st, 1);
                double t = MAX(sqlite3_column_double(st, 2), sqlite3_column_double(st, 3));
                if (isfinite(t) && t > s.lastActive.timeIntervalSince1970) s.lastActive = [NSDate dateWithTimeIntervalSince1970:t];
            }
        }
        sqlite3_finalize(st);
    }
    if (db) sqlite3_close(db);
    return out;
}

/// Every Codex database open, read and close runs with gGuardOpens set, issue #114.
static NSArray<MMSession *> *CodexSessions(NSString **modeOut) {
    NSString *home = ResolvedDir(CodexDir());
    if (!home) return @[];
    gGuardOpens = YES;
    NSArray<MMSession *> *out = CodexSessionsGuarded(home, modeOut);
    gGuardOpens = NO;
    return out;
}

#pragma mark Hermes

/// HERMES_HOME, else ~/.hermes.
static NSString *HermesDir(void) {
    NSString *d = EnvVar("HERMES_HOME");
    return d.length ? d : [NSHomeDirectory() stringByAppendingPathComponent:@".hermes"];
}

/// The pid at the front of a lease holder, "pid=<pid>:turn=...", or 0.
static pid_t HolderPid(const unsigned char *h) {
    if (!h || strncmp((const char *)h, "pid=", 4)) return 0;
    char *end = NULL;
    long v = strtol((const char *)h + 4, &end, 10);
    return v > 1 && v < INT_MAX && (*end == ':' || !*end) ? (pid_t)v : 0;
}

NSSet<NSNumber *> *MMHermesTurnPids(void) {
    static NSSet *last; static NSTimeInterval lastAt;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    @synchronized (MMSessions.class) { if (last && now - lastAt < 2) return last; }
    NSMutableSet<NSNumber *> *out = [NSMutableSet new];
    NSString *home = HermesDir();
    if (!MMBackgroundReadWhyNot(home) && (home = ResolvedDir(home))) {
        // Each folder with its links resolved, as for Codex, since the guarded opens follow none, issue #114.
        NSMutableArray<NSString *> *dbs = [NSMutableArray arrayWithObject:[home stringByAppendingPathComponent:@"state.db"]];
        NSString *profiles = [home stringByAppendingPathComponent:@"profiles"];
        for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:profiles error:NULL] ?: @[]) {
            NSString *profile = ResolvedDir([profiles stringByAppendingPathComponent:n]);
            if (profile) [dbs addObject:[profile stringByAppendingPathComponent:@"state.db"]];
        }
        gGuardOpens = YES;
        for (NSString *path in dbs) {
            sqlite3 *db = OpenCodexDB(path, NULL, NO);
            if (!db) continue;
            // Only the lease's holder and expiry. The sessions and messages tables hold the conversation and are never read.
            sqlite3_stmt *st = NULL;
            if (sqlite3_prepare_v2(db, "SELECT holder, expires_at FROM session_turn_leases", -1, &st, NULL) == SQLITE_OK)
                while (sqlite3_step(st) == SQLITE_ROW) {
                    pid_t pid = HolderPid(sqlite3_column_text(st, 0));
                    if (pid && sqlite3_column_double(st, 1) > now) [out addObject:@(pid)];
                }
            sqlite3_finalize(st);
            sqlite3_close(db);
        }
        gGuardOpens = NO;
    }
    @synchronized (MMSessions.class) { last = out; lastAt = now; }
    return out;
}

#pragma mark The index

NSNotificationName const MMSessionsDidChangeNotification = @"MMSessionsDidChangeNotification";
NSString *const MMSessionsTranscriptsOnlyKey = @"transcriptsOnly";

static NSString *Plain(NSString *p);

static const NSTimeInterval kSessionsMaxAge = 60;    // a watched index is read again at least this often
static const NSTimeInterval kFullReadEvery = 600;    // and every folder is listed again at least this often
static const NSTimeInterval kTranscriptsWait = 15;   // how long a change to transcripts alone waits while nobody looks

@implementation MMSessions {
    NSArray<MMSession *> *_all;          // replaced whole on each refresh, so a read never sees half of one
    NSDictionary<NSNumber *, MMSession *> *_byPid;
    NSDictionary<NSString *, MMSession *> *_byID;
    MMFactCache<NSDictionary *> *_facts;
    // Issue #52. The watch: set up and torn down under @synchronized (self); _dirty is set by the stream.
    FSEventStreamRef _stream;
    dispatch_queue_t _watchQ;
    NSArray<NSString *> *_watchRoots, *_watchDirs;
    NSMutableSet<NSString *> *_missingDirs;              // watched folders that did not exist when the watch began
    NSArray<NSString *> *_unwatched;     // under @synchronized (self): missing folders with no folder to watch from
    BOOL _wantWatch;                     // under @synchronized (self): startWatching ran and stopWatching did not
    _Atomic bool _dirty;
    BOOL _transcriptsOnly;               // under @synchronized (self): every change since the last read was a transcript's
    NSDate *_readAt;                     // under @synchronized (self): when the folders were last read
    NSDictionary<NSNumber *, NSNumber *> *_liveStarts;   // under @synchronized (self): live status file pid to start
    NSUInteger _reads, _skips;
    // Issue #52. Each transcript's last parse, path to [inode, size, when, facts], and whether this read parses every
    // changed file anyway. Touched only on the read queue.
    NSMutableDictionary<NSString *, NSArray *> *_parsed;
    BOOL _parseAll;
    // Issue #52. What each session folder held when it was last listed, so a change lists only its own folder.
    // Keys are Plain paths. Touched only inside a read, on the read queue.
    NSMutableSet<NSString *> *_dirtyDirs;                // under @synchronized (self): folders FSEvents named
    BOOL _allDirty;                                      // under @synchronized (self)
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *_subdirs;      // a root to its folder names
    NSMutableDictionary<NSString *, NSArray<NSArray *> *> *_listing;       // a folder to [[path, mtime], ...]
    // Issue #52. The live status folder's names, listed again only when FSEvents named the folder, and each status
    // file's JSON by its inode, size and change time, so a read that only a transcript asked for reads no status file.
    NSArray<NSString *> *_statusNames;
    NSMutableDictionary<NSString *, NSArray *> *_statusRead;               // a path to [inode, size, ctime ns, json]
    NSDate *_fullAt;
    // The read runs on its own queue, and a caller waits for it at most MMSessionsReadWait. A read that sits in an
    // open() macOS holds for a prompt then holds up only itself: the graph builds with the last index, and the
    // socket's verbs read that build. Under @synchronized (self).
    dispatch_queue_t _readQ;
    dispatch_group_t _flight;            // the read under way, nil when none
    NSDate *_flightAt;
    BOOL _flightAll, _gaveUp;
}

/// The .jsonl files in dir's folders written after since. A folder FSEvents did not name keeps its last listing,
/// unless all is YES. Each file is one stat, never an attributes call.
- (NSArray<NSString *> *)jsonlIn:(NSString *)dir since:(NSDate *)since all:(BOOL)all dirty:(NSSet<NSString *> *)dirty {
    NSString *root = Plain(dir.stringByStandardizingPath);
    NSArray<NSString *> *subs = _subdirs[root];
    if (all || !subs || [dirty containsObject:root]) { subs = Names(dir); _subdirs[root] = subs; }
    NSMutableArray *out = [NSMutableArray new];
    NSTimeInterval after = since.timeIntervalSince1970;
    for (NSString *sub in subs) {
        NSString *d = [dir stringByAppendingPathComponent:sub];
        NSString *key = [root stringByAppendingPathComponent:sub];
        // A project folder that links to a removable or network volume, or into Documents, is left alone without
        // Full Disk Access: its open() would wait for a prompt nobody answers, D3. Docs: PRIVACY.md.
        if (MMBackgroundReadWhyNot(d)) { [_listing removeObjectForKey:key]; continue; }
        NSArray<NSArray *> *files = _listing[key];
        if (all || !files || [dirty containsObject:key]) {
            NSMutableArray *list = [NSMutableArray new];
            for (NSString *f in Names(d)) {
                if (![f hasSuffix:@".jsonl"]) continue;
                NSString *p = [d stringByAppendingPathComponent:f];
                NSTimeInterval m;
                if (StatOf(p, &m)) [list addObject:@[p, @(m)]];
            }
            files = list;
            _listing[key] = files;
        }
        for (NSArray *e in files) if ([e[1] doubleValue] > after) [out addObject:e[0]];
    }
    // Folders that are gone leave the listing.
    NSSet *now = [NSSet setWithArray:subs];
    for (NSString *k in _listing.allKeys)
        if ([k.stringByDeletingLastPathComponent isEqualToString:root] && ![now containsObject:k.lastPathComponent]) [_listing removeObjectForKey:k];
    return out;
}

- (NSUInteger)readCount { @synchronized (self) { return _reads; } }
- (NSUInteger)skipCount { @synchronized (self) { return _skips; } }

static void SessionsChanged(ConstFSEventStreamRef stream, void *info, size_t n, void *paths,
                            const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
    [(__bridge MMSessions *)info noteChanges:n from:stream paths:(char **)paths flags:flags];
}

/// FSEvents names /var and /tmp by their real paths under /private. Both sides drop that, so they compare.
static NSString *Plain(NSString *p) {
    if ([p hasPrefix:@"/private/var/"] || [p hasPrefix:@"/private/tmp/"]) p = [p substringFromIndex:8];
    return [p hasSuffix:@"/"] && p.length > 1 ? [p substringToIndex:p.length - 1] : p;
}

/// YES when a change at path can move the index: Claude Code's project or status folders, Codex's databases in its
/// home folder itself, or a pi session folder. Codex's rollout folders and the rest of ~/.claude are left out.
/// dirs holds those four folders as startWatching found them. A folder that was missing then counts once it exists.
static BOOL Matters(NSString *path, NSArray<NSString *> *dirs, NSMutableSet<NSString *> *missing, BOOL *appeared) {
    NSString *p = Plain(path);
    for (NSUInteger i = 0; i < dirs.count; i++) {
        NSString *d = dirs[i];
        if ([p isEqualToString:d]) return YES;
        if (i != 2 && [p hasPrefix:[d stringByAppendingString:@"/"]]) return YES;   // inside, except under Codex's home
    }
    for (NSString *d in missing.allObjects)
        if ([d hasPrefix:[p stringByAppendingString:@"/"]] && [NSFileManager.defaultManager fileExistsAtPath:d]) {
            [missing removeObject:d];
            *appeared = YES;
            return YES;
        }
    return NO;
}

- (void)noteChanges:(size_t)n from:(ConstFSEventStreamRef)stream paths:(char **)paths flags:(const FSEventStreamEventFlags *)flags {
    // Issue #52. The post says whether only Claude Code's transcripts changed, so Core can leave such a change to the
    // next pass's build: an agent at work appends to its transcript every second or so.
    BOOL transcriptsOnly = YES;
    @synchronized (self) {
        if (_stream != stream || _watchDirs.count != 4) return;
        NSString *projects = [_watchDirs[0] stringByAppendingString:@"/"];
        BOOL any = NO;
        for (size_t i = 0; i < n; i++) {
            if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged |
                            kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)) {
                _allDirty = YES; transcriptsOnly = NO; any = YES;
            }
            NSString *path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:paths[i] length:strlen(paths[i])];
            if (!path || !Matters(path, _watchDirs, _missingDirs, &_allDirty)) continue;
            NSString *p = Plain(path);
            any = YES;
            if (![p hasPrefix:projects]) transcriptsOnly = NO;
            [_dirtyDirs addObject:p];
        }
        if (!any) return;
        _transcriptsOnly = (!atomic_load(&_dirty) || _transcriptsOnly) && transcriptsOnly;
        atomic_store(&_dirty, true);
    }
    [NSNotificationCenter.defaultCenter postNotificationName:MMSessionsDidChangeNotification object:self
                                                      userInfo:@{MMSessionsTranscriptsOnlyKey: @(transcriptsOnly)}];
}

static char kWatchQueue;
static dispatch_queue_t WatchQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = MMQueue(@"core", @"sessions.watch", QOS_CLASS_UTILITY);
        dispatch_queue_set_specific(q, &kWatchQueue, &kWatchQueue, NULL);
    });
    return q;
}

- (void)startWatching {
    @synchronized (self) {
        _wantWatch = YES;
        if (_stream) return;
        NSMutableArray *roots = [NSMutableArray new];
        NSMutableArray *unwatched = [NSMutableArray new];
        NSString *home = Plain(NSHomeDirectory().stringByStandardizingPath);
        NSString *claude = ClaudeDir().stringByStandardizingPath;
        NSArray *paths = @[[claude stringByAppendingPathComponent:@"projects"], [claude stringByAppendingPathComponent:@"sessions"],
                           CodexDir().stringByStandardizingPath, PiSessionsDir().stringByStandardizingPath];
        NSMutableArray *dirs = [NSMutableArray new];
        NSMutableSet *missing = [NSMutableSet new];
        for (NSString *r in paths) {
            [dirs addObject:Plain(r)];
            // A folder that does not exist yet is watched from the nearest folder above it that does.
            NSString *d = r;
            if (![NSFileManager.defaultManager fileExistsAtPath:d]) [missing addObject:Plain(r)];
            while (d.length > 1 && ![NSFileManager.defaultManager fileExistsAtPath:d]) d = d.stringByDeletingLastPathComponent;
            // Never from the home folder or above it: FSEvents would wake this process for every change under it.
            // Such a folder is checked with a stat on each refresh, and the watch starts again once it exists.
            NSString *pd = Plain(d);
            if (d.length <= 1 || [home isEqualToString:pd] || [home hasPrefix:[pd stringByAppendingString:@"/"]]) {
                [unwatched addObject:Plain(r)];
                continue;
            }
            if (![roots containsObject:d]) [roots addObject:d];
        }
        _unwatched = [unwatched copy];
        if (!roots.count) return;
        _watchQ = WatchQueue();
        FSEventStreamContext ctx = { .info = (__bridge void *)self };
        _stream = FSEventStreamCreate(NULL, SessionsChanged, &ctx, (__bridge CFArrayRef)roots, kFSEventStreamEventIdSinceNow,
                                      1.0, kFSEventStreamCreateFlagNoDefer);
        if (!_stream) return;
        FSEventStreamSetDispatchQueue(_stream, _watchQ);
        if (!FSEventStreamStart(_stream)) { FSEventStreamInvalidate(_stream); FSEventStreamRelease(_stream); _stream = NULL; return; }
        _watchRoots = roots; _watchDirs = [dirs copy]; _missingDirs = missing;
        atomic_store(&_dirty, true);   // the first refresh reads everything
    }
}

- (void)stopWatching {
    FSEventStreamRef s;
    @synchronized (self) { s = _stream; _stream = NULL; _watchRoots = nil; _watchDirs = nil; _missingDirs = nil; _unwatched = nil; _wantWatch = NO; }
    if (!s) return;
    FSEventStreamStop(s);
    FSEventStreamInvalidate(s);
    if (dispatch_get_specific(&kWatchQueue)) dispatch_async(WatchQueue(), ^{ FSEventStreamRelease(s); });
    else dispatch_sync(WatchQueue(), ^{ FSEventStreamRelease(s); });
}

/// YES when the last read still holds: the watch runs, no change came, every live status file's process runs with
/// the start time it had, and the read is less than a minute old.
- (BOOL)stillFresh {
    NSDictionary<NSNumber *, NSNumber *> *live;
    @synchronized (self) {
        if (!_stream || !_readAt || -_readAt.timeIntervalSinceNow >= kSessionsMaxAge) return NO;
        live = _liveStarts;
    }
    if (atomic_load(&_dirty)) {
        // Issue #52. While nobody looks, D11, a change to Claude Code's transcripts alone waits up to 15 seconds for
        // its read: eight agents at work append about every second, and each such read stats every folder FSEvents
        // named and makes every session again, for a last write that the closed window shows nobody. A status file,
        // a new folder elsewhere, a Codex or pi session, or someone looking reads at once.
        BOOL wait;
        @synchronized (self) { wait = _transcriptsOnly && -_readAt.timeIntervalSinceNow < kTranscriptsWait; }
        if (!wait || MMSomeoneLooks()) return NO;
    }
    for (NSNumber *pid in live) if (StartSec(pid.intValue) != live[pid].unsignedLongLongValue) return NO;
    return YES;
}

+ (instancetype)shared {
    static MMSessions *s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MMSessions new]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _all = @[]; _byPid = @{}; _byID = @{};
        _facts = [[MMFactCache alloc] initWithName:@"sessions" maxAge:0 persist:YES];
        _facts.saveEvery = 60;
        _dirtyDirs = [NSMutableSet new]; _allDirty = YES;
        _subdirs = [NSMutableDictionary new]; _listing = [NSMutableDictionary new];
        _readQ = MMQueue(@"core", @"sessions.read", QOS_CLASS_UTILITY);
    }
    return self;
}

/// How long a transcript that only grew keeps the facts of its last parse, issue #52. An agent at work appends to its
/// transcript about once a second, and each read parsed the 64 KB head and 512 KB tail of each one that grew: with
/// eight agents most of a build's facts. Its last write comes from its modification time at every read, so only its
/// title and what it did in its last hour wait, at most this long. A read of everything parses every changed file.
/// 60 seconds since the field's idle of 2026-11-25, where eight agents at work made these parses most of every pass's
/// facts once a build no longer followed each pass: what an agent did in its last hour is counted in minutes, and a
/// title, written once, shows at most a minute late. A new file is parsed at once.
static const NSTimeInterval kGrownParseEvery = 60;
/// While the menu window is open, D11: an agent row's title and last hour within about 15 seconds.
static const NSTimeInterval kGrownParseLooking = 15;
NSTimeInterval MMSessionsGrownParseEvery(void) { return MMSomeoneLooks() ? kGrownParseLooking : kGrownParseEvery; }

static BOOL TranscriptFactsValid(NSDictionary *facts) {
    if (!Str(facts[@"id"])) return NO;
    id times = facts[@"toolTimes"], edits = facts[@"edits"];
    if (times && ![times isKindOfClass:NSArray.class]) return NO;
    if (edits && ![edits isKindOfClass:NSDictionary.class]) return NO;
    for (id time in times) if (!Number(time)) return NO;
    for (id path in edits) if (!Str(path) || !Number(edits[path])) return NO;
    return YES;
}

- (NSDictionary *)factsFor:(NSString *)path reader:(NSDictionary *(^)(NSString *))reader mtime:(NSDate **)mtime {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return nil;
    if (mtime) *mtime = [NSDate dateWithTimeIntervalSince1970:st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9];
    NSArray *last = _parsed[path];
    double now = NSDate.date.timeIntervalSince1970;
    if (!_parseAll && last && [last[0] unsignedLongLongValue] == st.st_ino &&
        (uint64_t)st.st_size > [last[1] unsignedLongLongValue] &&
        now - [last[2] doubleValue] < MMSessionsGrownParseEvery()) return last[3];
    NSString *fp = [NSString stringWithFormat:@"a4:%d:%llu:%lld:%ld.%ld:%ld.%ld",
                    st.st_dev, st.st_ino, st.st_size, st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec,
                    st.st_ctimespec.tv_sec, st.st_ctimespec.tv_nsec];
    NSDictionary *facts = [_facts changed:path fingerprint:fp] ? nil : Dict([_facts peek:path]);
    if (!facts || (facts != last.lastObject && !TranscriptFactsValid(facts))) {
        Opening(path);
        facts = reader(path);
        [_facts setValue:facts for:path fingerprint:fp];
    }
    if (!_parsed) _parsed = [NSMutableDictionary new];
    if (facts && facts != last.lastObject) _parsed[path] = @[@(st.st_ino), @(st.st_size), @(now), facts];
    else if (!facts) [_parsed removeObjectForKey:path];
    return facts;
}

/// YES when a folder that startWatching could not watch from above now exists, so the watch must start again.
- (BOOL)unwatchedAppeared {
    NSArray<NSString *> *unwatched;
    @synchronized (self) { if (!_wantWatch) return NO; unwatched = _unwatched; }
    struct stat st;
    for (NSString *d in unwatched) if (stat(d.fileSystemRepresentation, &st) == 0) return YES;
    return NO;
}

- (void)refresh {
    if ([self unwatchedAppeared]) {
        [self stopWatching];
        [self startWatching];
        @synchronized (self) { _allDirty = YES; }   // the new folder has never been listed
    }
    if ([self stillFresh]) { @synchronized (self) { _skips++; } return; }
    [self read:NO];
}

- (void)refreshAll { [self read:YES]; }

NSTimeInterval MMSessionsReadWait(BOOL watching) { return watching ? 2 : 20; }

/// One read. all lists every folder again. Otherwise, while the watch runs, only the folders FSEvents named are.
/// The read runs on the read queue, and this waits for it at most MMSessionsReadWait from its start. A read already
/// under way is joined, never queued behind, so a stuck one never piles up more. When the wait ends first, the index
/// stays as the last read left it, and the late read posts MMSessionsDidChangeNotification once it ends.
- (void)read:(BOOL)wantAll {
    dispatch_group_t g;
    NSDate *began;
    BOOL start = NO, flightAll;
    NSTimeInterval wait;
    @synchronized (self) {
        wait = MMSessionsReadWait(_wantWatch);
        if (_flight) { g = _flight; began = _flightAt; flightAll = _flightAll; }
        else {
            g = _flight = dispatch_group_create(); began = _flightAt = NSDate.date; flightAll = _flightAll = wantAll;
            dispatch_group_enter(g);
            start = YES;
        }
    }
    if (start) dispatch_async(_readQ, ^{ [self readOnQueue:wantAll group:g]; });
    NSTimeInterval left = wait + began.timeIntervalSinceNow;
    if (left <= 0 || dispatch_group_wait(g, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC))) != 0) {
        @synchronized (self) { if (_flight == g) _gaveUp = YES; }
        return;
    }
    // The read joined listed only what changed: fresh facts want every folder.
    if (wantAll && !flightAll) [self read:YES];
}

- (void)readOnQueue:(BOOL)wantAll group:(dispatch_group_t)g {
    MMStall *stall = [MMStall enter:@"The agent session read"];
    gReadStall = stall;
    @try { [self readLocked:wantAll]; }
    @finally {
        gReadStall = nil;
        [stall leave];
        BOOL late;
        @synchronized (self) { _flight = nil; late = _gaveUp; _gaveUp = NO; }
        dispatch_group_leave(g);
        if (late) [NSNotificationCenter.defaultCenter postNotificationName:MMSessionsDidChangeNotification object:self
                                                                   userInfo:@{MMSessionsTranscriptsOnlyKey: @NO}];
    }
}

- (void)readLocked:(BOOL)wantAll {
    NSSet<NSString *> *dirty;
    BOOL everything;
    @synchronized (self) {
        atomic_store(&_dirty, false);   // a change from now on asks for another read
        everything = wantAll || _allDirty || !_stream || !_fullAt || -_fullAt.timeIntervalSinceNow >= kFullReadEvery;
        dirty = [_dirtyDirs copy];
        [_dirtyDirs removeAllObjects];
        _allDirty = NO;
    }
    if (everything) _fullAt = NSDate.date;
    _parseAll = everything;
    NSDate *since = [NSDate dateWithTimeIntervalSinceNow:-kSessionWindow];
    NSMutableDictionary<NSNumber *, NSNumber *> *liveStarts = [NSMutableDictionary new];
    NSMutableDictionary<NSString *, MMSession *> *byID = [NSMutableDictionary new];
    NSMutableDictionary<NSNumber *, MMSession *> *byPid = [NSMutableDictionary new];
    NSMutableSet<NSString *> *live = [NSMutableSet new];

    // P19. Claude Code transcripts: <config>/projects/<folder>/<session>.jsonl.
    NSString *claude = ClaudeDir();
    NSString *projects = [claude stringByAppendingPathComponent:@"projects"];
    // D3: a session folder on a removable or network volume, or in Documents, is left alone without Full Disk Access.
    NSString *claudeGuard = MMBackgroundReadWhyNot(projects);
    NSArray<NSString *> *listed = claudeGuard ? @[] : [self jsonlIn:projects since:since all:everything dirty:dirty];
    SetUnread(@"claude-code", listed.count ? nil : UnreadWhy(claudeGuard, projects, YES));
    for (NSString *f in listed) {
        NSDate *m = nil;
        NSDictionary *facts = [self factsFor:f reader:^NSDictionary *(NSString *p) { return ClaudeTranscriptFacts(p); } mtime:&m];
        NSString *sid = Str(facts[@"id"]);
        if (!sid) continue;
        [live addObject:f];
        MMSession *s = [MMSession new];
        s.agent = @"claude-code"; s.sessionID = sid; s.cwd = Str(facts[@"cwd"]); s.branch = Str(facts[@"branch"]);
        s.title = Str(facts[@"title"]); s.transcript = f; s.lastActive = m;
        s.started = Number(facts[@"started"]) ? [NSDate dateWithTimeIntervalSince1970:[facts[@"started"] doubleValue]] : m;
        s.toolUseTimes = [facts[@"toolTimes"] isKindOfClass:NSArray.class] ? facts[@"toolTimes"] : nil;
        s.edits = [facts[@"edits"] isKindOfClass:NSDictionary.class] ? facts[@"edits"] : nil;
        s.activityFrom = Number(facts[@"tailFrom"]) ? [NSDate dateWithTimeIntervalSince1970:[facts[@"tailFrom"] doubleValue]] : nil;
        MMSession *old = byID[s.sessionID];
        if (!old || [s.lastActive compare:old.lastActive] == NSOrderedDescending) byID[s.sessionID] = s;
    }

    // P20. Live status files: <config>/sessions/<pid>.json. A file counts for its pid only while that pid runs
    // with the start time the file names, so a file left by a crash, or a reused pid, is never read as live.
    NSString *sdir = [claude stringByAppendingPathComponent:@"sessions"];
    // Listed again when FSEvents named the folder, and at every read while it is empty or missing, so a folder made
    // since, which FSEvents names by the folder above it, is listed at once.
    if (MMBackgroundReadWhyNot(sdir)) _statusNames = @[];
    else if (everything || !_statusNames.count || [dirty containsObject:Plain(sdir.stringByStandardizingPath)]) _statusNames = Names(sdir);
    NSMutableDictionary<NSString *, NSArray *> *statusRead = [NSMutableDictionary new];
    for (NSString *name in _statusNames) {
        if (![name.pathExtension isEqualToString:@"json"]) continue;
        pid_t pid = FilePid(name.stringByDeletingPathExtension);
        if (!pid) continue;
        NSString *path = [sdir stringByAppendingPathComponent:name];
        // The JSON of the file's last read while it is the same file with the same size and change time: one stat.
        struct stat st;
        if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) continue;
        uint64_t ctime = (uint64_t)st.st_ctimespec.tv_sec * NSEC_PER_SEC + (uint64_t)st.st_ctimespec.tv_nsec;
        NSArray *was = everything ? nil : _statusRead[path];
        NSDictionary *j = nil;
        if (was && [was[0] unsignedLongLongValue] == (uint64_t)st.st_ino && [was[1] longLongValue] == (long long)st.st_size &&
            [was[2] unsignedLongLongValue] == ctime) j = was[3];
        else {
            Opening(path);
            NSData *d = MMReadPlain(path, kStatusFileMax, MMPlainWhole);
            id parsed = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            j = [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
        }
        if (!j) continue;
        statusRead[path] = @[@((uint64_t)st.st_ino), @((long long)st.st_size), @(ctime), j];
        if (j[@"pid"] && JSONPid(j[@"pid"]) != pid) continue;
        NSString *sid = Str(j[@"sessionId"]);
        if (!sid) continue;
        uint64_t running = StartSec(pid);
        BOOL alive = SameStart(running, j[@"procStart"]);
        MMSession *s = byID[sid] ?: [MMSession new];
        if (s.pid && (!alive || running <= s.pidStart)) continue;
        s.agent = @"claude-code"; s.sessionID = sid;
        s.cwd = Str(j[@"cwd"]) ?: s.cwd;
        s.title = s.title ?: Str(j[@"name"]);
        s.started = Millis(j[@"startedAt"]) ?: s.started;
        NSDate *upd = Millis(j[@"statusUpdatedAt"]) ?: Millis(j[@"updatedAt"]);
        if (upd && (!s.lastActive || [upd compare:s.lastActive] == NSOrderedDescending)) s.lastActive = upd;
        s.lastActive = s.lastActive ?: s.started;
        if (alive) {
            if (s.pid) { [byPid removeObjectForKey:@(s.pid)]; [liveStarts removeObjectForKey:@(s.pid)]; }
            s.pid = pid;
            s.pidStart = running;
            liveStarts[@(pid)] = @(running);
            // TESTS.md question 9: busy, waiting, idle and shell. Any other word is kept and reads unknown.
            s.liveStatus = Str(j[@"status"]);
            byPid[@(pid)] = s;
        }
        byID[sid] = s;
    }

    _statusRead = statusRead;

    // P21. Codex threads and their newest turns.
    NSString *codexGuard = MMBackgroundReadWhyNot(CodexDir());
    NSArray<MMSession *> *codex = @[];
    if (!codexGuard) { Opening(CodexDir()); codex = CodexSessions(NULL); for (MMSession *s in codex) byID[s.sessionID] = s; }
    SetUnread(@"codex", codex.count ? nil : UnreadWhy(codexGuard, CodexDir(), YES)
                                         ?: (codexGuard ? nil : UnreadWhy(nil, [CodexDir() stringByAppendingPathComponent:@"state_5.sqlite"], NO)));

    // pi: <sessions>/--<folder>--/<time>_<id>.jsonl.
    NSString *pi = PiSessionsDir();
    NSString *piGuard = MMBackgroundReadWhyNot(pi);
    NSArray<NSString *> *piListed = piGuard ? @[] : [self jsonlIn:pi since:since all:everything dirty:dirty];
    SetUnread(@"pi", piListed.count ? nil : UnreadWhy(piGuard, pi, YES));
    for (NSString *f in piListed) {
        NSDate *m = nil;
        NSDictionary *facts = [self factsFor:f reader:^NSDictionary *(NSString *p) { return PiFacts(p); } mtime:&m];
        NSString *sid = Str(facts[@"id"]);
        if (!sid) continue;
        [live addObject:f];
        MMSession *s = [MMSession new];
        s.agent = @"pi"; s.sessionID = sid; s.cwd = Str(facts[@"cwd"]); s.transcript = f; s.lastActive = m;
        s.started = Number(facts[@"started"]) ? [NSDate dateWithTimeIntervalSince1970:[facts[@"started"] doubleValue]] : m;
        byID[s.sessionID] = s;
    }

    [_facts forget:live];
    if (everything) for (NSString *k in _parsed.allKeys) if (![live containsObject:k]) [_parsed removeObjectForKey:k];
    // The index is read again at the next launch, so it is written soon after a change: at most once a minute, since
    // with agents at work each read changes it, and writing it whole took a fifth of a read, issue #52.
    [_facts saveIfDue];
    NSArray *all = [byID.allValues sortedArrayUsingComparator:^NSComparisonResult(MMSession *a, MMSession *b) {
        NSComparisonResult r = [b.lastActive ?: NSDate.distantPast compare:a.lastActive ?: NSDate.distantPast];
        return r != NSOrderedSame ? r : [a.sessionID compare:b.sessionID];
    }];
    @synchronized (self) { _all = all; _byPid = byPid; _byID = byID; _liveStarts = liveStarts; _readAt = NSDate.date; _reads++; }
}

- (NSArray<MMSession *> *)all { @synchronized (self) { return _all; } }
- (MMSession *)forPid:(pid_t)pid { @synchronized (self) { return _byPid[@(pid)]; } }
- (MMSession *)withID:(NSString *)sessionID { @synchronized (self) { return sessionID ? _byID[sessionID] : nil; } }

static BOOL Inside(NSString *cwd, NSString *folder) {
    if (!cwd.length || !folder.length) return NO;
    NSString *f = [folder hasSuffix:@"/"] && folder.length > 1 ? [folder substringToIndex:folder.length - 1] : folder;
    if ([f isEqualToString:@"/"]) return [cwd hasPrefix:f];
    return [cwd isEqualToString:f] || [cwd hasPrefix:[f stringByAppendingString:@"/"]];
}

- (MMSession *)latestIn:(NSString *)folder {
    for (MMSession *s in self.all) if (Inside(s.cwd, folder)) return s;   // all is newest first
    return nil;
}

/// The session that was open at t in one of the folders: it started at most 5 seconds after t and was written
/// to at most a minute before, as LocoHost's Intel counts it. A session in the folder itself beats one inside it,
/// then the one that started last.
- (MMSession *)openAt:(NSDate *)t inFolders:(NSArray<NSString *> *)folders {
    MMSession *best = nil; BOOL bestExact = NO;
    for (MMSession *s in self.all) {
        if (!s.started || !s.lastActive) continue;
        if ([s.started timeIntervalSinceDate:t] > 5 || [s.lastActive timeIntervalSinceDate:t] < -60) continue;
        BOOL exact = NO, inside = NO;
        for (NSString *f in folders) { if ([s.cwd isEqualToString:f]) exact = YES; if (Inside(s.cwd, f)) inside = YES; }
        if (!inside) continue;
        if (!best || (exact && !bestExact) || (exact == bestExact && [s.started compare:best.started] == NSOrderedDescending)) { best = s; bestExact = exact; }
    }
    return best;
}

@end

#pragma mark Agent events

@interface MMAgentEvent ()
@property (readwrite, copy) NSString *agent, *event, *sessionID, *cwd;
@property (readwrite) pid_t ppid;
@property (readwrite) NSDate *at;
@end
@implementation MMAgentEvent
@end

/// The cmux CLI. MINMACS_CMUX names another one in a test home, which tests use for a fake.
static NSString *CmuxPath(void) {
    NSString *p = FakeCmux();
    if (p) return p;
    for (NSString *c in @[@"/Applications/cmux.app/Contents/Resources/bin/cmux",
                          [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/cmux.app/Contents/Resources/bin/cmux"]])
        if ([NSFileManager.defaultManager isExecutableFileAtPath:c]) return c;
    return nil;
}

/// The reader is behind a flag in phase 1: the pref core.cmuxEvents, or MINMACS_CMUX_EVENTS=1.
static BOOL EventsWanted(void) {
    if ([EnvVar("MINMACS_CMUX_EVENTS") isEqualToString:@"1"]) return YES;
    return MMPrefBool(@"core.cmuxEvents", NO);
}

/// TESTS.md question 8: no password is needed in cmux's automation mode, its default. Read from cmux's prefs
/// without running cmux. A fake named by MINMACS_CMUX skips this, so a test never depends on the real cmux.
static BOOL CmuxModeOK(void) {
    if (FakeCmux()) return YES;
    CFPropertyListRef v = CFPreferencesCopyAppValue(CFSTR("socketControlMode"), CFSTR("com.cmuxterm.app"));
    BOOL ok = !v || (CFGetTypeID(v) == CFStringGetTypeID() && [(__bridge NSString *)v isEqualToString:@"automation"]);
    if (v) CFRelease(v);
    return ok;
}

@implementation MMAgentEvents {
    NSMutableDictionary<NSUUID *, void (^)(MMAgentEvent *)> *_observers;
    NSTask *_task;
    NSMutableData *_buffer;
    BOOL _discardFrame;
    BOOL _started;
    NSString *_why;
}

+ (instancetype)shared {
    static MMAgentEvents *e; static dispatch_once_t once;
    dispatch_once(&once, ^{ e = [MMAgentEvents new]; });
    return e;
}

- (instancetype)init {
    if ((self = [super init])) { _observers = [NSMutableDictionary new]; _buffer = [NSMutableData new]; }
    return self;
}

- (id)observe:(void (^)(MMAgentEvent *))block {
    NSUUID *token = [NSUUID UUID];
    @synchronized (_observers) { _observers[token] = [block copy]; }
    return token;
}

- (void)stopObserving:(id)token {
    if (!token) return;
    @synchronized (_observers) { [_observers removeObjectForKey:token]; }
}

- (NSString *)unavailableReason { @synchronized (self) { return _why; } }

- (void)start {
    @synchronized (self) {
        if (_started) return;
        if (!EventsWanted()) { _why = @"cmux events are off"; return; }
        if (!CmuxPath()) { _why = @"cmux is not installed"; return; }
        if (!CmuxModeOK()) { _why = @"cmux asks for a password outside automation mode"; return; }
        _started = YES; _why = nil;
    }
    dispatch_async(MMQueue(@"core", @"events", QOS_CLASS_UTILITY), ^{ [self launch]; });
}

- (void)stop {
    NSTask *t;
    @synchronized (self) { _started = NO; t = _task; _task = nil; }
    if (t.running) [t terminate];
}

/// One `cmux events` child for the app's life. --reconnect keeps it across cmux restarts, and the cursor file
/// in the support folder resumes where the last launch stopped. When the child ends anyway, it starts again later.
- (void)launch {
    @synchronized (self) { if (!_started || _task) return; }
    NSString *cmux = CmuxPath();
    if (!cmux) {
        @synchronized (self) { _started = NO; _why = @"cmux is not installed"; }
        return;
    }
    NSString *cursor = [MMSupportDir() stringByAppendingPathComponent:@"cmux.cursor"];
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:cmux];
    t.arguments = @[@"events", @"--category", @"agent", @"--cursor-file", cursor, @"--reconnect", @"--no-heartbeat", @"--no-ack"];
    NSPipe *out = [NSPipe pipe];
    t.standardOutput = out;
    t.standardError = [NSFileHandle fileHandleWithNullDevice];
    t.standardInput = [NSFileHandle fileHandleWithNullDevice];
    __weak MMAgentEvents *weak = self;
    __weak NSTask *task = t;
    out.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *d = h.availableData;
        if (!d.length) { h.readabilityHandler = nil; return; }
        dispatch_async(MMQueue(@"core", @"events", QOS_CLASS_UTILITY), ^{
            MMAgentEvents *me = weak;
            NSTask *source = task;
            if (!me || !source) return;
            @synchronized (me) { if (me->_task != source) return; }
            [me take:d];
        });
    };
    t.terminationHandler = ^(NSTask *ended) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), MMQueue(@"core", @"events", QOS_CLASS_UTILITY), ^{
            MMAgentEvents *me = weak;
            if (!me) return;
            @synchronized (me) { if (me->_task == ended) me->_task = nil; }
            [me launch];
        });
    };
    @synchronized (self) {
        if (!_started) return;
        if (![t launchAndReturnError:nil]) {
            out.fileHandleForReading.readabilityHandler = nil;
            _started = NO;
            _why = @"cmux events did not start";
            return;
        }
        [_buffer setLength:0];
        _discardFrame = NO;
        _task = t;
    }
}

/// Splits the stream into lines and keeps only the event name, session id, cwd, parent pid and time.
- (void)take:(NSData *)d {
    static const NSUInteger kMaxFrame = 1024 * 1024;
    [_buffer appendData:d];
    NSData *nl = [NSData dataWithBytes:"\n" length:1];
    for (;;) {
        NSRange r = [_buffer rangeOfData:nl options:0 range:NSMakeRange(0, _buffer.length)];
        if (r.location == NSNotFound) break;
        NSData *line = !_discardFrame && r.location <= kMaxFrame ? [_buffer subdataWithRange:NSMakeRange(0, r.location)] : nil;
        _discardFrame = NO;
        [_buffer replaceBytesInRange:NSMakeRange(0, r.location + 1) withBytes:NULL length:0];
        MMAgentEvent *e = [MMAgentEvents eventFromFrame:line];
        if (!e) continue;
        NSArray *blocks;
        @synchronized (_observers) { blocks = _observers.allValues; }
        for (void (^b)(MMAgentEvent *) in blocks) b(e);
    }
    if (_buffer.length > kMaxFrame) {
        [_buffer setLength:0];
        _discardFrame = YES;   // discard this frame's remaining bytes through its newline
    }
}

+ (MMAgentEvent *)eventFromFrame:(NSData *)line {
    NSDictionary *j = line.length ? [NSJSONSerialization JSONObjectWithData:line options:0 error:nil] : nil;
    if (![j isKindOfClass:NSDictionary.class]) return nil;
    NSString *name = Str(j[@"name"]);
    if (![name hasPrefix:@"agent.hook."] || name.length == @"agent.hook.".length) return nil;
    NSDictionary *p = [j[@"payload"] isKindOfClass:NSDictionary.class] ? j[@"payload"] : @{};
    MMAgentEvent *e = [MMAgentEvent new];
    e.event = [name substringFromIndex:@"agent.hook.".length];
    NSString *src = Str(j[@"source"]) ?: Str(p[@"_source"]);
    e.agent = [src isEqualToString:@"claude"] ? @"claude-code" : src;
    e.sessionID = Str(p[@"session_id"]);
    e.cwd = Str(p[@"cwd"]);
    id pp = p[@"_ppid"];
    e.ppid = [pp isKindOfClass:NSString.class] ? FilePid(pp) : JSONPid(pp);
    e.at = j[@"occurred_at"] ? ISODate(Str(j[@"occurred_at"])) : NSDate.date;
    if (!e.at) return nil;
    return e;
}

@end
