// Check real audit tokens on both fixture listeners, without sending a request.
#include "Shell/MMObservatoryPeer.h"
#include <assert.h>

int main(int argc,char **argv) {
    @autoreleasepool {
        assert(argc==4);
        for (int actor=0;actor<=1;actor++) {
            int fd=socket(AF_UNIX,SOCK_STREAM,0);
            struct sockaddr_un addr={.sun_family=AF_UNIX};
            assert(fd>=0 && strlcpy(addr.sun_path,argv[actor+1],sizeof addr.sun_path)<sizeof addr.sun_path);
            addr.sun_len=(uint8_t)SUN_LEN(&addr);
            assert(!connect(fd,(struct sockaddr *)&addr,addr.sun_len));
            assert(MMObservatoryVerifyPeer(fd,actor,argv[3]));
            assert(!MMObservatoryVerifyPeer(fd,!actor,argv[3]));
            assert(!MMObservatoryVerifyPeer(fd,actor,"/dev/null"));
            close(fd);
        }
    }
    return 0;
}
