// MMSessions and MMAgentEvents, patterns P19 to P22, and P64, MMHookIngest. No hook ships, decision 11: a person adds one.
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
#import <sys/stat.h>
#import <CoreServices/CoreServices.h>
#import <stdatomic.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>


static const NSTimeInterval kSessionWindow = 30 * 86400;   // older transcripts are left out, as WorkForest does

@interface MMFactCache (MMKnowSave)
- (void)save;
@end

@interface MMSession ()
@property (readwrite, copy) NSString *agent, *sessionID, *title, *cwd, *branch, *transcript, *liveStatus;
@property (readwrite) NSDate *started, *lastActive;
@property (readwrite) pid_t pid;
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

static NSString *Text(NSData *d) {
    return d ? ([[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding]) : nil;
}

/// The last bytes of a file, for keys an agent appends late, such as Claude Code's aiTitle.
static NSData *Tail(NSString *path, NSUInteger max) { return MMReadPlain(path, max, MMPlainTail); }

/// A status file is a few hundred bytes. One past this is no status file of Claude Code's.
static const NSUInteger kStatusFileMax = 1024 * 1024;

/// YES when path is a plain file, or a link to one. SQLite opens its files with no O_NONBLOCK, so a database, or its
/// -wal, -shm or -journal file, that is a named pipe would hold the open for ever: such a database is not opened at all.
static BOOL PlainOrMissing(NSString *path, BOOL *exists) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) { if (exists) *exists = NO; return errno == ENOENT; }
    if (exists) *exists = YES;
    return S_ISREG(st.st_mode);
}

/// Issue #52. The value of the first or last `"key":` in d whose string value is whole, as the pattern
/// "key":\s*"((?:[^"\\]|\\.)*)" found it in the decoded text before, or with plain "key":\s*"([^"]+)". It reads the
/// bytes where they lie: before, a transcript's 64 KB head and 512 KB tail were each decoded to a string and searched
/// with a regular expression on every write to it, which was most of a rebuild's CPU while an agent worked.
/// The quotes and backslashes it looks for are ASCII, so no UTF-8 sequence holds one, and the value's bytes are the
/// ones the text held. The value is decoded alone, as UTF-8 or else Latin-1, as Text decodes a whole read.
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

static NSString *JSONValueIn(NSData *d, const char *key, BOOL last, BOOL plain) {
    if (!d.length) return nil;
    char needle[64];
    int nl = snprintf(needle, sizeof needle, "\"%s\":", key);
    if (nl <= 0 || nl >= (int)sizeof needle) return nil;
    const char *b = d.bytes, *end = b + d.length;
    NSString *found = nil;
    for (const char *at = b; at < end; ) {
        const char *hit = Find(at, (size_t)(end - at), needle, (size_t)nl);
        if (!hit) break;
        at = hit + 1;
        const char *q = hit + nl;
        while (q < end && (*q == ' ' || *q == '\t' || *q == '\n' || *q == '\r' || *q == '\f' || *q == '\v')) q++;
        if (q >= end || *q != '"') continue;
        const char *v = ++q;
        BOOL whole = NO;
        while (q < end) {
            if (*q == '"') { whole = plain ? q > v : YES; break; }
            if (!plain && *q == '\\') {
                if (q + 1 >= end || q[1] == '\n' || q[1] == '\r') break;   // a regex's . takes no line end
                q += 2;
                continue;
            }
            q++;
        }
        if (!whole) continue;
        NSData *raw = [NSData dataWithBytesNoCopy:(void *)v length:(NSUInteger)(q - v) freeWhenDone:NO];
        found = Text(raw);
        if (!last) return found;
        at = q + 1;   // a key inside a matched value always follows a backslash, so it can be no match
    }
    return found;
}

