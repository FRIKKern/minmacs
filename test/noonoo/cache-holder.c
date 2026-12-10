#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    FILE *ready = fopen(argv[1], "w");
    if (!ready || fclose(ready) != 0) return 1;
    sleep(120);
    return 0;
}
