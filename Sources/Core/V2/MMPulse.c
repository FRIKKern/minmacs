#include "MMPulse.h"
#include "MMState.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

// The wire vocabulary contains only ASCII tokens, integers, booleans and null.
// Parse exactly that subset. No unescaping, unbounded recursion or allocation.
typedef struct { const char *p, *end; } Reader;
typedef enum {
    Version, Host, Run, Epoch, Seq, Timestamp, Stale, Phase, CPU, Unsigned, Signed,
    Memory, Pressure, Disk, Volume, Change, Causes, Builds, Agents, Retention, Work, TCP,
    Ports, Status, Boolean, One, ID, Verb, Args
} Kind;
typedef struct { const char *key; Kind kind; bool nullable; } Field;
typedef struct { MMPulse *pulse; char *id; MMRequest *request; } Output;
#define KEY(k,t) {#k,t,false}
#define MAYBE(k,t) {#k,t,true}
static const Field pulseFields[] = {
    KEY(v,Version), KEY(host,Host), KEY(epoch,Epoch), KEY(run,Run), KEY(seq,Seq),
    KEY(ts,Timestamp), KEY(staleAfterSec,Stale), MAYBE(phase,Phase), MAYBE(cpuPct,CPU),
    KEY(indexDrops,Unsigned), KEY(mem,Memory), KEY(disk,Disk), KEY(work,Work), KEY(tcp,TCP),
    KEY(t3,Status), KEY(relay,Status)
};
static const Field memory[] = {MAYBE(pressure,Pressure), MAYBE(usedMiB,Unsigned), MAYBE(totalMiB,Unsigned)};
static const Field disk[] = {
    MAYBE(vol,Volume), MAYBE(freeMiB,Unsigned), MAYBE(totalMiB,Unsigned), MAYBE(reclaimMiB,Unsigned),
    MAYBE(reclaimAgeSec,Unsigned), KEY(reclaimDirty,Boolean), KEY(change,Change), KEY(retention,Retention)
};
static const Field change[] = {
    MAYBE(age,Unsigned), MAYBE(span,Unsigned), MAYBE(lossMiB,Signed), KEY(by,Causes), MAYBE(restMiB,Signed)
};
const char *const MMBuildTokens[] = {"clang", "swift", "xcodebuild", "rustc", "ninja", "make"};
const char *const MMAgentTokens[] = {"claude", "codex", "gemini"};
static const char *const kinds[] = {"worktree", "cache", "t3db", "snapshot", "claude", "codex", "other"};
static const char *const tags[] = {"apfs.MSUPrepareUpdate", "apfs.TimeMachine", "apfs.other"};
static const char *const sources[] = {"t3db", "claude", "codex"};
static const char *const states[] = {"ok", "warn", "unknown"};
static const char *const health[] = {"ok", "down", "unknown"};
static const char *const services[] = {
    "vite", "next", "node", "python", "ruby", "postgres", "redis", "http", "https", "other", "unknown"
};
static const Field work[] = {MAYBE(age,Unsigned), KEY(builds,Builds), KEY(agents,Agents), KEY(unknown,Unsigned)};
static const Field tcp[] = {MAYBE(age,Unsigned), KEY(listen,Ports), KEY(more,Unsigned)};
static const Field envelope[] = {KEY(v,One), KEY(id,ID), KEY(verb,Verb), KEY(execution_host_id,Host), KEY(args,Args)};

static void spaces(Reader *r) {
    while (r->p < r->end && (*r->p == ' ' || *r->p == '\t' || *r->p == '\r' || *r->p == '\n')) r->p++;
}

static bool take(Reader *r, char c) {
    spaces(r);
    if (r->p == r->end || *r->p != c) return false;
    r->p++;
    return true;
}

static bool literal(Reader *r, const char *s) {
    spaces(r);
    size_t n = strlen(s);
    if ((size_t)(r->end - r->p) < n || memcmp(r->p, s, n)) return false;
    r->p += n;
    return true;
}

static bool token(Reader *r, char *dst, size_t capacity, bool lower) {
    if (!take(r, '"')) return false;
    size_t n = 0;
    while (r->p < r->end && *r->p != '"') {
        char c = *r->p++;
        if (n + 1 >= capacity || !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
            c == '-' || c == '_' || (!lower && ((c >= 'A' && c <= 'Z') || c == '.')))) return false;
        dst[n++] = c;
    }
    dst[n] = 0;
    return n >= (lower ? 2u : 1u) && take(r, '"');
}

static bool integer(Reader *r, uint64_t *out) {
    spaces(r);
    const char *start = r->p;
    uint64_t n = 0;
    while (r->p < r->end && *r->p >= '0' && *r->p <= '9') {
        unsigned digit = *r->p++ - '0';
        if (n > (UINT64_MAX - digit) / 10) return false;
        n = n * 10 + digit;
    }
    *out = n;
    return r->p > start && (r->p - start == 1 || *start != '0');
}