/// A JSON string value as written, with its escapes undone.
static NSString *Unescape(NSString *raw) {
    if (!raw) return nil;
    NSString *wrapped = [NSString stringWithFormat:@"[\"%@\"]", raw];
    NSArray *a = [NSJSONSerialization JSONObjectWithData:[wrapped dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    return [a.firstObject isKindOfClass:NSString.class] ? a.firstObject : raw;
}

/// The form every agent writes, 2026-11-24T21:47:01.123Z or with an offset, read with timegm. NSISO8601DateFormatter
/// goes through ICU at about 20 us a call, and the tail of a transcript asks once for each line with a tool use.
/// NO for any other form, which the formatter reads.
static BOOL FastISO(NSString *s, double *out) {
    char b[40];
    if (s.length < 20 || s.length >= sizeof b || ![s getCString:b maxLength:sizeof b encoding:NSASCIIStringEncoding]) return NO;
    size_t n = strlen(b);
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

static NSDate *Millis(id v) { return [v isKindOfClass:NSNumber.class] && [v doubleValue] > 0 ? [NSDate dateWithTimeIntervalSince1970:[v doubleValue] / 1000] : nil; }
static NSString *Str(id v) { return [v isKindOfClass:NSString.class] && [v length] ? v : nil; }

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
    if (!s.length) return 0;
    struct tm tm; memset(&tm, 0, sizeof tm);
    if (!strptime(s.UTF8String, "%a %b %d %H:%M:%S %Y", &tm)) return 0;
    tm.tm_isdst = -1;
    time_t t = utc ? timegm(&tm) : mktime(&tm);
    return t > 0 ? (uint64_t)t : 0;
}

/// YES when procStart names the process that runs now, read as UTC or as local time, within a second.
static BOOL SameStart(uint64_t running, NSString *procStart) {
    if (!running) return NO;
    uint64_t u = ParseProcStart(procStart, YES), l = ParseProcStart(procStart, NO);
    if (!u && !l) return YES;   // no procStart to check: the pid runs, which is all the file says
    for (int i = 0; i < 2; i++) {
        uint64_t c = i ? l : u;
        if (c && (running > c ? running - c : c - running) <= 1) return YES;
    }
    return NO;
}

/// The modification time and size of path from one stat, with no extended attributes read. NO when it is missing, or
/// when it is no plain file, issue #96: a named pipe, a socket or a device under a session's name is no session.
static BOOL StatOf(NSString *path, NSTimeInterval *mtime, unsigned long long *size) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return NO;
    if (mtime) *mtime = st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9;
    if (size) *size = (unsigned long long)st.st_size;
    return YES;
}

static NSString *FileFingerprint(NSString *path, NSDate **mtime) {
    NSTimeInterval m; unsigned long long size;
    if (!StatOf(path, &m, &size)) return nil;
    if (mtime) *mtime = [NSDate dateWithTimeIntervalSince1970:m];
    return [NSString stringWithFormat:@"%.0f:%llu", m, size];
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

#pragma mark Claude Code

static const NSUInteger kTailBytes = 512 * 1024;

/// The tool names whose input names a file the agent wrote.
static BOOL EditTool(NSString *name) { return [@[@"Edit", @"Write", @"MultiEdit", @"NotebookEdit"] containsObject:name ?: @""]; }

/// What a session did in the hour before its newest line, from the tail already read for its title, so no byte more is
/// read: the time of each tool use, and each file an edit tool wrote with the time it last did. Only a line that holds
/// a tool use has its time read. Anything older than that hour can never be recent, so it is not kept, and an idle
/// transcript keeps next to nothing. `whole` says the tail is the whole file; else its first line is cut and skipped,
/// and tailFrom is the time of its first whole line: the tail says nothing of what came before it.
/// YES when the "tool_use" at `at` is the value of a "type" key, with or without space around the colon.
static BOOL IsToolType(const char *start, const char *at) {
    const char *p = at - 1;
    while (p >= start && (*p == ' ' || *p == '\t')) p--;
    if (p < start || *p != ':') return NO;
    p--;
    while (p >= start && (*p == ' ' || *p == '\t')) p--;
    return p - 5 >= start && !memcmp(p - 5, "\"type\"", 6);
}

static void TailActivity(NSData *tail, BOOL whole, NSMutableDictionary *f) {
    if (!tail.length) return;
    const char *b = tail.bytes, *end = b + tail.length, *line = b;
    if (!whole) { const char *nl = memchr(b, '\n', (size_t)(end - b)); if (!nl) return; line = nl + 1; }
    static const char kTool[] = "\"tool_use\"";
    NSMutableArray<NSNumber *> *tools = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSNumber *> *edits = [NSMutableDictionary new];
    double first = 0, newest = 0;
    const char *lastLine = NULL, *lastEnd = NULL;
    while (line < end) {
        const char *nl = memchr(line, '\n', (size_t)(end - line));
        if (!nl) break;   // the line being written is not whole yet
        NSData *d = [NSData dataWithBytesNoCopy:(void *)line length:(NSUInteger)(nl - line) freeWhenDone:NO];
        if (!first && !whole) first = ISODate(JSONValueIn(d, "timestamp", YES, YES)).timeIntervalSince1970;
        if (nl > line) { lastLine = line; lastEnd = nl; }
        if (Find(line, (size_t)(nl - line), kTool, sizeof kTool - 1)) {
            double t = ISODate(JSONValueIn(d, "timestamp", YES, YES)).timeIntervalSince1970;
            for (const char *at = line; t > 0 && (at = Find(at, (size_t)(nl - at), kTool, sizeof kTool - 1)); at += sizeof kTool - 1) {
                if (!IsToolType(line, at)) continue;
                [tools addObject:@(t)];
                NSData *rest = [NSData dataWithBytesNoCopy:(void *)at length:(NSUInteger)(nl - at) freeWhenDone:NO];
                if (!EditTool(JSONValueIn(rest, "name", NO, YES))) continue;
                NSString *file = Unescape(JSONValueIn(rest, "file_path", NO, NO) ?: JSONValueIn(rest, "notebook_path", NO, NO));
                if (file.length) edits[file] = @(MAX(t, [edits[file] doubleValue]));
            }
            newest = MAX(newest, t);
        }
        line = nl + 1;
    }
    if (lastLine) {
        NSData *d = [NSData dataWithBytesNoCopy:(void *)lastLine length:(NSUInteger)(lastEnd - lastLine) freeWhenDone:NO];
        newest = MAX(newest, ISODate(JSONValueIn(d, "timestamp", YES, YES)).timeIntervalSince1970);
    }
    double since = newest - 3600;
    NSMutableArray<NSNumber *> *recent = [NSMutableArray new];
    for (NSNumber *t in tools) if (t.doubleValue >= since) [recent addObject:t];
    NSMutableDictionary<NSString *, NSNumber *> *wrote = [NSMutableDictionary new];
    for (NSString *k in edits) if (edits[k].doubleValue >= since) wrote[k] = edits[k];
    f[@"toolTimes"] = recent;
    f[@"edits"] = wrote;
    if (first > 0) f[@"tailFrom"] = @(first);
}

/// One transcript's facts, read once per change of size or time through the fact cache.
static NSDictionary *ClaudeTranscriptFacts(NSString *path) {
    NSData *head = Head(path, 64 * 1024);
    NSMutableDictionary *f = [NSMutableDictionary new];
    f[@"id"] = path.lastPathComponent.stringByDeletingPathExtension;
    NSString *cwd = Unescape(JSONValueIn(head, "cwd", NO, NO));
    if (cwd) f[@"cwd"] = cwd;
    NSString *branch = Unescape(JSONValueIn(head, "gitBranch", NO, NO));
    if (branch) f[@"branch"] = branch;
    NSDate *start = ISODate(JSONValueIn(head, "timestamp", NO, YES));
    if (start) f[@"started"] = @(start.timeIntervalSince1970);
    NSData *tail = Tail(path, kTailBytes);
    NSString *title = Unescape(JSONValueIn(tail, "aiTitle", YES, NO));
    if (title) f[@"title"] = title;
    TailActivity(tail, tail.length < kTailBytes, f);   // a shorter file is read whole
    return f;
}

#pragma mark pi

/// The header line of a pi session: {"type":"session","id":...,"cwd":...,"timestamp":...}, as LocoHost's Intel reads it.
static NSDictionary *PiFacts(NSString *path) {
    NSString *head = Text(Head(path, 16 * 1024));
    NSString *first = [head componentsSeparatedByString:@"\n"].firstObject;
    NSDictionary *j = first ? [NSJSONSerialization JSONObjectWithData:[first dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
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
    NSMutableString *s = [NSMutableString new];
    for (NSUInteger i = 0; i < path.length; i++) {
        unichar c = [path characterAtIndex:i];
        if (c == '%' || c == '?' || c == '#' || c == ' ') [s appendFormat:@"%%%02X", c];
        else [s appendFormat:@"%C", c];
    }
    return s;
}

/// TESTS.md question 10. mode=ro needs the -shm file, which exists while Codex has the database open.
/// Without it a read-only connection cannot create one, so immutable=1 is used, which is safe while nothing writes.
static sqlite3 *OpenCodexDB(NSString *path, NSString **modeOut) {
    BOOL there = NO, shm = NO;
    if (!PlainOrMissing(path, &there) || !there) return NULL;
    // With -shm there, the read is mode=ro, and SQLite's first read looks for a hot journal at -journal.
    for (NSString *x in @[@"-wal", @"-journal"])
        if (!PlainOrMissing([path stringByAppendingString:x], NULL)) return NULL;
    if (!PlainOrMissing([path stringByAppendingString:@"-shm"], &shm)) return NULL;
    NSString *mode = shm ? @"mode=ro" : @"immutable=1";
    if (modeOut) *modeOut = mode;
    NSString *uri = [NSString stringWithFormat:@"file:%@?%@", URIPath(path), mode];
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(uri.UTF8String, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, NULL) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        return NULL;
    }
    sqlite3_busy_timeout(db, 200);
    return db;
}

static NSString *Col(sqlite3_stmt *st, int i) {
    const unsigned char *t = sqlite3_column_text(st, i);
    return t ? @((const char *)t) : nil;
}

/// Every thread updated in the window, with its newest turn's status. Read-only, and it never walks rollout folders.
static NSArray<MMSession *> *CodexSessions(NSString **modeOut) {
    NSString *home = CodexDir();
    sqlite3 *db = OpenCodexDB([home stringByAppendingPathComponent:@"state_5.sqlite"], modeOut);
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
            s.sessionID = Col(st, 0);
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

    db = OpenCodexDB([home stringByAppendingPathComponent:@"thread_history_1.sqlite"], NULL);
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
                if (t > s.lastActive.timeIntervalSince1970) s.lastActive = [NSDate dateWithTimeIntervalSince1970:t];
            }
        }
        sqlite3_finalize(st);
    }
    if (db) sqlite3_close(db);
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
                if (StatOf(p, &m, NULL)) [list addObject:@[p, @(m)]];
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
    [(__bridge MMSessions *)info noteChanges:n paths:(char **)paths flags:flags];
}

