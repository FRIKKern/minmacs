// Keep CoreServices and all event paths out of the daemon. A private pipe
// carries coverage, changes and heartbeats. A new run always starts empty.
#include <CoreServices/CoreServices.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <pwd.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static const char *home, *support;
static FSEventStreamEventId last;
static void sendEvent(char kind) {
    if (write(STDOUT_FILENO,&kind,1) != 1) _exit(74);
}

static bool under(const char *path, const char *prefix) {
    size_t n = strlen(prefix);
    return !strncasecmp(path,prefix,n) && (!path[n] || path[n] == '/');
}

static bool relevant(const char *path) {
    if (!under(path,home) || !path[strlen(home)]) return true;
    const char *relative = path+strlen(home)+1;
    if (under(relative,"pilot-worktrees") || under(relative,".t3/worktrees") ||
        !strcasecmp(relative,".t3")) return true;
    for (const char *p = relative; p; p = strchr(p,'/')) {
        if (*p == '/') p++;
        if (under(p,".git")) return true;
    }
    if (!under(path,support)) return false;
    const char *suffix = path+strlen(support);
    return !*suffix || !strcasecmp(suffix,"/v2") || under(suffix,"/v2/owners") ||
           under(suffix,"/v2/releases") || under(suffix,"/v2/producers") || under(suffix,"/v2/receipts");
}

static void events(ConstFSEventStreamRef stream, void *context, size_t count, void *paths,
                   const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
    (void)stream; (void)context;
    bool changed = false, lost = false;
    for (size_t i = 0; i < count; i++) {
        const char *path = ((char **)paths)[i];
        if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
                        kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped |
                        kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagUnmount)) lost = true;
#if MM_TEST_MODE
        if (strstr(path,"/v2/drop-events")) lost = true;
#endif
        if (!(flags[i] & kFSEventStreamEventFlagHistoryDone) && relevant(path)) changed = true;
        if (ids[i] > last) last = ids[i];
    }
    if (lost || changed) {
        sendEvent(lost ? 'L' : 'C');
        if (pwrite(3,&last,sizeof last,0) != sizeof last) _exit(74);
    }
}

static void heartbeat(void *context) {
    (void)context;
    sendEvent('R');
}

int main(int argc, char **argv) {
    if (argc != 2) return 64;
    support = argv[1];
#if MM_TEST_MODE
    home = support;
#else
    struct passwd *user = getpwuid(getuid());
    if (!user) return 78;
    home = user->pw_dir;
#endif
    CFStringRef path = CFStringCreateWithFileSystemRepresentation(NULL,home);
    if (!path) return 78;
    CFArrayRef roots = CFArrayCreate(NULL,(const void **)&path,1,&kCFTypeArrayCallBacks);
    FSEventStreamEventId now = FSEventsGetCurrentEventId();
    if (pread(3,&last,sizeof last,0) != sizeof last || !last || last > now) last = now;
    FSEventStreamRef stream = FSEventStreamCreate(NULL,events,NULL,roots,last,0.05,
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer);
    if (!stream) return 71;
    dispatch_queue_t q = dispatch_get_main_queue();
    FSEventStreamSetDispatchQueue(stream,q);
    if (!FSEventStreamStart(stream)) return 71;
    if (pwrite(3,&last,sizeof last,0) != sizeof last) return 74;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,q);
    dispatch_source_set_timer(timer,DISPATCH_TIME_NOW,NSEC_PER_SEC,100*NSEC_PER_MSEC);
    dispatch_source_set_event_handler_f(timer,heartbeat);
    dispatch_resume(timer);
    dispatch_main();
}
