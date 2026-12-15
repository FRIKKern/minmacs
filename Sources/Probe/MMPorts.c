#include "MMRead.h"
#include <arpa/inet.h>
#include <libproc.h>
#include <netinet/tcp_fsm.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

// Inventory only this uid's TCP listeners. No connections, commands, process
// arguments, remote addresses or executable paths are needed.
void MMPorts(MMProbe *p) {
    pid_t ids[4096];
#if MM_TEST_MODE
    ids[0] = getpid();
    int bytes = sizeof(pid_t);
#else
    int bytes = proc_listpids(PROC_UID_ONLY,getuid(),ids,sizeof ids);
#endif
    if (bytes <= 0 || bytes >= (int)sizeof ids || bytes % sizeof *ids) { p->reply.partial = 1; return; }
    bool seen[65536] = {0};
    for (unsigned i = 0; i < bytes/sizeof(pid_t); i++) {
        if (ids[i] <= 1) continue;
        struct proc_fdinfo fds[1024];
        int n = proc_pidinfo(ids[i],PROC_PIDLISTFDS,0,fds,sizeof fds);
        if (n <= 0 || n >= (int)sizeof fds || n % sizeof *fds) {
            p->reply.partial = 1;
            return;
        }
        for (unsigned j = 0; j < n/sizeof *fds; j++) {
            struct socket_fdinfo info;
            if (fds[j].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
            if (proc_pidfdinfo(ids[i],fds[j].proc_fd,PROC_PIDFDSOCKETINFO,&info,sizeof info) != sizeof info) {
                p->reply.partial = 1;
                return;
            }
            if (info.psi.soi_kind != SOCKINFO_TCP || info.psi.soi_proto.pri_tcp.tcpsi_state != TCPS_LISTEN) continue;
            uint16_t port = ntohs(info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport);
            if (!port || seen[port]) continue;
            seen[port] = true;
            char id[32];
            snprintf(id,sizeof id,"tcp-%u",port);
            MMRow *row = MMAdd(p,"ports",id,"unknown");
            if (!row) return;
            row->bytes = port;
            strcpy(row->reason,"listen");
        }
    }
}