/// FSEvents names /var and /tmp by their real paths under /private. Both sides drop that, so they compare.
static NSString *Plain(NSString *p) {
    if ([p hasPrefix:@"/private/var/"] || [p hasPrefix:@"/private/tmp/"]) p = [p substringFromIndex:8];
    return [p hasSuffix:@"/"] && p.length > 1 ? [p substringToIndex:p.length - 1] : p;
}

/// YES when a change at path can move the index: Claude Code's project or status folders, Codex's databases in its
/// home folder itself, or a pi session folder. Codex's rollout folders and the rest of ~/.claude are left out.
/// dirs holds those four folders as startWatching found them. A folder that was missing then counts once it exists.
static BOOL Matters(NSString *path, NSArray<NSString *> *dirs, NSMutableSet<NSString *> *missing) {
    NSString *p = Plain(path);
    for (NSUInteger i = 0; i < dirs.count; i++) {
        NSString *d = dirs[i];
        if ([p isEqualToString:d]) return YES;
        if (i != 2 && [p hasPrefix:[d stringByAppendingString:@"/"]]) return YES;   // inside, except under Codex's home
    }
    for (NSString *d in missing.allObjects)
        if ([d hasPrefix:[p stringByAppendingString:@"/"]] && [NSFileManager.defaultManager fileExistsAtPath:d]) {
            [missing removeObject:d];
            return YES;
        }
    return NO;
}

