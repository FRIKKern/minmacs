#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    struct proc_bsdinfo b;
    if (argc != 2 || proc_pidinfo(atoi(argv[1]),PROC_PIDTBSDINFO,0,&b,sizeof b) != sizeof b) return 1;
    printf("%llu\n",b.pbi_start_tvsec*1000000+b.pbi_start_tvusec);
}
