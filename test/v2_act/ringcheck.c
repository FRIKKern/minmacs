#include "Core/V2/MMRing.h"
#include <assert.h>
#include <fcntl.h>
#include <stdlib.h>
int main(int argc,char **argv) {
    assert(argc==3);
    MMRing ring;
    int dir=open(argv[1],O_DIRECTORY);
    assert(dir>=0 && MMRingOpen(&ring,dir));
    for (unsigned day=0;day<9;day++) {
        uint64_t t=strtoull(argv[2],NULL,10)+day*86400;
        bool present=day!=2 && day!=6;
        for (unsigned h=0;h<24;h++) {
            MMPoint p;
            assert(MMRingRead(&ring,3600,t+h*3600,&p)==present);
            if (present) assert(p.usedBytes==123+h && p.freeBytes==999-h);
        }
        for (unsigned i=0;i<23;i++) {
            uint64_t bytes;
            assert(MMRingOwner(&ring,5+i,t,&bytes)==present);
            if (present) assert(bytes==i+day);
        }
    }
}
