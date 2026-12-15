#include "MMInventory.h"
#include "Core/V2/MMPulse.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

volatile sig_atomic_t MMStopping;
enum { Clients = 16 };
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static char latest[2049];
static uint64_t sequence, published, wall;
static bool ready;

void MMSetPulse(const char *bytes, size_t length, uint64_t seq) {
    pthread_mutex_lock(&mutex);
    ready = bytes != NULL;
    if (ready) {
        memcpy(latest, bytes, length);
        latest[length] = 0;
        sequence = seq;
        published = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        MMPulse p;
        wall = MMPulseValidate(bytes,length,&p) ? p.ts : 0;
    }
    pthread_mutex_unlock(&mutex);
}

static bool configure(int fd) {
    return !fcntl(fd, F_SETFD, FD_CLOEXEC) && !fcntl(fd, F_SETFL, O_NONBLOCK);
}

int MMListen(int dir) {
    // Darwin has no bindat. Pin the working directory before starting threads.
    const char *name = "core.sock";
    if (fchdir(dir) || !MMPrivateFile(dir, name, S_IFSOCK, true)) return -1;
    if (unlinkat(dir, name, 0) && errno != ENOENT) return -1;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un addr = {.sun_len = sizeof addr, .sun_family = AF_UNIX};
    strcpy(addr.sun_path, name);
    if (fd < 0 || !configure(fd) || bind(fd, (struct sockaddr *)&addr, sizeof addr) ||
        fchmodat(dir, name, 0600, AT_SYMLINK_NOFOLLOW) || !MMPrivateFile(dir, name, S_IFSOCK, false) ||
        listen(fd, Clients)) return -1;
    return fd;
}

typedef struct {
    uint64_t deadline;
    size_t used, need, sent, length;
    char frame[4 + 65536], reply[65540];
} Client;

static bool respond(Client *c, const MMState *s) {
    char id[67] = "null";
    MMRequest q;
    bool valid = MMParseRequest(c->frame+4,c->need-4,s->host,id,&q);
    char pulse[2049];
    static char result[64000];
    pthread_mutex_lock(&mutex);
    uint64_t seq = sequence, now = time(NULL);
    bool available = ready;
    bool fresh = wall <= now && now-wall <= 15 &&
        clock_gettime_nsec_np(CLOCK_MONOTONIC)-published <= 15000000000ULL;
    memcpy(pulse,latest,sizeof pulse);
    pthread_mutex_unlock(&mutex);
    const char *error = !valid ? "invalid" : !available ? "unavailable" : NULL;
    bool simple = valid && !strcmp(q.verb,"pulse");
    if (!error && !simple) error = MMQuery(s,&q,fresh,result);
    int n = snprintf(c->reply + 4, sizeof c->reply - 4,
        "{\"v\":1,\"id\":%s,\"run\":\"%s\",\"seq\":%llu,\"ok\":%s,\"result\":%s,\"error\":%s%s%s}",
        id,s->run,seq,error ? "false" : "true",error ? "null" : simple ? pulse : result,
        error ? "\"" : "",error ? error : "null",error ? "\"" : "");
    if (n < 0 || (size_t)n >= sizeof c->reply - 4) return false;
    uint32_t size = htonl(n);
    memcpy(c->reply, &size, 4);
    c->length = n + 4;
    return true;
}

static bool advance(struct pollfd *p, Client *c, const MMState *s) {
    if (p->revents & (POLLERR | POLLNVAL)) return false;
    if (p->events == POLLOUT) {
        ssize_t n = write(p->fd, c->reply + c->sent, c->length - c->sent);
        if (n < 0) return errno == EAGAIN || errno == EINTR;
        c->sent += n;
        if (c->sent == c->length) {
            c->used = c->sent = 0;
            c->need = 4;
            p->events = POLLIN;
            c->deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC) + 5000000000ULL;
        }
        return n > 0;
    }
    ssize_t n = read(p->fd, c->frame + c->used, c->need - c->used);
    if (n < 0) return errno == EAGAIN || errno == EINTR;
    if (!n) return false;
    c->used += n;
    if (c->used == 4) {
        uint32_t size;
        memcpy(&size, c->frame, 4);
        if (!ntohl(size) || ntohl(size) > 65536) return false;
        c->need += ntohl(size);
    } else if (c->used == c->need) {
        if (!respond(c, s)) return false;
        p->events = POLLOUT;
    }
    return true;
}

void MMServe(int listener, const MMState *s) {
    static Client clients[Clients];
    struct pollfd fds[Clients + 1];
    for (int i = 0; i < Clients; i++) fds[i].fd = -1;
    fds[Clients] = (struct pollfd){.fd = listener, .events = POLLIN};
    while (!MMStopping) {
        if (poll(fds, Clients + 1, 1000) < 0) {
            if (errno == EINTR) continue;
            return;
        }
        uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        int slot = -1;
        for (int i = 0; i < Clients; i++) {
            struct pollfd *p = &fds[i];
            if (p->fd >= 0 && (now >= clients[i].deadline ||
                (p->revents && !advance(p, &clients[i], s)))) {
                close(p->fd);
                p->fd = -1;
            }
            if (p->fd < 0) slot = i;
        }
        if (!(fds[Clients].revents & POLLIN)) continue;
        int fd = accept(listener, NULL, NULL);
        if (fd < 0) continue;
        uid_t uid;
        gid_t gid;
        if (slot < 0 || !configure(fd) || getpeereid(fd, &uid, &gid) || uid != getuid()) {
            close(fd);
            continue;
        }
        fds[slot] = (struct pollfd){.fd = fd, .events = POLLIN};
        clients[slot].need = 4;
        clients[slot].used = clients[slot].sent = 0;
        clients[slot].deadline = now + 5000000000ULL;
    }
}
