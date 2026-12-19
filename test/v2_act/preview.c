// Count walks at the serial bridge boundary. A failed generation must
// neither reuse the last names nor make its own partial result reusable.
#include "Probe/MMRead.h"
#include <assert.h>
#include <string.h>

static unsigned walks;
static void discover(MMProbe *p,MMVisit visit) {
    assert(!visit && p->observePath);
    if (++walks==2) p->reply.partial=1;
    else p->observePath("fixture","/fixture/tree");
}

#define MMDiscover discover
#include "Daemon/MMBridge.c"
#undef MMDiscover

const char *MMActorOptions[12];
const char *MMInventoryHome(void) { return "/fixture"; }

int main(void) {
    static MMProbe p;
    static MMInventory inv;
    inv.index.count=1;
    inv.index.rows[0]=(MMRow){.kind="trees",.id="fixture"};
    assert(indexPaths(&p,&inv) && !strcmp(paths[0],"/fixture/tree"));
    assert(indexPaths(&p,&inv) && walks==1);
    inv.generation++;
    assert(!indexPaths(&p,&inv) && !*paths[0] && walks==2);
    assert(indexPaths(&p,&inv) && walks==3);
    assert(indexPaths(&p,&inv) && walks==3);
    return 0;
}