static bool value(Reader *, Kind, Output);
static bool object(Reader *r, const Field *fields, unsigned count, Output out) {
    if (!take(r, '{')) return false;
    unsigned seen = 0;
    for (unsigned i = 0; i < count; i++) {
        char key[33];
        if ((i && !take(r, ',')) || !token(r, key, sizeof key, false) || !take(r, ':')) return false;
        unsigned k = 0;
        while (k < count && strcmp(key, fields[k].key)) k++;
        if (k == count || (seen & (1u << k))) return false;
        seen |= 1u << k;
        if (!(fields[k].nullable && literal(r, "null")) && !value(r, fields[k].kind, out)) return false;
    }
    return take(r, '}');
}
#define OBJECT(fields) object(r, fields, sizeof(fields)/sizeof(*fields), out)

static int choice(Reader *r, const char *const names[], unsigned count) {
    char name[33];
    if (token(r, name, sizeof name, false))
        for (unsigned i = 0; i < count; i++) if (!strcmp(name, names[i])) return (int)i;
    return -1;
}
#define MATCH(names) (choice(r, names, sizeof(names)/sizeof(*names)) >= 0)

static bool counts(Reader *r, const char *const names[], unsigned count) {
    if (!take(r, '{')) return false;
    if (take(r, '}')) return true;
    unsigned seen = 0;
    do {
        int index = choice(r, names, count);
        uint64_t n;
        if (index < 0 || (seen & (1u << index)) || !take(r, ':') || !integer(r, &n)) return false;
        seen |= 1u << index;
    } while (take(r, ','));
    return take(r, '}');
}

static bool tuple(Reader *r, Kind kind, Output out) {
    uint64_t n;
    if (!take(r, '[')) return false;
    if (kind == Ports)
        return integer(r, &n) && n && n <= 65535 && take(r, ',') && MATCH(services) && take(r, ']');
    if (kind == Status)
        return MATCH(health) && take(r, ',') && (literal(r, "null") || integer(r, &n)) && take(r, ']');
    if (!(kind == Causes ? MATCH(kinds) : MATCH(sources)) || !take(r, ',') ||
        !(literal(r, "null") || value(r, Signed, out))) return false;
    if (kind == Retention) return take(r, ',') && MATCH(states) && take(r, ']');
    return take(r, ']') || (take(r, ',') && MATCH(tags) && take(r, ']'));
}

static bool arguments(Reader *r, MMRequest *q) {
    static const char *const names[] = {"domain","id","cursor","limit","findingIds","mode"};
    if (!take(r,'{')) return false;
    if (take(r,'}')) return true;
    do {
        int k = choice(r,names,6);
        if (k < 0 || q->keys & (1u << k) || !take(r,':')) return false;
        q->keys |= 1u << k;
        switch (k) {
            case 0: if (!token(r,q->domain,sizeof q->domain,false)) return false; break;
            case 1: if (!token(r,q->filter,sizeof q->filter,false)) return false; break;
            case 2: if (!integer(r,&q->cursor)) return false; break;
            case 3: if (!integer(r,&q->limit) || !q->limit || q->limit > 100) return false; break;
            case 4:
                if (!take(r,'[')) return false;
                do {
                    if (q->count == 64 || !token(r,q->ids[q->count++],33,true)) return false;
                } while (take(r,','));
                if (!take(r,']')) return false;
                break;
            case 5: if (!token(r,q->mode,sizeof q->mode,false)) return false; break;
        }
    } while (take(r,','));
    return take(r,'}');
}

static bool value(Reader *r, Kind kind, Output out) {
    MMPulse *p = out.pulse;
    uint64_t n;
    switch (kind) {
        case Memory: return OBJECT(memory);
        case Disk: return OBJECT(disk);
        case Change: return OBJECT(change);
        case Work: return OBJECT(work);
        case TCP: return OBJECT(tcp);
        case Version: return literal(r, "\"system.pulse.v1\"");
        case Host: return token(r, p->host, sizeof p->host, true);
        case Run: return token(r, p->run, sizeof p->run, true);
        case Epoch: return integer(r, &p->epoch) && p->epoch;
        case Seq: return integer(r, &p->seq) && p->seq;
        case Timestamp: return integer(r, &p->ts);
        case Stale: return integer(r, &n) && n == 15;
        case Phase: return literal(r, "\"pressure\"") || literal(r, "\"sprint\"") ||
                           literal(r, "\"idle\"") || literal(r, "\"normal\"");
        case CPU: return integer(r, &n) && n <= 100;
        case Unsigned: return integer(r, &n);
        case Signed: {
            spaces(r);
            bool neg = take(r, '-');
            if (neg && (r->p == r->end || *r->p < '0' || *r->p > '9')) return false;
            return integer(r, &n) && n <= (uint64_t)INT64_MAX + neg;
        }
        case Boolean: return literal(r, "true") || literal(r, "false");
        case Pressure: return literal(r, "\"normal\"") || literal(r, "\"warning\"") || literal(r, "\"critical\"");
        case Volume: return literal(r, "\"home\"");
        case Builds: return counts(r, MMBuildTokens, MMBuildKinds);
        case Agents: return counts(r, MMAgentTokens, MMAgentKinds);
        case Status: return tuple(r, Status, out);
        case Retention:
        case Causes:
        case Ports:
            if (!take(r, '[')) return false;
            if (take(r, ']')) return true;
            for (unsigned i = 0; ; i++) {
                if ((kind == Causes && i >= 6) || (kind == Ports && i >= 4)) return false;
                if ((i && !take(r, ',')) || !tuple(r, kind, out)) return false;
                if (take(r, ']')) return true;
            }
        case One: return integer(r, &n) && n == 1;
        case ID: {
            spaces(r);
            const char *start = r->p;
            char id[65];
            if (start < r->end && *start == '"') {
                if (!token(r, id, sizeof id, false)) return false;
            } else if (!integer(r, &n)) return false;
            memcpy(out.id, start, r->p - start);
            out.id[r->p - start] = 0;
            return true;
        }
        case Verb: return token(r,out.request->verb,sizeof out.request->verb,false);
        case Args: return arguments(r,out.request);
    }
    return false;
}

