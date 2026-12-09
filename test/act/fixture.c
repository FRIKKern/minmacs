// A fixture process for test/act.sh. Usage: fixture plain|ignore-term [seconds], or listen <seconds> <port> <started> <gate>.
// It sleeps, and exits on its own after the given seconds or as soon as its parent goes away,
// so a crashed test never leaves it running. ignore-term ignores SIGTERM, so only SIGKILL ends it early.
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "ignore-term") == 0) signal(SIGTERM, SIG_IGN);
    int seconds = argc > 2 ? atoi(argv[2]) : 30;
    pid_t parent = getppid();
    time_t end = time(NULL) + seconds;
    if (argc == 6 && strcmp(argv[1], "listen") == 0) {
        int started = open(argv[4], O_WRONLY | O_CREAT, 0600);
        if (started < 0) return 2;
        close(started);
        while (access(argv[5], F_OK) != 0 && time(NULL) < end && getppid() == parent) usleep(20000);
        if (access(argv[5], F_OK) != 0) return 2;
        int fd = socket(AF_INET6, SOCK_STREAM, 0);
        int onlyIPv6 = 1;
        struct sockaddr_in6 address = { .sin6_len = sizeof address, .sin6_family = AF_INET6,
                                        .sin6_port = htons((uint16_t)atoi(argv[3])), .sin6_addr = IN6ADDR_LOOPBACK_INIT };
        if (fd < 0 || setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &onlyIPv6, sizeof onlyIPv6) != 0 ||
            bind(fd, (const struct sockaddr *)&address, sizeof address) != 0 || listen(fd, 1) != 0) return 1;
    }
    while (time(NULL) < end && getppid() == parent) usleep(100000);
    return 0;
}
