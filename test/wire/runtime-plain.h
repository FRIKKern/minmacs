// Inject syscall results after the system headers have declared their real entry points.
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

int MMTestPlainOpenAt(int, const char *, int, ...);
int MMTestPlainStat(int, struct stat *);
ssize_t MMTestPlainRead(int, void *, size_t, off_t);

#define openat(...) MMTestPlainOpenAt(__VA_ARGS__)
#define fstat(...) MMTestPlainStat(__VA_ARGS__)
#define pread(...) MMTestPlainRead(__VA_ARGS__)