bool MMParseRequest(const char *bytes, size_t size, const char *host, char id[67], MMRequest *q) {
    *q = (MMRequest){.limit=100,.mode="reversible"};
    if (!size || size > 65536) return false;
    Reader input = {bytes, bytes + size}, *r = &input;
    MMPulse p = {0};
    Output out = {&p, id, q};
    if (!OBJECT(envelope)) return false;
    spaces(r);
    if (r->p != r->end || strcmp(host,p.host)) return false;
    if (!strcmp(q->verb,"pulse")) return !q->keys;
    enum { domain = 1, findingIds = 1 << 4, mode = 1 << 5 };
    if (!strcmp(q->verb,"inspect")) return (q->keys & (domain | findingIds | mode)) == domain;
    return !strcmp(q->verb,"propose") && (q->keys & ~mode) == findingIds &&
        (!strcmp(q->mode,"reversible") || !strcmp(q->mode,"permanent"));
}

bool MMPulseRequest(const char *bytes, size_t size, const char *host, char id[67]) {
    MMRequest q;
    return MMParseRequest(bytes,size,host,id,&q) && !strcmp(q.verb,"pulse");
}

bool MMPulseValidate(const char *bytes, size_t size, MMPulse *p) {
    if (!size || size > 2048) return false;
    Reader input = {bytes, bytes + size}, *r = &input;
    Output out = {p, NULL, NULL};
    if (!OBJECT(pulseFields)) return false;
    spaces(r);
    if (r->p != r->end) return false;
    if (bytes != p->bytes) memmove(p->bytes, bytes, size);
    p->bytes[size] = 0;
    p->size = size;
    return true;
}

MMPulseAge MMPulseReadFile(int dir, const char *host, uint64_t now, MMPulse *cursor) {
    // A concurrent rename can unlink our open inode. Retry that case without
    // accepting a hard-linked file or following a replacement.
    MMPulse p = {0};
    for (int attempt = 0; attempt < 8; attempt++) {
        int fd = openat(dir, MMPulseFile, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
        if (fd < 0) return MMInvalidPulse;
        struct stat st;
        if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_uid != getuid() ||
            (st.st_mode & 07777) != 0600 || st.st_nlink > 1 || st.st_size <= 0 || st.st_size > 2048) {
            close(fd);
            return MMInvalidPulse;
        }
        if (!st.st_nlink) { close(fd); continue; }
        while (p.size < sizeof p.bytes) {
            ssize_t n = read(fd, p.bytes + p.size, sizeof p.bytes - p.size);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) {
                if (n < 0) p.size = 0;
                break;
            }
            p.size += n;
        }
        close(fd);
        if (p.size != (size_t)st.st_size) return MMInvalidPulse;
        break;
    }
    if (!MMPulseValidate(p.bytes, p.size, &p) || strcmp(host, p.host) || p.ts > now ||
        p.epoch < cursor->epoch || (p.epoch == cursor->epoch &&
        (strcmp(p.run, cursor->run) || p.seq < cursor->seq ||
         (p.seq == cursor->seq && (p.size != cursor->size || memcmp(p.bytes, cursor->bytes, p.size))))))
        return MMInvalidPulse;
    // Darwin's monotonic clock includes sleep. Keep whole clock seconds so
    // repeated subsecond reads cannot discard the passage of a second.
    p.observedMonoSec = clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1000000000;
    p.ageSec = now - p.ts;
    if (p.epoch == cursor->epoch && p.seq == cursor->seq) {
        uint64_t elapsed = p.observedMonoSec > cursor->observedMonoSec ?
                           p.observedMonoSec - cursor->observedMonoSec : 0;
        uint64_t age = elapsed > UINT64_MAX - cursor->ageSec ? UINT64_MAX : cursor->ageSec + elapsed;
        if (age > p.ageSec) p.ageSec = age;
    }
    *cursor = p;
    return p.ageSec <= 15 ? MMFreshPulse : p.ageSec <= 60 ? MMStalePulse : MMExpiredPulse;
}