- (void)noteChanges:(size_t)n paths:(char **)paths flags:(const FSEventStreamEventFlags *)flags {
    NSArray<NSString *> *dirs;
    NSMutableSet<NSString *> *missing;
    @synchronized (self) { dirs = _watchDirs; missing = _missingDirs; }
    if (dirs.count != 4) return;
    BOOL any = NO;
    for (size_t i = 0; i < n && !any; i++) {
        if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged |
                        kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)) { any = YES; break; }
        any = Matters(@(paths[i]), dirs, missing);   // the watch queue is serial, so missing needs no lock
    }
    if (!any) return;
    // Issue #52. The post says whether only Claude Code's transcripts changed, so Core can leave such a change to the
    // next pass's build: an agent at work appends to its transcript every second or so.
    NSString *projects = [dirs[0] stringByAppendingString:@"/"];
    BOOL transcriptsOnly = YES;
    @synchronized (self) {
        BOOL wasDirty = atomic_load(&_dirty);
        for (size_t i = 0; i < n; i++) {
            NSString *p = Plain(@(paths[i]));
            if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged |
                            kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)) { _allDirty = YES; transcriptsOnly = NO; }
            // A path that cannot move the index, such as a Codex rollout under its home folder, or anything under the
            // folder a missing one is watched from, says nothing about what changed.
            if (![p hasPrefix:projects] && Matters(p, dirs, missing)) transcriptsOnly = NO;
            [_dirtyDirs addObject:p];
        }
        _transcriptsOnly = (wasDirty ? _transcriptsOnly : YES) && transcriptsOnly;
    }
    atomic_store(&_dirty, true);
    [NSNotificationCenter.defaultCenter postNotificationName:MMSessionsDidChangeNotification object:self
                                                      userInfo:@{MMSessionsTranscriptsOnlyKey: @(transcriptsOnly)}];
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
        _watchQ = MMQueue(@"core", @"sessions.watch", QOS_CLASS_UTILITY);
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
    dispatch_sync(_watchQ, ^{ FSEventStreamRelease(s); });   // no callback runs once this returns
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

