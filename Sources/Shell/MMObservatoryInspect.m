// Optional detail for the already visible card. A single deadline bounds
// the entire first page, including connection, framing and partial I/O.
#import "MMObservatoryFeed.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static BOOL MMReady(int fd, short events, uint64_t deadline) {
    struct pollfd p = {.fd = fd, .events = events};
    for (;;) {
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (now >= deadline) return NO;
        int n = poll(&p, 1, (int)((deadline - now + NSEC_PER_MSEC - 1) / NSEC_PER_MSEC));
        if (n >= 0) return n && (p.revents & events);
        if (errno != EINTR) return NO;
    }
}

static BOOL MMTransfer(int fd, void *bytes, size_t size, short events, uint64_t deadline) {
    char *p = bytes;
    while (size) {
        if (!MMReady(fd, events, deadline)) return NO;
        ssize_t n = events == POLLIN ? read(fd, p, size) : write(fd, p, size);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n <= 0) return NO;
        p += n;
        size -= (size_t)n;
    }
    return YES;
}

static NSArray *MMInspectTrees(int fd, NSString *path, MMHUDState *state) {
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 150 * NSEC_PER_MSEC;
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (![path getFileSystemRepresentation:addr.sun_path maxLength:sizeof addr.sun_path]) return nil;
    addr.sun_len = (uint8_t)SUN_LEN(&addr);
    struct stat st;
    if (lstat(addr.sun_path, &st) || !S_ISSOCK(st.st_mode) || st.st_uid != getuid() ||
        (st.st_mode & 07777) != 0600 || st.st_nlink != 1 ||
        fcntl(fd, F_SETFD, FD_CLOEXEC) || fcntl(fd, F_SETFL, O_NONBLOCK) || fcntl(fd, F_SETNOSIGPIPE, 1)) return nil;
    if (connect(fd, (struct sockaddr *)&addr, addr.sun_len) &&
        (errno != EINPROGRESS || !MMReady(fd, POLLOUT, deadline))) return nil;
    uid_t uid;
    gid_t gid;
    if (getpeereid(fd, &uid, &gid) || uid != getuid()) return nil;
    NSDictionary *request = @{@"v": @1, @"id": @"hud", @"verb": @"inspect", @"execution_host_id": state.host,
                              @"args": @{@"domain": @"trees", @"limit": @100}};
    NSData *body = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    uint32_t length = htonl((uint32_t)body.length);
    NSMutableData *frame = [NSMutableData dataWithBytes:&length length:sizeof length];
    [frame appendData:body];
    if (!MMTransfer(fd, frame.mutableBytes, frame.length, POLLOUT, deadline) ||
        !MMTransfer(fd, &length, sizeof length, POLLIN, deadline)) return nil;
    length = ntohl(length);
    if (!length || length > 65536) return nil;
    frame.length = length;
    if (!MMTransfer(fd, frame.mutableBytes, length, POLLIN, deadline)) return nil;
    NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:frame options:0 error:NULL];
    if (![reply isKindOfClass:NSDictionary.class] || reply.count != 7 || ![reply[@"v"] isEqual:@1] ||
        ![reply[@"id"] isEqual:@"hud"] || ![reply[@"run"] isEqual:state.run] ||
        ![reply[@"seq"] isEqual:@(state.seq)] || ![reply[@"ok"] isEqual:@YES] ||
        reply[@"error"] != NSNull.null || ![reply[@"result"] isKindOfClass:NSDictionary.class]) return nil;
    NSArray *rows = reply[@"result"][@"rows"];
    return [rows isKindOfClass:NSArray.class] && rows.count <= 100 ? rows : nil;
}

static NSArray<NSString *> *MMObservatoryKeptRows(NSArray *rows) {
    NSDictionary *reasons = @{
        @"dirty": @"Lokale endringer", @"locked": @"Git-lås", @"lockfile": @"Aktiv låsefil",
        @"active": @"I bruk", @"live_session": @"Aktiv økt", @"stash": @"Lagrede Git-endringer",
        @"unmerged": @"Ikke flettet", @"missing_release": @"Mangler frigivelse",
        @"missing_owner": @"Ukjent eier", @"pending": @"Kontroll pågår", @"expired": @"Kontrollen er utløpt",
        @"contains_config": @"Lokal konfigurasjon", @"unsafe_config": @"Uavklart Git-konfigurasjon",
        @"reopened": @"Åpnet på nytt", @"unregistered": @"Uregistrert arbeidstre",
        @"activity_unknown": @"Aktivitet ukjent", @"github_pending": @"Venter på GitHub",
        @"offline": @"GitHub utilgjengelig", @"missing_token": @"Mangler GitHub-tilgang",
        @"ignored_non_p2": @"Ignorerte filer", @"git_in_progress": @"Git-operasjon pågår",
        @"invalid_release": @"Ugyldig frigivelse", @"invalid_receipt": @"Ugyldig kvittering",
        @"wrong_base": @"Feil målgren", @"wrong_repo": @"Feil kodelager",
        @"no_local_proof": @"Mangler lokalt bevis", @"rate_limited": @"GitHub-grensen er nådd",
        @"no_head": @"Mangler HEAD", @"head_changed": @"HEAD er endret",
        @"identity_changed": @"Arbeidstreet er endret", @"git_unavailable": @"Git utilgjengelig",
        @"volume_or_link": @"Annet volum eller lenke", @"not_linked": @"Ikke et koblet arbeidstre",
        @"unsafe_metadata": @"Git-metadata er ikke verifisert", @"submodule": @"Inneholder undermodul",
        @"incomplete": @"Ufullstendig kontroll", @"unreadable": @"Kan ikke leses",
        @"unsafe_registration": @"Uavklart Git-registrering", @"ignored_unknown": @"Ignorerte filer er uavklart",
        @"unsupported_index": @"Ukjent Git-indeks", @"detached_or_unregistered": @"Mangler registrert gren",
        @"path_case_drift": @"Endret skrivemåte i filsti", @"missing_target": @"Mangler målgren"
    };
    NSMutableArray *lines = [NSMutableArray array];
    NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet;
    for (NSDictionary *row in rows) {
        if (![row isKindOfClass:NSDictionary.class] || ![row[@"rid"] isEqual:@""]) continue;
        NSString *key = row[@"id"], *why = row[@"reason"];
        if (![key isKindOfClass:NSString.class] || key.length != 32 ||
            [key rangeOfCharacterFromSet:invalid].location != NSNotFound || ![why isKindOfClass:NSString.class]) continue;
        if ([row[@"class"] isEqual:@"P"]) {
            if (![row[@"ageSec"] isKindOfClass:NSNumber.class] || [row[@"ageSec"] unsignedLongLongValue] < 300) continue;
            why = @"expired";
        } else if (![row[@"class"] isEqual:@"V"] && ![row[@"class"] isEqual:@"R"]) continue;
        NSString *owner = [row[@"owner"] isEqual:@"t3-worktrees"] ? @"T3" :
                          [row[@"owner"] isEqual:@"pilot-worktrees"] ? @"Pilot" : @"Arbeidstre";
        [lines addObject:[NSString stringWithFormat:@"%@ · %@ — %@", owner, [key substringToIndex:8],
                          reasons[why] ?: @"Frigivelse ikke verifisert"]];
    }
    return [lines copy];
}

NSArray<NSString *> *MMObservatoryKept(NSString *root, MMHUDState *state) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return @[];
    NSArray *rows = MMInspectTrees(fd, [root stringByAppendingPathComponent:@"v2/core.sock"], state);
    close(fd);
    return rows ? MMObservatoryKeptRows(rows) : @[];
}
