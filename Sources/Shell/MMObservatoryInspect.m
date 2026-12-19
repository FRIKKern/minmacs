// One local connection per request. A single deadline bounds connection,
// framing and partial I/O. Verify the service before sending action data.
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
#ifdef MM_APP_PULSE_OBJECT
#include "Actor/MMVerifiedPeer.h"
#endif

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

static NSDictionary *MMExchange(int fd, NSString *root, MMHUDState *state, NSString *verb,
                                NSDictionary *args, BOOL *sent) {
    BOOL actor = [verb isEqual:@"act"] || [verb isEqual:@"undo"];
    BOOL trees = [verb isEqual:@"inspect"] && [args[@"domain"] isEqual:@"trees"];
    NSString *path = [root stringByAppendingPathComponent:actor ? @"v2/act.sock" : @"v2/core.sock"];
    uint64_t budget = [verb isEqual:@"propose"] ? 500 : 150;
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + budget * NSEC_PER_MSEC;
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
    if (!trees) {
#ifdef MM_APP_PULSE_OBJECT
        audit_token_t audit;
        char hash[41];
        NSString *expected = actor ? @"no.guerrilla.minmacs.act" : @"no.guerrilla.minmacs.daemon";
        if (!MMVerifyPeer(fd, expected, NULL, &audit, hash)) return nil;
#else
        // Standalone legacy fixtures never have a production action channel.
        return nil;
#endif
    }
    NSString *identifier = NSUUID.UUID.UUIDString.lowercaseString;
    NSDictionary *request = @{@"v": @1, @"id": identifier, @"verb": verb, @"execution_host_id": state.host,
                              @"args": args};
    NSData *body = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (!body.length || body.length > 65536) return nil;
    uint32_t length = htonl((uint32_t)body.length);
    NSMutableData *frame = [NSMutableData dataWithBytes:&length length:sizeof length];
    [frame appendData:body];
    if (!MMTransfer(fd, frame.mutableBytes, frame.length, POLLOUT, deadline)) return nil;
    if (sent) *sent = YES;
    if (!MMTransfer(fd, &length, sizeof length, POLLIN, deadline)) return nil;
    length = ntohl(length);
    if (!length || length > 65536) return nil;
    frame.length = length;
    if (!MMTransfer(fd, frame.mutableBytes, length, POLLIN, deadline)) return nil;
    NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:frame options:0 error:NULL];
    if (![reply isKindOfClass:NSDictionary.class] || reply.count != 7 || ![reply[@"v"] isEqual:@1] ||
        ![reply[@"id"] isEqual:identifier] || ![reply[@"run"] isEqual:state.run] ||
        ![reply[@"seq"] isKindOfClass:NSNumber.class] || (trees && ![reply[@"seq"] isEqual:@(state.seq)]) ||
        (!actor && [reply[@"seq"] unsignedLongLongValue] < state.seq)) return nil;
    if (reply[@"ok"] == (__bridge id)kCFBooleanFalse && reply[@"result"] == NSNull.null &&
        [reply[@"error"] isKindOfClass:NSString.class]) {
        if (sent) *sent = NO;
        return nil;
    }
    if (reply[@"ok"] != (__bridge id)kCFBooleanTrue || reply[@"error"] != NSNull.null ||
        ![reply[@"result"] isKindOfClass:NSDictionary.class]) return nil;
    return reply[@"result"];
}

NSDictionary *MMObservatoryCall(NSString *root, MMHUDState *state, NSString *verb, NSDictionary *args, BOOL *sent) {
    if (sent) *sent = NO;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return nil;
    NSDictionary *result = MMExchange(fd, root, state, verb, args, sent);
    close(fd);
    return result;
}

NSArray<NSDictionary *> *MMObservatoryTrees(NSString *root, MMHUDState *state) {
    NSMutableArray *all = [NSMutableArray array];
    while (all.count < 640) {
        NSDictionary *page = MMObservatoryCall(root, state, @"inspect",
            @{@"domain": @"trees", @"limit": @100, @"cursor": @(all.count)}, NULL);
        NSArray *rows = page[@"rows"];
        if (![rows isKindOfClass:NSArray.class] || rows.count > 100 || rows.count + all.count > 640 ||
            page[@"incomplete"] != (__bridge id)kCFBooleanFalse) return nil;
        for (id row in rows) if (![row isKindOfClass:NSDictionary.class]) return nil;
        [all addObjectsFromArray:rows];
        if (page[@"nextCursor"] == NSNull.null) return [all copy];
        if (!rows.count || ![page[@"nextCursor"] isEqual:@(all.count)]) return nil;
    }
    return nil;
}

NSArray<NSString *> *MMObservatoryKeptRows(NSArray *rows) {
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