- (NSDictionary *)factsFor:(NSString *)path reader:(NSDictionary *(^)(NSString *))reader mtime:(NSDate **)mtime {
    struct stat st;
    BOOL known = stat(path.fileSystemRepresentation, &st) == 0;
    NSString *fp = FileFingerprint(path, mtime);
    if (!fp) return nil;
    NSArray *last = _parsed[path];
    double now = NSDate.date.timeIntervalSince1970;
    if (!_parseAll && known && last && [last[0] unsignedLongLongValue] == (uint64_t)st.st_ino &&
        (uint64_t)st.st_size >= [last[1] unsignedLongLongValue] &&
        now - [last[2] doubleValue] < MMSessionsGrownParseEvery()) return last[3];
    // "a2": the facts gained what a session did in its last hour, so a value kept by an older MinMacs is read again.
    NSDictionary *facts = [_facts valueFor:path fingerprint:[fp stringByAppendingString:@":a2"] orCompute:^NSDictionary *{ Opening(path); return reader(path); } wait:YES];
    if (!_parsed) _parsed = [NSMutableDictionary new];
    if (known && facts) _parsed[path] = @[@((uint64_t)st.st_ino), @((uint64_t)st.st_size), @(now), facts];
    else [_parsed removeObjectForKey:path];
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
    atomic_store(&_dirty, false);   // a change from now on asks for another read
    NSSet<NSString *> *dirty;
    BOOL everything;
    @synchronized (self) {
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
    NSMutableDictionary<NSString *, NSString *> *claudeFiles = [NSMutableDictionary new];   // session id: transcript

    // P19. Claude Code transcripts: <config>/projects/<folder>/<session>.jsonl.
    NSString *claude = ClaudeDir();
    NSString *projects = [claude stringByAppendingPathComponent:@"projects"];
    // D3: a session folder on a removable or network volume, or in Documents, is left alone without Full Disk Access.
    NSArray<NSString *> *listed = MMBackgroundReadWhyNot(projects) ? @[] : [self jsonlIn:projects since:since all:everything dirty:dirty];
    for (NSString *f in listed) {
        NSDate *m = nil;
        NSDictionary *facts = [self factsFor:f reader:^NSDictionary *(NSString *p) { return ClaudeTranscriptFacts(p); } mtime:&m];
        if (!facts[@"id"]) continue;
        [live addObject:f];
        MMSession *s = [MMSession new];
        s.agent = @"claude-code"; s.sessionID = facts[@"id"]; s.cwd = facts[@"cwd"]; s.branch = facts[@"branch"];
        s.title = facts[@"title"]; s.transcript = f; s.lastActive = m;
        s.started = facts[@"started"] ? [NSDate dateWithTimeIntervalSince1970:[facts[@"started"] doubleValue]] : m;
        s.toolUseTimes = [facts[@"toolTimes"] isKindOfClass:NSArray.class] ? facts[@"toolTimes"] : nil;
        s.edits = [facts[@"edits"] isKindOfClass:NSDictionary.class] ? facts[@"edits"] : nil;
        s.activityFrom = [facts[@"tailFrom"] isKindOfClass:NSNumber.class] ? [NSDate dateWithTimeIntervalSince1970:[facts[@"tailFrom"] doubleValue]] : nil;
        MMSession *old = byID[s.sessionID];
        if (!old || [s.lastActive compare:old.lastActive] == NSOrderedDescending) byID[s.sessionID] = s;
        claudeFiles[s.sessionID] = f;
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
        NSString *path = [sdir stringByAppendingPathComponent:name];
        // The JSON of the file's last read while it is the same file with the same size and change time: one stat.
        struct stat st;
        if (stat(path.fileSystemRepresentation, &st) != 0) continue;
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
        pid_t pid = [j[@"pid"] isKindOfClass:NSNumber.class] ? [j[@"pid"] intValue] : name.stringByDeletingPathExtension.intValue;
        NSString *sid = Str(j[@"sessionId"]);
        if (!sid) continue;
        uint64_t running = StartSec(pid);
        BOOL alive = SameStart(running, Str(j[@"procStart"]));
        if (alive) liveStarts[@(pid)] = @(running);
        MMSession *s = byID[sid] ?: [MMSession new];
        s.agent = @"claude-code"; s.sessionID = sid;
        s.cwd = Str(j[@"cwd"]) ?: s.cwd;
        s.title = s.title ?: Str(j[@"name"]);
        s.started = Millis(j[@"startedAt"]) ?: s.started;
        NSDate *upd = Millis(j[@"statusUpdatedAt"]) ?: Millis(j[@"updatedAt"]);
        if (upd && (!s.lastActive || [upd compare:s.lastActive] == NSOrderedDescending)) s.lastActive = upd;
        s.lastActive = s.lastActive ?: s.started;
        s.transcript = s.transcript ?: claudeFiles[sid];
        if (alive) {
            s.pid = pid;
            // TESTS.md question 9: busy, waiting, idle and shell. Any other word is kept and reads unknown.
            s.liveStatus = Str(j[@"status"]);
            byPid[@(pid)] = s;
        }
        byID[sid] = s;
    }

    _statusRead = statusRead;

    // P21. Codex threads and their newest turns.
    if (!MMBackgroundReadWhyNot(CodexDir())) { Opening(CodexDir()); for (MMSession *s in CodexSessions(NULL)) byID[s.sessionID] = s; }

    // pi: <sessions>/--<folder>--/<time>_<id>.jsonl.
    NSString *pi = PiSessionsDir();
    for (NSString *f in MMBackgroundReadWhyNot(pi) ? @[] : [self jsonlIn:pi since:since all:everything dirty:dirty]) {
        NSDate *m = nil;
        NSDictionary *facts = [self factsFor:f reader:^NSDictionary *(NSString *p) { return PiFacts(p); } mtime:&m];
        if (!facts[@"id"]) continue;
        [live addObject:f];
        MMSession *s = [MMSession new];
        s.agent = @"pi"; s.sessionID = facts[@"id"]; s.cwd = facts[@"cwd"]; s.transcript = f; s.lastActive = m;
        s.started = facts[@"started"] ? [NSDate dateWithTimeIntervalSince1970:[facts[@"started"] doubleValue]] : m;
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

@interface MMAgentEvents ()
- (void)readSpool:(BOOL)prime;
@end

@implementation MMAgentEvents {
    NSMutableDictionary<NSUUID *, void (^)(MMAgentEvent *)> *_observers;
    NSTask *_task;
    NSMutableData *_buffer;
    BOOL _started;
    NSString *_why;
    BOOL _spoolWanted;                                   // under @synchronized (self): start ran and stop did not
    FSEventStreamRef _spool;                             // under @synchronized (self)
    NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *_spoolAt;   // file name to [inode, offset read], events queue only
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
        if (!_spoolWanted) {
            _spoolWanted = YES;
            dispatch_async(MMQueue(@"core", @"events", QOS_CLASS_UTILITY), ^{ [self openSpool]; });
        }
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
    FSEventStreamRef s;
    @synchronized (self) { _started = NO; t = _task; _task = nil; _spoolWanted = NO; s = _spool; _spool = NULL; }
    if (t.running) [t terminate];
    if (!s) return;
    FSEventStreamStop(s);
    FSEventStreamInvalidate(s);
    // A callback already queued runs before the release. It only reads the spool, and this object lives on.
    dispatch_async(MMQueue(@"core", @"events", QOS_CLASS_UTILITY), ^{ FSEventStreamRelease(s); });
}

#pragma mark The hook spool

/// The spool `minmacs hook <agent>` appends to: one <agent>.jsonl per harness in the support folder's events.
static NSString *SpoolDir(void) { return [MMSupportDir() stringByAppendingPathComponent:@"events"]; }
static const off_t kSpoolMax = 256 * 1024;   // a spool this long is moved to <agent>.jsonl.old before the next line
static const NSUInteger kSpoolLine = 512;    // one spool line at most, its newline counted

static void SpoolChanged(ConstFSEventStreamRef stream, void *info, size_t n, void *paths,
                         const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
    [(__bridge MMAgentEvents *)info readSpool:NO];
}

/// On the events queue. Notes where each spool file ends, then watches the folder, so only new lines are read:
/// a line read at an earlier launch is never counted again, as a SubagentStart would be.
- (void)openSpool {
    @synchronized (self) { if (!_spoolWanted || _spool) return; }
    NSString *dir = SpoolDir();
    mkdir(dir.fileSystemRepresentation, 0700);
    [self readSpool:YES];
    FSEventStreamContext ctx = { .info = (__bridge void *)self };
    FSEventStreamRef s = FSEventStreamCreate(NULL, SpoolChanged, &ctx, (__bridge CFArrayRef)@[dir], kFSEventStreamEventIdSinceNow,
                                             0.3, kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents);
    if (!s) return;
    FSEventStreamSetDispatchQueue(s, MMQueue(@"core", @"events", QOS_CLASS_UTILITY));
    if (!FSEventStreamStart(s)) { FSEventStreamInvalidate(s); FSEventStreamRelease(s); return; }
    @synchronized (self) {
        if (!_spoolWanted) { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); return; }
        _spool = s;
    }
    [self readSpool:NO];   // a line written while the watch began
}

/// On the events queue. Reads the whole lines each <agent>.jsonl gained since the last read. With prime, only notes
/// where each ends. A file with another inode, or shorter than before, was moved aside by the hook: read from its start.
- (void)readSpool:(BOOL)prime {
    NSString *dir = SpoolDir();
    if (!_spoolAt) _spoolAt = [NSMutableDictionary new];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] ?: @[]) {
        if (![name.pathExtension isEqualToString:@"jsonl"]) continue;
        NSString *path = [dir stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) continue;
        NSArray<NSNumber *> *was = _spoolAt[name];
        off_t from = was && was[0].unsignedLongLongValue == st.st_ino && was[1].longLongValue <= st.st_size ? was[1].longLongValue : 0;
        if (prime || st.st_size - from > 2 * kSpoolMax) from = st.st_size;
        NSData *d = nil;
        if (st.st_size > from) {
            NSFileHandle *h = [NSFileHandle fileHandleForReadingAtPath:path];
            if ([h seekToOffset:(unsigned long long)from error:nil]) d = [h readDataUpToLength:(NSUInteger)(st.st_size - from) error:nil];
            [h closeAndReturnError:nil];
        }
        NSUInteger used = 0;
        const char *b = d.bytes;
        for (NSUInteger i = 0; i < d.length; i++) {
            if (b[i] != '\n') continue;
            [self deliver:[MMAgentEvents eventFromFrame:[d subdataWithRange:NSMakeRange(used, i - used)]]];
            used = i + 1;
        }
        _spoolAt[name] = @[@(st.st_ino), @(from + (off_t)used)];
    }
}

