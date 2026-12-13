#include <fcntl.h>
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

// cache-holder <ready> [<image>]: signals readiness by creating <ready>, then waits. With <image> it maps the file and
// closes its descriptor first, as a VM process can hold its backing file, so only the kernel's vnode count shows it.
int main(int argc, char **argv) {
    if (argc != 2 && argc != 3) return 2;
    if (argc == 3) {
        int fd = open(argv[2], O_RDONLY);
        if (fd < 0) return 1;
        void *map = mmap(NULL, 4096, PROT_READ, MAP_SHARED, fd, 0);
        close(fd);
        if (map == MAP_FAILED) return 1;
    }
    FILE *ready = fopen(argv[1], "w");
    if (!ready || fclose(ready) != 0) return 1;
    sleep(120);
    return 0;
}
