#include "Core/V2/MMRing.h"
#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
int main(int argc,char **argv) {
    assert(argc==3);
    MMRing ring;
    int dir=open(argv[1],O_DIRECTORY);
    assert(dir>=0 && MMRingOpen(&ring,dir));
    for (unsigned day=0;day<9;day++) {
        uint64_t t=strtoull(argv[2],NULL,10)+day*86400;
        for (unsigned h=0;h<24;h++) {
            MMPoint p;
            uint64_t at=t+h*3600;
            if (!MMRingRead(&ring,3600,at,&p)) continue;
            if (!(p.missing&MMMissingMemory)) printf("core.memory.used %llu %llu\n",at,p.usedBytes);
            if (!(p.missing&MMMissingDisk)) printf("core.disk.free %llu %llu\n",at,p.freeBytes);
        }
        uint64_t bytes;
        if (MMRingVolume(&ring,t,&bytes)) printf("noonoo.disk.-volume %llu %llu\n",t,bytes);
        for (unsigned i=1;i<=32;i++)
            if (MMRingImportedOwner(&ring,i,t,&bytes)) printf("%u %llu %llu\n",i,t,bytes);
    }
}