- (void)deliver:(MMAgentEvent *)e {
    if (!e) return;
    NSArray *blocks;
    @synchronized (_observers) { blocks = _observers.allValues; }
    for (void (^b)(MMAgentEvent *) in blocks) b(e);
}

/// One `cmux events` child for the app's life. --reconnect keeps it across cmux restarts, and the cursor file
/// in the support folder resumes where the last launch stopped. When the child ends anyway, it starts again later.
- (void)launch {
    @synchronized (self) { if (!_started || _task) return; }
    NSString *cursor = [MMSupportDir() stringByAppendingPathComponent:@"cmux.cursor"];
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:CmuxPath()];
    t.arguments = @[@"events", @"--category", @"agent", @"--cursor-file", cursor, @"--reconnect", @"--no-heartbeat", @"--no-ack"];
    NSPipe *out = [NSPipe pipe];
    t.standardOutput = out;
    t.standardError = [NSFileHandle fileHandleWithNullDevice];
    t.standardInput = [NSFileHandle fileHandleWithNullDevice];
    __weak MMAgentEvents *weak = self;
    out.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *d = h.availableData;
        if (!d.length) { h.readabilityHandler = nil; return; }
        dispatch_async(MMQueue(@"core", @"events", QOS_CLASS_UTILITY), ^{ [weak take:d]; });
    };
    t.terminationHandler = ^(NSTask *ended) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), MMQueue(@"core", @"events", QOS_CLASS_UTILITY), ^{
            MMAgentEvents *me = weak;
            if (!me) return;
            @synchronized (me) { if (me->_task == ended) me->_task = nil; }
            [me launch];
        });
    };
    if (![t launchAndReturnError:nil]) { @synchronized (self) { _why = @"cmux events did not start"; } return; }
    @synchronized (self) {
        if (!_started) { [t terminate]; return; }
        _task = t;
    }
}

