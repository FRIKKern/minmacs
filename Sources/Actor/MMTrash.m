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
        !renameatx_np(AT_FDCWD,path,dir,name,RENAME_EXCL) && MMSync(dir);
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
#ifdef MM_ACTOR_BUILD
// Decode the legacy folder's own list. A database path is never a restore instruction.
int MMLegacyItems(int dir,const char *volume,MMLegacyItem **items) {
    char *json=malloc(16*1024*1024);
    if (!json || !MMRead(dir,".minmacs-items",json,16*1024*1024)) { free(json); return -1; }
    NSData *data=[NSData dataWithBytesNoCopy:json length:strlen(json) freeWhenDone:YES];
    NSDictionary *list=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![list isKindOfClass:NSDictionary.class] || !list.count || list.count>10000) return -1;
    *items=calloc(list.count,sizeof **items);
    if (!*items) return -1;
    int n=0;
    for (NSString *name in list) {
        NSDictionary *e=list[name];
        if (![e isKindOfClass:NSDictionary.class] || ![e[@"from"] isKindOfClass:NSString.class] ||
            ![e[@"part"] isKindOfClass:NSString.class] || ![e[@"part"] length] ||
            ![e[@"ino"] isKindOfClass:NSNumber.class] || ![e[@"dev"] isKindOfClass:NSNumber.class] ||
            (e[@"vol"] && ![e[@"vol"] isEqual:@(volume)]) ||
            (e[@"sha256"] && ![e[@"sha256"] isKindOfClass:NSString.class])) return -1;
        MMLegacyItem *item=*items+n++;
        if ([name hasPrefix:@"."] || [name containsString:@"/"] || !name.length ||
            ![name getFileSystemRepresentation:item->name maxLength:sizeof item->name] ||
            ![e[@"from"] getFileSystemRepresentation:item->path maxLength:sizeof item->path] ||
            (e[@"sha256"] && strlcpy(item->hash,[e[@"sha256"] UTF8String],65)>=65)) return -1;
        item->ino=[e[@"ino"] unsignedLongLongValue];
        item->dev=[e[@"dev"] unsignedIntValue];
    }
    return n;
}
#endif
