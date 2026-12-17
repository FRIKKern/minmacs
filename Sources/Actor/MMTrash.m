#ifdef MM_ACTOR_BUILD
#import <Foundation/Foundation.h>
#include "MMActor.h"

bool MMTrash(MMActor *a, const char *path, char result[PATH_MAX]) {
    if (MMStudioStop(a)) return false;
#ifdef MM_TEST_MODE
    // Fixtures must never contact Finder or move data to the user's Trash.
    int dir=MMPrivateDir(a->homeFD,".Trash",true);
    if (dir<0) return false;
    const char *name=strrchr(path,'/')+1;
    bool ok=snprintf(result,PATH_MAX,"%s/.Trash/%s",a->home,name)<PATH_MAX &&
        !renameatx_np(AT_FDCWD,path,dir,name,RENAME_EXCL) && MMSyncDir(dir);
    close(dir);
    return ok;
#else
    NSURL *url=[NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
    NSURL *moved=nil;
    return [[NSFileManager defaultManager] trashItemAtURL:url resultingItemURL:&moved error:nil] &&
        moved.isFileURL && [moved getFileSystemRepresentation:result maxLength:PATH_MAX];
#endif
}
#endif