/// Splits the stream into lines and keeps only the event name, session id, cwd, parent pid and time.
- (void)take:(NSData *)d {
    [_buffer appendData:d];
    NSData *nl = [NSData dataWithBytes:"\n" length:1];
    for (;;) {
        NSRange r = [_buffer rangeOfData:nl options:0 range:NSMakeRange(0, _buffer.length)];
        if (r.location == NSNotFound) break;
        NSData *line = [_buffer subdataWithRange:NSMakeRange(0, r.location)];
        [_buffer replaceBytesInRange:NSMakeRange(0, r.location + 1) withBytes:NULL length:0];
        [self deliver:[MMAgentEvents eventFromFrame:line]];
    }
    if (_buffer.length > 1024 * 1024) [_buffer setLength:0];   // a line this long is not an event frame
}

+ (MMAgentEvent *)eventFromFrame:(NSData *)line {
    NSDictionary *j = line.length ? [NSJSONSerialization JSONObjectWithData:line options:0 error:nil] : nil;
    if (![j isKindOfClass:NSDictionary.class]) return nil;
    NSString *name = Str(j[@"name"]);
    if (![name hasPrefix:@"agent.hook."]) return nil;
    NSDictionary *p = [j[@"payload"] isKindOfClass:NSDictionary.class] ? j[@"payload"] : @{};
    MMAgentEvent *e = [MMAgentEvent new];
    e.event = [name substringFromIndex:@"agent.hook.".length];
    NSString *src = Str(j[@"source"]) ?: Str(p[@"_source"]);
    e.agent = [src isEqualToString:@"claude"] ? @"claude-code" : src;
    e.sessionID = Str(p[@"session_id"]);
    e.cwd = Str(p[@"cwd"]);
    id pp = p[@"_ppid"];
    e.ppid = [pp respondsToSelector:@selector(intValue)] ? [pp intValue] : 0;
    e.at = ISODate(Str(j[@"occurred_at"])) ?: NSDate.date;
    return e;
}

@end

#pragma mark minmacs hook

