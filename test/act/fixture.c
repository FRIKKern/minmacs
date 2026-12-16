// A fixture for test/act.sh. Usage: fixture plain|ignore-term [seconds], or
// listen|listen4|listen-any|listen-setsid <seconds> <port> <started> <gate> <ready> <finish>.
// listen and listen-setsid bind [::1], listen4 127.0.0.1, and listen-any 0.0.0.0 with SO_REUSEADDR, as many dev servers do.
// listen-setsid forks, lets its parent exit and starts a new session first, as a daemonizing server does.
// Listeners may outlive a shell launcher. All fixtures have a deadline in case the test ends early.
#include <netinet/in.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static int mark(const char *path) {
    FILE *f = fopen(path, "w");
    if (!f) return -1;
    fprintf(f, "%d\n", getpid());
    return fclose(f);
}

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "ignore-term") == 0) signal(SIGTERM, SIG_IGN);
    int seconds = argc > 2 ? atoi(argv[2]) : 30;
    pid_t parent = getppid();
    time_t end = time(NULL) + seconds;
    if (argc == 8) {
        if (strcmp(argv[1], "listen-setsid") == 0) {
            pid_t child = fork();
            if (child < 0) return 2;
            if (child > 0) return 0;
            if (setsid() < 0) return 2;
        }
        if (mark(argv[4]) != 0) return 2;
        while (access(argv[5], F_OK) != 0 && access(argv[7], F_OK) != 0 && time(NULL) < end) usleep(20000);
        if (access(argv[5], F_OK) != 0 || access(argv[7], F_OK) == 0) return 2;
        int any = strcmp(argv[1], "listen-any") == 0;
        int family = any || strcmp(argv[1], "listen4") == 0 ? AF_INET : AF_INET6;
        int fd = socket(family, SOCK_STREAM, 0);
        int onlyIPv6 = 1, reuse = 1;
        uint16_t port = htons((uint16_t)atoi(argv[3]));
        struct sockaddr_in6 v6 = { .sin6_len = sizeof v6, .sin6_family = AF_INET6, .sin6_port = port, .sin6_addr = IN6ADDR_LOOPBACK_INIT };
        struct sockaddr_in v4 = { .sin_len = sizeof v4, .sin_family = AF_INET, .sin_port = port, .sin_addr.s_addr = htonl(any ? INADDR_ANY : INADDR_LOOPBACK) };
        const struct sockaddr *address = family == AF_INET ? (const struct sockaddr *)&v4 : (const struct sockaddr *)&v6;
        if (fd < 0 || (family == AF_INET6 && setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &onlyIPv6, sizeof onlyIPv6) != 0) ||
            (any && setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof reuse) != 0) ||
            bind(fd, address, address->sa_len) != 0 || listen(fd, 1) != 0) return 1;
        if (mark(argv[6]) != 0) return 2;
        while (access(argv[7], F_OK) != 0 && time(NULL) < end) usleep(20000);
        close(fd);
        return 0;
    }
    while (time(NULL) < end && getppid() == parent) usleep(100000);
    return 0;
}