/// A registry harness id, as registry/agents/<id>.json names it: lowercase letters, digits and dashes.
static BOOL HookAgentOK(NSString *a) {
    static NSCharacterSet *bad; static dispatch_once_t once;
    dispatch_once(&once, ^{ bad = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789-"].invertedSet; });
    return a.length && a.length <= 40 && ![a hasPrefix:@"-"] && [a rangeOfCharacterFromSet:bad].location == NSNotFound;
}

/// An event name as a hook gives it, such as Stop or UserPromptSubmit, or nil.
static NSString *HookEventName(id v) {
    static NSCharacterSet *bad; static dispatch_once_t once;
    dispatch_once(&once, ^{
        bad = [NSCharacterSet characterSetWithCharactersInString:
               @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:-"].invertedSet;
    });
    NSString *s = Str(v);
    if (!s) return nil;
    return s.length <= 64 && [s rangeOfCharacterFromSet:bad].location == NSNotFound ? s : nil;
}

/// The payload on fd: at most 256 KB kept, read for at most two seconds, so a writer that never closes cannot hold
/// the agent. A terminal is never read, D3. What comes past 256 KB is read and dropped, so the agent's write ends.
static NSData *HookPayload(int fd) {
    if (fd < 0 || isatty(fd)) return nil;
    NSMutableData *d = [NSMutableData new];
    char buf[16384];
    size_t seen = 0;
    CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + 2;
    for (;;) {
        int left = (int)((end - CFAbsoluteTimeGetCurrent()) * 1000);
        if (left <= 0 || seen > 16 * 1024 * 1024) break;
        struct pollfd p = { .fd = fd, .events = POLLIN };
        int r = poll(&p, 1, left);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
        ssize_t n = read(fd, buf, sizeof buf);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) break;
        if (d.length < (NSUInteger)kSpoolMax) [d appendBytes:buf length:MIN((NSUInteger)n, (NSUInteger)kSpoolMax - d.length)];
        seen += (size_t)n;
    }
    return d;
}

/// The harness that ran the hook, which MMRegistry keys events by: the parent, or the parent's parent when the
/// hook ran through a shell, as `sh -c` runs a hook command.
static pid_t HookAgentPid(void) {
    pid_t p = getppid();
    struct kinfo_proc k;
    size_t len = sizeof k;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, p };
    if (p <= 1 || sysctl(mib, 4, &k, &len, NULL, 0) != 0 || len != sizeof k) return p;
    static const char *shells[] = { "sh", "bash", "zsh", "dash", "fish" };
    for (size_t i = 0; i < sizeof shells / sizeof *shells; i++)
        if (!strcmp(k.kp_proc.p_comm, shells[i]) && k.kp_eproc.e_ppid > 1) return k.kp_eproc.e_ppid;
    return p;
}

/// One spool line, a frame as eventFromFrame: reads it, under kSpoolLine bytes with its newline. A cwd or session id
/// that does not fit is left out, and nil when even the event alone does not fit.
static NSData *HookLine(NSString *agent, NSString *event, NSDictionary *p) {
    static NSISO8601DateFormatter *f; static dispatch_once_t once;
    dispatch_once(&once, ^{
        f = [NSISO8601DateFormatter new];
        f.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    });
    NSMutableDictionary *payload = [NSMutableDictionary dictionaryWithObject:@(HookAgentPid()) forKey:@"_ppid"];
    NSString *sid = Str(p[@"session_id"]) ?: Str(p[@"sessionId"]);
    NSString *cwd = Str(p[@"cwd"]) ?: NSFileManager.defaultManager.currentDirectoryPath;
    if (sid) payload[@"session_id"] = sid;
    if (cwd) payload[@"cwd"] = cwd;
    NSString *at = [f stringFromDate:NSDate.date];
    for (NSString *drop in @[@"", @"cwd", @"session_id"]) {
        if (drop.length) [payload removeObjectForKey:drop];
        NSDictionary *frame = @{ @"name": [@"agent.hook." stringByAppendingString:event], @"source": agent,
                                 @"occurred_at": at, @"payload": payload };
        NSMutableData *d = [[NSJSONSerialization dataWithJSONObject:frame
                                                            options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes
                                                              error:nil] mutableCopy];
        if (d.length && d.length < kSpoolLine) { [d appendBytes:"\n" length:1]; return d; }
    }
    return nil;
}

int MMHookIngest(NSString *agent, NSString *event, NSFileHandle *input) {
    @try {
        if (!HookAgentOK(agent)) return 0;
        NSData *raw = input ? HookPayload(input.fileDescriptor) : nil;
        id j = raw.length ? [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil] : nil;
        NSDictionary *p = [j isKindOfClass:NSDictionary.class] ? j : @{};
        NSString *name = event.length ? HookEventName(event)
                                      : HookEventName(p[@"hook_event_name"]) ?: HookEventName(p[@"event"]) ?: HookEventName(p[@"type"]);
        NSData *line = name ? HookLine(agent, name, p) : nil;
        if (!line) return 0;
        NSString *dir = SpoolDir();
        mkdir(dir.fileSystemRepresentation, 0700);
        NSString *path = [dir stringByAppendingPathComponent:[agent stringByAppendingPathExtension:@"jsonl"]];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode) && st.st_size >= kSpoolMax)
            rename(path.fileSystemRepresentation, [path stringByAppendingPathExtension:@"old"].fileSystemRepresentation);
        // One write with O_APPEND, so lines from hooks that run at once never mix.
        int fd = open(path.fileSystemRepresentation, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (fd < 0) return 0;
        ssize_t n = write(fd, line.bytes, line.length);
        (void)n;
        close(fd);
    } @catch (__unused NSException *e) {}
    return 0;
}
