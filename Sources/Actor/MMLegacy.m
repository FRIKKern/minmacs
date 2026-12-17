#ifdef MM_ACTOR_BUILD
#import <Foundation/Foundation.h>
#import "Core/Graph/MMHistoryWeek.h"
#include "MMMigration.h"
#include "Core/V2/MMRing.h"
#include <dirent.h>
#include <CommonCrypto/CommonDigest.h>
#include <sys/clonefile.h>

static NSData *encode(id object) {
    return [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingSortedKeys error:nil];
}

static NSString *hash(NSData *data) {
    if (!data) return nil;
    char out[65];
    MMHash(data.bytes,data.length,out);
    return @(out);
}

static bool publish(int dir,const char *name,id object) {
    NSData *data=encode(object);
    return data && MMPublish(dir,name,data.bytes,data.length);
}

// Bound a single JSON object or SQLite page independently of history size.
enum { RecordLimit=256*1024*1024 };

static NSData *readData(int dir,const char *name) {
    struct stat st;
    if (fstatat(dir,name,&st,AT_SYMLINK_NOFOLLOW) || !S_ISREG(st.st_mode) ||
        st.st_size<0 || st.st_size>RecordLimit) return nil;
    char *bytes=malloc(st.st_size+1);
    if (!bytes || !MMRead(dir,name,bytes,st.st_size+1)) { free(bytes); return nil; }
    return [NSData dataWithBytesNoCopy:bytes length:st.st_size freeWhenDone:YES];
}

static id decode(NSData *data) {
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}

static NSArray *query(char *uri,char *sql) {
    size_t cap=RecordLimit;
    char *bytes=malloc(cap);
    if (!bytes || !MMSQL(uri,sql,bytes,cap,true)) { free(bytes); return nil; }
    id rows=decode([NSData dataWithBytesNoCopy:bytes length:strlen(bytes) freeWhenDone:YES]);
    return [rows isKindOfClass:NSArray.class] ? rows : nil;
}

static bool text(NSString *s) {
    return [s isKindOfClass:NSString.class] && s.length && s.UTF8String &&
        strlen(s.UTF8String)==[s lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
}

static bool token(NSString *s) { return text(s) && MMName(s.UTF8String); }
static bool dict(id d) { return [d isKindOfClass:NSDictionary.class]; }
static bool array(id d) { return [d isKindOfClass:NSArray.class]; }
static bool number(id d) { return [d isKindOfClass:NSNumber.class]; }

static bool points(MMActor *a,int archive,char *uri) {
    NSArray *rows=query(uri,"SELECT json_group_array(json_array(series,bucket,at,value)) FROM "
        "(SELECT * FROM points ORDER BY series COLLATE BINARY,at,bucket)");
    if (!rows) return false;
    NSMutableDictionary *map=[NSMutableDictionary dictionary],*hours=[NSMutableDictionary dictionary];
    NSMutableArray *unknown=[NSMutableArray array];
    MMRing ring;
    if (!MMRingOpen(&ring,a->dir)) return false;
    bool ok=true;
    for (NSArray *row in rows) {
        NSString *series=row[0];
        if (!text(series) || !number(row[2]) || !number(row[3]) || [row[2] doubleValue]<86400 ||
            [row[3] doubleValue]<0 || [row[3] doubleValue]>=0x1p63) { ok=false; break; }
        uint64_t ts=[row[2] unsignedLongLongValue],value=[row[3] unsignedLongLongValue];
        if ([series isEqual:MMHistoryWeekDisk] || [series isEqual:MMHistoryWeekMemory]) {
            NSNumber *key=@(ts/3600*3600);
            if (!hours[key]) hours[key]=[NSMutableDictionary dictionary];
            hours[key][series]=@(value);
            continue;
        }
        unsigned slot=0;
        if (![series isEqual:@"noonoo.disk.-volume"]) {
            if ([series hasPrefix:@"noonoo.disk."] && token([series substringFromIndex:12]) &&
                !map[series] && map.count<MMOwnerClasses) map[series]=@(map.count+1);
            if (!map[series]) { [unknown addObject:row]; continue; }
            slot=[map[series] unsignedIntValue];
        }
        if (!MMRingImportDay(&ring,slot,ts/86400*86400,value)) { ok=false; break; }
    }
    for (NSNumber *key in [hours.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSNumber *mem=hours[key][MMHistoryWeekMemory],*disk=hours[key][MMHistoryWeekDisk];
        MMPoint p={.time=key.unsignedLongLongValue,.usedBytes=mem.unsignedLongLongValue,
            .freeBytes=disk.unsignedLongLongValue,.missing=(mem ? 0 : MMMissingMemory)|(disk ? 0 : MMMissingDisk)};
        if (!MMRingImportHour(&ring,p)) { ok=false; break; }
    }
    ok=ok && MMFullSyncFile(ring.fd) && publish(a->dir,"owner-map.json",map) &&
        publish(archive,"unknown-series.json",unknown);
    close(ring.fd);
    NSMutableSet *reported=[NSMutableSet set];
    for (NSArray *row in unknown) if (![reported containsObject:row[0]]) {
        [reported addObject:row[0]];
        fprintf(stderr,"Archived unknown series %s\n",[row[0] UTF8String]);
    }
    return ok;
}

static bool knownLinks(void *context,const struct stat *st);

static NSString *digestWithLinks(NSString *path,bool sync,NSDictionary *links,uint64_t *files) {
    if (!text(path)) return nil;
    int parent=MMStartupDir(path.stringByDeletingLastPathComponent.fileSystemRepresentation);
    if (parent<0) return nil;
    char hex[65];
    bool ok=MMTrackedDigest(parent,path.lastPathComponent.fileSystemRepresentation,hex,files,NULL,sync,
                            links.count ? knownLinks : NULL,(__bridge void *)links);
    close(parent);
    return ok ? @(hex) : nil;
}

static NSString *digest(NSString *path,bool sync) {
    return digestWithLinks(path,sync,nil,NULL);
}

static NSDictionary *binding(const struct stat *st) {
    return @{@"dev":@(st->st_dev),@"ino":@(st->st_ino),@"mode":@(st->st_mode)};
}

static bool matches(const struct stat *st,NSDictionary *saved) {
    return st->st_uid==getuid() && [saved[@"dev"] isEqual:@(st->st_dev)] &&
        [saved[@"ino"] isEqual:@(st->st_ino)] && [saved[@"mode"] isEqual:@(st->st_mode)];
}

static bool statPath(NSString *path,struct stat *st) {
    int parent=MMStartupDir(path.stringByDeletingLastPathComponent.fileSystemRepresentation);
    if (parent<0) return false;
    bool ok=!fstatat(parent,path.lastPathComponent.fileSystemRepresentation,st,AT_SYMLINK_NOFOLLOW);
    close(parent);
    return ok;
}

static NSDictionary *identity(MMActor *a,int dir,NSString *name,NSDictionary *item) {
    struct stat st;
    return number(item[@"ino"]) && (item[@"vol"] ? [item[@"vol"] isEqual:@(a->volume)] : (number(item[@"dev"]) && [item[@"dev"] intValue]==a->dev)) &&
        !fstatat(dir,name.fileSystemRepresentation,&st,AT_SYMLINK_NOFOLLOW) && st.st_dev==a->dev &&
        st.st_uid==getuid() && st.st_ino==[item[@"ino"] unsignedLongLongValue] &&
        (S_ISDIR(st.st_mode) || (S_ISREG(st.st_mode) && st.st_nlink==1)) ? binding(&st) : nil;
}

static bool same(NSDictionary *w,NSDictionary *item) {
    return dict(w) && [w[@"ino"] isEqual:item[@"ino"]] && [w[@"from"] isEqual:item[@"from"]] &&
        ((!w[@"vol"] && !item[@"vol"] && [w[@"dev"] isEqual:item[@"dev"]]) ||
         [w[@"vol"] isEqual:item[@"vol"]]);
}

static bool validDestination(MMActor *a,NSString *path) {
    if (!text(path)) return false;
    char leaf[NAME_MAX+1];
    int dest=MMRemovalWallWhyNot(a,path.fileSystemRepresentation,leaf);
    if (dest<0) return false;
    close(dest);
    return true;
}

static bool destination(MMActor *a,NSString *path,bool create);

static bool relative(NSString *path) {
    if (!text(path) || path.isAbsolutePath) return false;
    for (NSString *name in [path componentsSeparatedByString:@"/"])
        if (!name.length || [name isEqual:@"."] || [name isEqual:@".."] ||
            [name.lowercaseString isEqual:@".git"] || strlen(name.fileSystemRepresentation)>NAME_MAX) return false;
    return true;
}

// Only a verified, planned checkout permits an absent parent. The wall
// must accept the first absent component under a pinned existing ancestor.
static bool planned(MMActor *a,NSString *target,NSArray *trees) {
    if (!text(target)) return false;
    for (NSDictionary *tree in trees) {
        NSString *prefix=[tree[@"worktree"] stringByAppendingString:@"/"];
        if ([target hasPrefix:prefix])
            return relative([target substringFromIndex:prefix.length]) && destination(a,target,false);
    }
    return validDestination(a,target);
}

// The database and independent list must agree. The sealed manifest also
// pins each source's digest, including the list that witnessed the move.
static bool addItem(MMActor *a,NSMutableArray *items,NSString *source,NSString *target,
                    NSDictionary *entry,NSString *kind,NSArray *trees) {
    if (!planned(a,target,trees)) return false;
    NSString *sha=digest(source,true);
    if (!sha) return false;
    int dir=MMStartupDir(source.stringByDeletingLastPathComponent.fileSystemRepresentation);
    if (dir<0) return false;
    NSDictionary *saved=identity(a,dir,source.lastPathComponent,entry);
    close(dir);
    if (!saved) return false;
    NSMutableDictionary *item=[saved mutableCopy];
    [item addEntriesFromDictionary:@{@"source":source,@"destination":target,@"sha256":sha,@"kind":kind}];
    [items addObject:item];
    return true;
}

static bool trash(MMActor *a,NSDictionary *body,NSMutableArray *items,NSMutableDictionary *evidence,NSArray *trees,
                  NSMutableDictionary *witnesses) {
    NSString *rid=body[@"rid"];
    NSDictionary *p=body[@"payload"],*held=p[@"held"];
    NSArray *trashed=p[@"trashed"];
    if (!trashed.count && !held) return true;
    NSString *file=[rid stringByAppendingPathExtension:@"json"];
    int dir=MMDir(a->supportFD,"core/trashed",a->dev);
    if (dir<0) return false;
    NSData *data=readData(dir,file.UTF8String);
    close(dir);
    NSDictionary *list=decode(data);
    if (!dict(list) || !array(list[@"items"])) return false;
    NSString *listPath=[@(a->root) stringByAppendingFormat:@"/core/trashed/%@",file];
    NSString *sha=digest(listPath,true);
    if (!sha) return false;
    evidence[listPath]=sha;
    NSString *bin=[@(a->home) stringByAppendingString:@"/.Trash"];
    for (NSDictionary *e in held ? [(trashed ?: @[]) arrayByAddingObject:held] : trashed) {
        if (!dict(e) || !text(e[@"to"]) || !text(e[@"from"]) ||
            ![[e[@"to"] stringByDeletingLastPathComponent] isEqual:bin]) return false;
        NSDictionary *found=nil;
        for (NSDictionary *w in list[@"items"]) {
            if (!dict(w) || !text(w[@"from"]) || !number(w[@"ino"])) return false;
            if (same(w,e) && [w[@"to"] isEqual:e[@"to"]]) {
                if (found) return false;
                found=w;
            }
        }
        if (!found) return false;
        if (found[@"purged"]) {
            // Only a completed purge on the independent list explains
            // absence. A skipped purge, or a surviving source, never does.
            int fd=MMDir(a->homeFD,".Trash",a->dev);
            if (fd<0) return false;
            bool gone=[body[@"state"] isEqual:@"done"] && number(found[@"purged"]) &&
                [found[@"purged"] doubleValue]>0 && !found[@"purgeSkipped"] &&
                MMAbsent(fd,[e[@"to"] lastPathComponent].fileSystemRepresentation);
            close(fd);
            if (!gone) return false;
            continue;
        }
        if (e!=held) {
            if (!addItem(a,items,e[@"to"],e[@"from"],e,@"trash",trees)) return false;
            continue;
        }
        int fd=MMDir(a->homeFD,".Trash",a->dev);
        if (fd<0) return false;
        NSDictionary *directory=identity(a,fd,[e[@"to"] lastPathComponent],e);
        close(fd);
        if (!directory || !S_ISDIR([directory[@"mode"] intValue])) return false;
        witnesses[e[@"to"]]=directory;
        for (NSDictionary *member in held[@"members"]) {
            if (!dict(member) || !text(member[@"name"]) || !number(member[@"ino"])) return false;
            NSString *name=member[@"name"];
            if ([name containsString:@"/"] || [name isEqual:@"."] || [name isEqual:@".."]) return false;
            NSMutableDictionary *idn=[member mutableCopy];
            idn[@"vol"]=held[@"memberVol"];
            idn[@"dev"]=held[@"memberDev"];
            NSString *src=[e[@"to"] stringByAppendingPathComponent:name];
            NSString *dst=[[e[@"from"] stringByDeletingLastPathComponent] stringByAppendingPathComponent:name];
            int holder=MMStartupDir([e[@"to"] fileSystemRepresentation]);
            if (holder<0) return false;
            bool absent=MMAbsent(holder,name.fileSystemRepresentation);
            close(holder);
            if (absent) {
                char leaf[NAME_MAX+1];
                int parent=MMRemovalWallWhyNot(a,dst.fileSystemRepresentation,leaf);
                if (parent<0) return false;
                NSDictionary *intact=identity(a,parent,name,idn);
                close(parent);
                if (!intact) return false;
                witnesses[dst]=intact;
            } else if (!addItem(a,items,src,dst,idn,@"trash",trees)) return false;
        }
    }
    return true;
}

static bool restoreItem(MMActor *a,NSDictionary *c,NSDictionary *item);

// Populate the index first. Put the saved inodes back exclusively, then
// check out only the remaining entries. No Git checkout may replace a
// saved file or write through a symlink in one of its parents.
static bool checkout(MMActor *a,MMProbe *probe,NSDictionary *b,NSArray *tracked) {
    NSString *tree=b[@"worktree"];
    int (^run)(NSArray *,char *,size_t)=^int(NSArray *args,char *out,size_t cap) {
        char *argv[96]={probe->git,"--no-optional-locks","--no-replace-objects","-c","core.hooksPath=/dev/null",
            "-c","core.fsmonitor=false","-c","gc.auto=0","-c","protocol.allow=never","-C",(char *)tree.fileSystemRepresentation};
        size_t i=0;
        while (argv[i]) i++;
        for (NSString *arg in args) argv[i++]=(char *)arg.UTF8String;
        return !MMStudioStop(a) && MMGitIdentity(probe) ? MMRun(argv,out,cap) : -1;
    };
    char response[8192];
    if (run(@[@"read-tree",b[@"head"]],response,sizeof response)<0) return false;
    NSMutableDictionary *saved=[NSMutableDictionary dictionary];
    for (NSDictionary *item in tracked) saved[item[@"relative"]]=item;
    NSMutableArray *others=[NSMutableArray array];
    NSMutableData *index=[NSMutableData dataWithLength:32*1024*1024];
    int n=run(@[@"ls-files",@"-sz"],index.mutableBytes,index.length);
    if (n<0) return false;
    const char *data=index.bytes;
    for (int pos=0;pos<n;) {
        const char *row=data+pos,*tab=strchr(row,'\t');
        pos+=strlen(row)+1;
        if (pos>n || !tab) return false;
        NSString *rel=[NSString stringWithUTF8String:tab+1];
        if (!relative(rel)) return false;
        if (!saved[rel]) [others addObject:rel];
        else {
            if (strncmp(row,"100644 ",7) && strncmp(row,"100755 ",7)) return false;
            [saved removeObjectForKey:rel];
        }
    }
    if (saved.count) return false;
    for (NSDictionary *item in tracked) if (!restoreItem(a,nil,item)) return false;
    for (NSUInteger i=0;i<others.count;i+=64) {
        NSArray *batch=[others subarrayWithRange:NSMakeRange(i,MIN(64,others.count-i))];
        if (run([@[@"checkout-index",@"--"] arrayByAddingObjectsFromArray:batch],response,sizeof response)<0) return false;
    }
    return true;
}

static bool git(MMActor *a,NSDictionary *b,NSArray *restore) {
    NSString *repo=b[@"repo"],*tree=b[@"worktree"],*head=b[@"head"],*bundle=b[@"path"];
    if (!text(repo) || !text(head) || head.length!=40 || strspn(head.UTF8String,"0123456789abcdef")!=40 ||
        !validDestination(a,tree) || ![repo hasPrefix:[@(a->home) stringByAppendingString:@"/"]]) return false;
    int root=MMStartupDir(repo.fileSystemRepresentation);
    int admin=MMDir(root,".git",a->dev);
    if (root>=0) close(root);
    if (admin<0) return false;
    close(admin);
    MMProbe *probe=calloc(1,sizeof *probe);
    if (!probe || !MMGitBinary(probe)) { free(probe); return false; }
    bool (^run)(NSArray *)=^bool(NSArray *args) {
        char *argv[32]={probe->git,"--no-optional-locks","--no-replace-objects","-c","core.hooksPath=/dev/null",
            "-c","core.fsmonitor=false","-c","gc.auto=0","-c","protocol.allow=never","-C",(char *)repo.fileSystemRepresentation};
        size_t index=0;
        while (argv[index]) index++;
        for (NSString *arg in args) argv[index++]=(char *)arg.fileSystemRepresentation;
        char response[8192];
        if (!MMGitIdentity(probe) || MMRun(argv,response,sizeof response)<0) return false;
        if ([args[1] isEqual:@"list-heads"]) return !strncmp(response,head.UTF8String,40) && !strcmp(response+40," HEAD\n");
        return true;
    };
    bool ok=!bundle || (run(@[@"bundle",@"verify",bundle]) && run(@[@"bundle",@"list-heads",bundle,@"HEAD"]));
    if (ok && !run(@[@"cat-file",@"-e",[head stringByAppendingString:@"^{commit}"]]))
        ok=bundle && (!restore || run(@[@"bundle",@"unbundle",bundle]));
    if (ok && restore) {
        NSMutableArray *tracked=[NSMutableArray array];
        for (NSDictionary *item in restore)
            if ([item[@"kind"] isEqual:@"tracked"] && [item[@"tree"] isEqual:tree]) [tracked addObject:item];
        ok=!MMStudioStop(a) && (tracked.count ?
            (run(@[@"worktree",@"add",@"--detach",@"--no-checkout",tree,head]) && checkout(a,probe,b,tracked)) :
            run(@[@"worktree",@"add",@"--detach",tree,head]));
    }
    free(probe);
    return ok;
}

static NSString *inodeKey(const struct stat *st) {
    return [NSString stringWithFormat:@"%d-%llu",st->st_dev,st->st_ino];
}

// Count directory entries, not spellings. A case-insensitive lookup or two
// records for one checkout must never stand in for an unknown external link.
static NSString *aliasEntry(NSString *path,const struct stat *expected) {
    int fd=MMStartupDir(path.stringByDeletingLastPathComponent.fileSystemRepresentation);
    if (fd<0) return nil;
    const char *name=path.lastPathComponent.fileSystemRepresentation;
    struct stat parent,st;
    DIR *dir=NULL;
    if (!fstat(fd,&parent) && !fstatat(fd,name,&st,AT_SYMLINK_NOFOLLOW) &&
        st.st_dev==expected->st_dev && st.st_ino==expected->st_ino && S_ISREG(st.st_mode))
        dir=fdopendir(fd);
    if (!dir) { close(fd); return nil; }
    NSString *entry=nil;
    struct dirent *e;
    while ((e=readdir(dir))) if (e->d_ino==st.st_ino && !strcmp(e->d_name,name)) {
        entry=[NSString stringWithFormat:@"%llu/%@",parent.st_ino,path.lastPathComponent];
        break;
    }
    closedir(dir);
    return entry;
}

static bool knownLinks(void *context,const struct stat *st) {
    NSDictionary *links=(__bridge NSDictionary *)context;
    NSArray *aliases=links[inodeKey(st)];
    if (!aliases.count || aliases.count!=st->st_nlink) return false;
    NSMutableSet *seen=[NSMutableSet set];
    for (NSArray *locations in aliases) {
        NSString *entry=nil;
        for (NSString *path in locations) if ((entry=aliasEntry(path,st))) break;
        if (!entry || [seen containsObject:entry]) return false;
        [seen addObject:entry];
    }
    return true;
}

// A put-back checkout must still point into the recorded repository, with
// the reciprocal Git registration. Never follow an arbitrary checkout link.
static bool registeredTree(MMActor *a,NSDictionary *b) {
    NSString *tree=b[@"worktree"],*repo=b[@"repo"];
    if (!text(repo) || !validDestination(a,tree)) return false;
    int fd=MMStartupDir(tree.fileSystemRepresentation);
    if (fd<0) return false;
    char link[PATH_MAX];
    bool ok=MMRead(fd,".git",link,sizeof link);
    close(fd);
    if (!ok) return false;
    link[strcspn(link,"\n")]=0;
    NSString *prefix=[NSString stringWithFormat:@"gitdir: %@/.git/worktrees/",repo];
    if (![@(link) hasPrefix:prefix] || !token([@(link) substringFromIndex:prefix.length])) return false;
    fd=MMStartupDir(link+8);
    if (fd<0) return false;
    ok=MMRead(fd,"gitdir",link,sizeof link);
    close(fd);
    if (!ok) return false;
    link[strcspn(link,"\n")]=0;
    return [@(link) isEqual:[tree stringByAppendingPathComponent:@".git"]];
}

// A restored record no longer offers undo, but its recovery directory can
// still share a tracked inode with a later removal. Seal the possible names
// of each link across the inventory rename and subsequent approved undo.
static bool recoverable(NSDictionary *body,bool parts);

static NSDictionary *trackedLinks(MMActor *a,NSDictionary *latest,NSDictionary *roots) {
    NSMutableDictionary *links=[NSMutableDictionary dictionary];
    NSMutableSet *checkouts=[NSMutableSet set];
    for (NSString *rid in latest) @autoreleasepool {
        NSDictionary *body=latest[rid],*p=body[@"payload"],*b=p[@"bundle"] ?: p[@"worktree"];
        if (![body[@"expert"] isEqual:@"workforest"] || !text(b[@"worktree"])) continue;
        NSString *src=[@(a->root) stringByAppendingFormat:@"/workforest/recovery/%@.tracked",rid];
        NSString *dst=[@(a->root) stringByAppendingFormat:@"/v2/returns/%@/%@.tracked",roots[rid],rid];
        bool active=recoverable(body,false);
        for (NSString *rel in p[@"trackedRecovery"]) {
            if (!relative(rel)) continue;
            NSString *file=[src stringByAppendingPathComponent:rel];
            struct stat st,other;
            if (!statPath(file,&st) || !S_ISREG(st.st_mode) || st.st_uid!=getuid() ||
                st.st_dev!=a->dev || st.st_nlink<=1) continue;
            NSString *key=inodeKey(&st),*target=[b[@"worktree"] stringByAppendingPathComponent:rel];
            if (!links[key]) links[key]=[NSMutableArray array];
            NSMutableArray *group=links[key];
            bool back=validDestination(a,b[@"worktree"]) && statPath(target,&other) &&
                other.st_dev==st.st_dev && other.st_ino==st.st_ino && registeredTree(a,b);
            if (back && ![checkouts containsObject:target]) {
                [checkouts addObject:target];
                [group addObject:@[target]];
            }
            NSMutableArray *names=[NSMutableArray arrayWithObject:file];
            if (active) {
                [names addObject:[dst stringByAppendingPathComponent:rel]];
                if (!back) [names addObject:target];
            }
            [group addObject:names];
        }
    }
    return links;
}

static bool expert(MMActor *a,NSDictionary *body,NSMutableArray *items,NSMutableDictionary *evidence,
                   NSMutableArray *trees,NSMutableArray *moves,NSString *root,NSDictionary *aliases) {
    NSString *rid=body[@"rid"],*owner=body[@"expert"] ?: @"core";
    if (!token(owner)) return false;
    NSDictionary *p=body[@"payload"],*b=p[@"bundle"],*copy=p[@"recovery"];
    NSString *base=[@(a->root) stringByAppendingPathComponent:owner];
    if (b) {
        NSString *file=[base stringByAppendingFormat:@"/bundles/%@.bundle",rid];
        if (![file isEqual:b[@"path"]]) return false;
        NSString *sha=digest(file,true);
        if (!sha) return false;
        evidence[file]=sha;
    } else if ([body[@"state"] isEqual:@"done"] || [p[@"trackedRecovery"] count]) b=p[@"worktree"];
    if (b) {
        if (!git(a,b,nil)) return false;
        [trees addObject:b];
    }
    NSArray *tracked=p[@"trackedRecovery"];
    NSString *folderName=[rid stringByAppendingString:@".tracked"];
    bool putBack=false;
    if (tracked.count) {
        if (!b || ![owner isEqual:@"workforest"]) return false;
        NSString *src=[base stringByAppendingFormat:@"/recovery/%@",folderName];
        NSString *dst=[@(a->root) stringByAppendingFormat:@"/v2/returns/%@/%@",root,folderName];
        NSMutableDictionary *links=[NSMutableDictionary dictionary];
        NSMutableSet *seen=[NSMutableSet set];
        for (NSString *rel in tracked) {
            if (!relative(rel) || [seen containsObject:rel]) return false;
            [seen addObject:rel];
            NSString *file=[src stringByAppendingPathComponent:rel];
            NSString *target=[b[@"worktree"] stringByAppendingPathComponent:rel];
            struct stat st,other;
            if (!statPath(file,&st) || !S_ISREG(st.st_mode) || st.st_dev!=a->dev) return false;
            NSString *key=inodeKey(&st);
            NSDictionary *group=aliases[key] ? @{key:aliases[key]} : @{};
            [links addEntriesFromDictionary:group];
            NSString *sum=digestWithLinks(file,false,group,NULL);
            if (!sum) return false;
            if (!planned(a,target,trees)) {
                if (!group.count || !statPath(target,&other) || other.st_dev!=st.st_dev ||
                    other.st_ino!=st.st_ino || !registeredTree(a,b)) return false;
                putBack=[body[@"state"] isEqual:@"failed"] && [body[@"kind"] isEqual:@"remove"];
            }
            NSMutableDictionary *item=[binding(&st) mutableCopy];
            [item addEntriesFromDictionary:@{@"kind":@"tracked",@"tree":b[@"worktree"],@"relative":rel,
                @"source":[dst stringByAppendingPathComponent:rel],@"destination":target,@"sha256":sum,@"links":group}];
            [items addObject:item];
        }
        uint64_t files=0;
        NSString *sha=digestWithLinks(src,true,links,&files);
        if (!sha || files!=tracked.count) return false;
        [moves addObject:@{@"source":src,@"destination":dst,@"sha256":sha,@"links":links}];
    } else if (b && [owner isEqual:@"workforest"]) {
        int dir=MMDir(a->supportFD,"workforest/recovery",a->dev);
        if (dir<0 && errno!=ENOENT) return false;
        if (dir>=0) {
            bool absent=MMAbsent(dir,folderName.fileSystemRepresentation);
            close(dir);
            if (!absent) return false;
        }
    }
    if (!copy) return true;
    NSString *folder=[base stringByAppendingFormat:@"/recovery/%@",rid];
    if (![folder isEqual:copy[@"dir"]] || !text(copy[@"root"]) || !array(copy[@"saved"])) return false;
    NSString *sha=digest(folder,true);
    if (!sha) return false;
    // A failed removal can put the registered checkout back with its ignored
    // files. Keep the independent snapshot beside the verified tracked links.
    NSString *saved=folder;
    if (putBack) {
        saved=[@(a->root) stringByAppendingFormat:@"/v2/returns/%@/%@.ignored",root,rid];
        [moves addObject:@{@"source":folder,@"destination":saved,@"sha256":sha}];
    } else evidence[folder]=sha;
    for (NSString *rel in copy[@"saved"]) {
        if (!relative(rel)) return false;
        NSString *src=[folder stringByAppendingPathComponent:rel],*dst=[copy[@"root"] stringByAppendingPathComponent:rel];
        NSString *sum=digest(src,true);
        if (!sum || ![dst hasPrefix:[@(a->home) stringByAppendingString:@"/"]]) return false;
        if (b && (![copy[@"root"] isEqual:b[@"worktree"]] ||
            (!planned(a,dst,trees) && !(putBack && validDestination(a,dst))))) return false;
        [items addObject:@{@"kind":@"copy",@"source":[saved stringByAppendingPathComponent:rel],
                           @"destination":dst,@"sha256":sum}];
    }
    return true;
}

// MMUndoRecord.canRestore, including failed moves and pending held families.
// A restorer or restart is retained as data only. Migration never executes it.
static bool recoverable(NSDictionary *body,bool parts) {
    NSDictionary *p=body[@"payload"];
    NSString *state=body[@"state"];
    bool held=[p[@"held"][@"members"] count]>0;
    if ([state isEqual:@"pending"]) return held && [p[@"heldCheckpoint"] boolValue];
    bool done=[state isEqual:@"done"];
    if ((!done && ![state isEqual:@"failed"]) || [body[@"kind"] isEqual:@"tool"]) return false;
    if (done && [p[@"removal"][@"deleted"] boolValue] && [p[@"removal"][@"choice"] isEqual:@"delete"]) return false;
    if (parts || held || [p[@"trackedRecovery"] count] || [p[@"trashed"] count] || [p[@"staged"] count] || p[@"bundle"] || p[@"recovery"]) return true;
    return done && (p[@"worktree"] || p[@"restart"] || p[@"relaunch"] || p[@"reopen"]);
}

static bool valid(NSDictionary *row) {
    NSDictionary *b=row[@"body"];
    if (!dict(b) || !token(b[@"rid"]) || ![b[@"rid"] isEqual:row[@"rid"]] ||
        ![b[@"state"] isEqual:row[@"state"]] || !number(b[@"at"]) || [b[@"at"] doubleValue]<=0 ||
        ![@[@"pending",@"done",@"failed",@"restored"] containsObject:b[@"state"]] ||
        (b[@"parentRid"] && !token(b[@"parentRid"])) || (b[@"freedBytes"] && !number(b[@"freedBytes"])) ||
        (b[@"kind"] && !text(b[@"kind"])) || !dict(b[@"payload"])) return false;
    NSDictionary *p=b[@"payload"];
    for (NSString *key in @[@"held",@"bundle",@"worktree",@"recovery",@"restart",@"relaunch",@"removal"])
        if (p[key] && !dict(p[key])) return false;
    for (NSString *key in @[@"staged",@"trashed",@"trackedRecovery"])
        if (p[key] && !array(p[key])) return false;
    return (!p[@"held"] || array(p[@"held"][@"members"])) &&
        (!p[@"heldCheckpoint"] || number(p[@"heldCheckpoint"])) &&
        (!p[@"removal"][@"deleted"] || number(p[@"removal"][@"deleted"]));
}

static NSDictionary *folders(MMActor *a) {
    NSMutableDictionary *paths=[NSMutableDictionary dictionary];
    for (NSString *base in @[@"staged",@"returns"]) {
        if (MMAbsent(a->supportFD,base.UTF8String)) continue;
        int fd=MMDir(a->supportFD,base.UTF8String,a->dev);
        if (fd<0) return nil;
        DIR *list=fdopendir(fd);
        if (!list) { close(fd); return nil; }
        bool ok=true;
        while (ok) {
            errno=0;
            struct dirent *e=readdir(list);
            if (!e) { ok=!errno; break; }
            if (!strcmp(e->d_name,".") || !strcmp(e->d_name,"..")) continue;
            if (!MMName(e->d_name) || paths[@(e->d_name)]) { ok=false; break; }
            paths[@(e->d_name)]=base;
        }
        closedir(list);
        if (!ok) return nil;
    }
    return paths;
}

static bool checksum(int dir,NSString *name,NSString *expected,dev_t dev) {
    if (!text(expected) || expected.length!=64) return false;
    int fd=MMRegular(dir,name.fileSystemRepresentation,dev);
    if (fd<0) return false;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    unsigned char bytes[16384],sum[CC_SHA256_DIGEST_LENGTH];
    ssize_t n;
    while ((n=read(fd,bytes,sizeof bytes))>0) CC_SHA256_Update(&ctx,bytes,(CC_LONG)n);
    close(fd);
    CC_SHA256_Final(sum,&ctx);
    char hex[65];
    for (unsigned i=0;i<sizeof sum;i++) snprintf(hex+2*i,3,"%02x",sum[i]);
    return !n && [expected isEqual:@(hex)];
}

static bool staged(MMActor *a,NSString *root,NSString *source,NSDictionary *members,
                   NSMutableArray *items,bool closed,NSArray *trees) {
    int fd=MMStartupDir(source.fileSystemRepresentation);
    if (fd<0) return false;
    char marker[96];
    NSDictionary *list=decode(readData(fd,".minmacs-items"));
    bool ok=MMRead(fd,".minmacs",marker,sizeof marker) && [root isEqual:@(marker)] && dict(list) && list.count;
    NSMutableSet *seen=[NSMutableSet set];
    for (NSString *part in members) {
        if (!ok) break;
        NSDictionary *body=members[part];
        for (NSDictionary *e in body[@"payload"][@"staged"]) {
            if (!dict(e) || !text(e[@"to"]) || ![[e[@"to"] stringByDeletingLastPathComponent] isEqual:source]) {
                ok=false; break;
            }
            NSString *name=[e[@"to"] lastPathComponent];
            NSDictionary *w=list[name];
            if (!same(w,e) || ![w[@"part"] isEqual:part] || [seen containsObject:name]) { ok=false; break; }
            [seen addObject:name];
        }
    }
    if (ok) for (NSString *name in list) {
        NSDictionary *w=list[name];
        if (!dict(w) || !text(name) || [name containsString:@"/"] ||
            [@[@".",@"..",@".minmacs",@".gitignore",@".minmacs-items",@".restored"] containsObject:name] ||
            !token(w[@"part"]) || !members[w[@"part"]] || !identity(a,fd,name,w) ||
            (w[@"sha256"] && !checksum(fd,name,w[@"sha256"],a->dev))) {
            ok=false; break;
        }
        // A crash between the rename and the part's next note leaves only
        // the folder list. Require the recorded part in this same family.
        if (!closed && !addItem(a,items,[source stringByAppendingPathComponent:name],w[@"from"],w,@"staged",trees)) {
            ok=false; break;
        }
    }
    close(fd);
    return ok;
}

// Each historical row appears exactly once. Families retain only the
// fields needed by the mover, never another copy of every member body.
typedef struct { FILE *file; CC_SHA256_CTX sha; } Inventory;

static NSString *finishHash(Inventory *stream) {
    unsigned char sum[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(sum,&stream->sha);
    char hex[65];
    for (unsigned i=0;i<sizeof sum;i++) snprintf(hex+2*i,3,"%02x",sum[i]);
    return @(hex);
}

static bool line(Inventory *out,NSDictionary *record) {
    NSData *data=encode(record);
    if (!data || data.length>=RecordLimit || fwrite(data.bytes,1,data.length,out->file)!=data.length ||
        fputc('\n',out->file)==EOF) return false;
    CC_SHA256_Update(&out->sha,data.bytes,(CC_LONG)data.length);
    CC_SHA256_Update(&out->sha,"\n",1);
    return true;
}

static bool inventory(MMActor *a,char *uri,Inventory *out) {
    NSDictionary *paths=folders(a);
    if (!paths) return false;
    NSMutableDictionary *latest=[NSMutableDictionary dictionary],*roots=[NSMutableDictionary dictionary];
    NSMutableDictionary *families=[NSMutableDictionary dictionary];
    NSMutableSet *parents=[NSMutableSet set];
    long long after=0;
    unsigned page=2048;
    for (;;) @autoreleasepool {
        char sql[512];
        snprintf(sql,sizeof sql,"SELECT json_group_array(json_object('row',row,'rid',rid,'expert',expert,'subject',subject,"
            "'state',state,'at',at,'body',json(body))) FROM "
            "(SELECT * FROM rows WHERE tbl='undo' AND row>%lld ORDER BY row LIMIT %u)",after,page);
        NSArray *rows=query(uri,sql);
        if (!rows && page>1) { page/=2; continue; }
        if (!rows) return false;
        for (NSDictionary *row in rows) {
            if (!valid(row) || !line(out,row)) return false;
            latest[row[@"rid"]]=row[@"body"];
            after=[row[@"row"] longLongValue];
        }
        if (rows.count<page) break;
    }
    for (NSString *rid in [latest.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *root=rid;
        NSUInteger depth=0;
        while (latest[root][@"parentRid"]) {
            root=latest[root][@"parentRid"];
            if (++depth>128 || !latest[root]) return false;
            [parents addObject:root];
        }
        if (!line(out,@{@"rid":rid,@"root":root})) return false;
        roots[rid]=root;
        if (!families[root]) families[root]=[NSMutableDictionary dictionary];
        families[root][rid]=latest[rid];
    }
    for (NSString *rid in paths) if (![rid isEqual:roots[rid]]) return false;
    NSDictionary *aliases=trackedLinks(a,latest,roots);
    for (NSString *root in [families.allKeys sortedArrayUsingSelector:@selector(compare:)]) @autoreleasepool {
        NSDictionary *members=families[root],*body=latest[root];
        NSMutableArray *items=[NSMutableArray array],*trees=[NSMutableArray array];
        NSMutableDictionary *evidence=[NSMutableDictionary dictionary],*witnesses=[NSMutableDictionary dictionary];
        NSMutableArray *moves=[NSMutableArray array],*active=[NSMutableArray array];
        bool open=false,needsFolder=false;
        for (NSString *rid in [members.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSDictionary *part=members[rid],*payload=part[@"payload"];
            bool can=recoverable(part,[parents containsObject:rid]);
            if ([part[@"state"] isEqual:@"pending"] && !can && !paths[root]) return false;
            if (!can) continue;
            open=true;
            needsFolder|=[payload[@"staged"] count]>0;
            [active addObject:part];
            if (!expert(a,part,items,evidence,trees,moves,root,aliases)) return false;
        }
        // A config or cache part can sort before its worktree part.
        for (NSDictionary *part in active)
            if (!trash(a,part,items,evidence,trees,witnesses)) return false;
        if (needsFolder && !paths[root]) return false;
        if (!open && !paths[root]) continue;
        bool closed=!open && [body[@"state"] isEqual:@"restored"];
        NSMutableDictionary *chain=[@{@"rid":root,@"tracked":moves,@"items":items,
            @"trees":trees,@"evidence":evidence,@"witnesses":witnesses} mutableCopy];
        if (paths[root]) {
            NSString *source=[@(a->root) stringByAppendingFormat:@"/%@/%@",paths[root],root];
            if (!staged(a,root,source,members,items,closed,trees)) return false;
            NSString *sha=digest(source,true);
            if (!sha) return false;
            bool archive=closed && [body[@"at"] doubleValue]+30*86400<time(NULL);
            NSString *dest=[@(a->root) stringByAppendingFormat:@"/v2/%@/%@",archive ? @"archive" : @"returns",root];
            chain[@"source"]=source;
            chain[@"destination"]=moves.count ? [dest stringByAppendingPathComponent:@"staged"] : dest;
            chain[@"sha256"]=sha;
            chain[@"archive"]=@(archive);
            if (!closed) open=true;
        }
        chain[@"open"]=@(open && (items.count || trees.count));
        if (!line(out,@{@"chain":chain})) return false;
    }
    return true;
}

// Publish the stream and its footer in a single exclusive rename. An
// interrupted writer leaves no independently published stale checksum.
static bool writePlan(MMActor *a,char *uri,NSDictionary *header) {
    const char *tmp=".migrate-plan.pending";
    if (!MMPrivateFile(a->dir,tmp,S_IFREG,true) || (unlinkat(a->dir,tmp,0) && errno!=ENOENT)) return false;
    int fd=MMOpenFile(a->dir,tmp,O_CREAT|O_EXCL|O_WRONLY);
    if (fd<0) return false;
    Inventory out={.file=fdopen(fd,"w")};
    if (!out.file) { close(fd); return false; }
    CC_SHA256_Init(&out.sha);
    bool ok=line(&out,header) && inventory(a,uri,&out) &&
        fprintf(out.file,"{\"sha256\":\"%s\"}\n",finishHash(&out).UTF8String)>0 &&
        !fflush(out.file) && MMFullSyncFile(fd);
    if (fclose(out.file) || !ok) return false;
    MMCrash("inventory-checksum");
    return !renameatx_np(a->dir,tmp,a->dir,MMPlanName,RENAME_EXCL) && MMSyncDir(a->dir);
}

// Both initial import and every retry pass through this reader. History
// is checked one line at a time and released before reading the next row.
static NSString *readPlan(int dir,NSDictionary *header,NSMutableDictionary *roots,NSMutableDictionary *chains) {
    int fd=MMOpenFile(dir,MMPlanName,O_RDONLY);
    if (fd<0) return nil;
    Inventory in={.file=fdopen(fd,"r")};
    if (!in.file) { close(fd); return nil; }
    CC_SHA256_Init(&in.sha);
    NSString *result=nil;
    bool first=true;
    char *bytes=NULL;
    size_t cap=0;
    ssize_t n;
    while ((n=getline(&bytes,&cap,in.file))>0) @autoreleasepool {
        if (n>RecordLimit || bytes[n-1]!='\n') break;
        NSDictionary *record=decode([NSData dataWithBytesNoCopy:bytes length:n freeWhenDone:NO]);
        if (!dict(record)) break;
        if (first) {
            if (![record isEqual:header]) break;
            first=false;
        } else if (record[@"sha256"]) {
            NSString *sum=finishHash(&in);
            if ([sum isEqual:record[@"sha256"]] && fgetc(in.file)==EOF && feof(in.file) && !ferror(in.file))
                result=sum;
            break;
        } else if (record[@"row"]) {
            if (!valid(record)) break;
        } else if (record[@"root"]) {
            if (!token(record[@"rid"]) || !token(record[@"root"]) || roots[record[@"rid"]]) break;
            roots[record[@"rid"]]=record[@"root"];
        } else {
            NSDictionary *c=record[@"chain"];
            if (!dict(c) || !token(c[@"rid"]) || ![roots[c[@"rid"]] isEqual:c[@"rid"]] || chains[c[@"rid"]]) break;
            chains[c[@"rid"]]=c;
        }
        CC_SHA256_Update(&in.sha,bytes,(CC_LONG)n);
    }
    free(bytes);
    fclose(in.file);
    return result;
}

static NSString *location(NSDictionary *c,NSDictionary *item) {
    if (![item[@"kind"] isEqual:@"staged"]) return item[@"source"];
    return [c[@"destination"] stringByAppendingPathComponent:[item[@"source"] lastPathComponent]];
}

// The held directory and already returned members stay in place. Pin
// them separately from the items that still need an exclusive rename.
static bool witnessesIntact(NSDictionary *c) {
    if (!dict(c[@"witnesses"])) return false;
    for (NSString *path in c[@"witnesses"]) {
        struct stat st;
        if (!statPath(path,&st) || !matches(&st,c[@"witnesses"][path]) ||
            !(S_ISDIR(st.st_mode) || (S_ISREG(st.st_mode) && st.st_nlink==1))) return false;
    }
    return true;
}

static bool verifyItem(NSDictionary *item,NSString *path,bool sync) {
    struct stat st;
    return [digestWithLinks(path,sync,item[@"links"],NULL) isEqual:item[@"sha256"]] && ([item[@"kind"] isEqual:@"copy"] ||
        (statPath(path,&st) && matches(&st,item)));
}

static bool verify(NSDictionary *c) {
    if (!witnessesIntact(c)) return false;
    if (c[@"source"] && ![digest(c[@"destination"],false) isEqual:c[@"sha256"]]) return false;
    for (NSDictionary *move in c[@"tracked"])
        if (![digestWithLinks(move[@"destination"],false,move[@"links"],NULL) isEqual:move[@"sha256"]]) return false;
    for (NSString *path in c[@"evidence"])
        if (![digest(path,false) isEqual:c[@"evidence"][path]]) return false;
    for (NSDictionary *item in c[@"items"])
        if (!verifyItem(item,location(c,item),false)) return false;
    return true;
}

// Only recorded support-relative directories may move. A matching destination
// alone is a completed rename, including a crash before either parent sync.
static bool moveFolder(MMActor *a,int to,NSDictionary *record,bool move) {
    NSString *src=record[@"source"],*dst=record[@"destination"];
    NSString *parent=src.stringByDeletingLastPathComponent;
    NSArray *allowed=@[@"staged",@"returns",@"workforest/recovery"];
    if (![parent hasPrefix:[@(a->root) stringByAppendingString:@"/"]]) return false;
    NSString *base=[parent substringFromIndex:[@(a->root) length]+1];
    if (![allowed containsObject:base]) return false;
    int from=MMDir(a->supportFD,base.fileSystemRepresentation,a->dev);
    if (from<0) return false;
    const char *name=src.lastPathComponent.fileSystemRepresentation,*leaf=dst.lastPathComponent.fileSystemRepresentation;
    bool moved=MMAbsent(from,name);
    bool ok=moved!=MMAbsent(to,leaf) && [digestWithLinks(moved ? dst : src,false,record[@"links"],NULL) isEqual:record[@"sha256"]];
    if (ok && move) {
        if (!moved) ok=!MMStudioStop(a) && !renameatx_np(from,name,to,leaf,RENAME_EXCL);
        ok=ok && MMSyncDir(from) && MMSyncDir(to) && [digestWithLinks(dst,false,record[@"links"],NULL) isEqual:record[@"sha256"]];
        if (ok) MMCrash("post-move");
    }
    close(from);
    return ok;
}

static bool reconcile(MMActor *a,int archive,NSDictionary *c,bool move) {
    const char *rid=[c[@"rid"] UTF8String];
    bool nested=[c[@"tracked"] count]>0;
    int dir=-1;
    if (nested || !c[@"source"]) {
        dir=MMPrivateDir(a->returns,rid,true);
        if (dir<0) return false;
    }
    int to=nested ? dir : ([c[@"archive"] boolValue] ? archive : a->returns);
    bool ok=!c[@"source"] || moveFolder(a,to,c,move);
    for (NSDictionary *record in c[@"tracked"])
        ok=ok && moveFolder(a,dir,record,move);
    if (ok && move && [c[@"open"] boolValue]) {
        if (dir<0) dir=MMPrivateDir(a->returns,rid,false);
        ok=dir>=0 && MMAbsent(dir,".restored");
    }
    if (dir>=0) close(dir);
    return ok;
}

bool MMImportPlan(MMActor *a,char *uri,int archive,const char *database,const char *wal) {
    NSDictionary *header=@{@"database":@(database),@"wal":@(wal),@"host":@(a->host)};
    if (MMAbsent(a->dir,MMPlanName)) {
        if (!MMAbsent(a->dir,"legacy-undo.idx") || !MMAbsent(a->dir,"migrate-plan.json") ||
            !writePlan(a,uri,header)) return false;
        MMCrash("inventory");
    }
    NSMutableDictionary *chains=[NSMutableDictionary dictionary],*roots=[NSMutableDictionary dictionary];
    NSString *sum=readPlan(a->dir,header,roots,chains);
    if (!sum) return false;
    MMCrash("inventory-verified");
    NSDictionary *remaining=folders(a);
    if (!remaining) return false;
    for (NSString *rid in remaining) {
        NSString *expected=[@(a->root) stringByAppendingFormat:@"/%@/%@",remaining[rid],rid];
        if (![expected isEqual:chains[rid][@"source"]]) return false;
    }
    // One durable checkpoint binds the entire inventory. The index and
    // per-root manifests, not journal rotation, own the open returns.
    MMReceipt r={.mode="migration"};
    strcpy(r.rid,sum.UTF8String);
    strcpy(r.manifest,r.rid);
    strcpy(r.host,a->host);
    strlcpy(r.job,r.manifest,sizeof r.job);
    MMReceipt *prior=MMLatest(&a->journal,r.rid);
    if (prior) {
        if (strcmp(prior->mode,r.mode) || strcmp(prior->manifest,r.manifest) || strcmp(prior->host,r.host) ||
            prior->stage>MMDone) return false;
        r=*prior;
    }
    if (roots[sum] || (r.stage<MMDone && !MMJournalCheck(&a->journal,MMDone-r.stage)) ||
        MMStudioStop(a) || !points(a,archive,uri)) return false;
    if (!r.stage && !MMRecord(&a->journal,&r,MMPrepared,"prepared")) return false;
    for (NSString *rid in chains) @autoreleasepool {
        if (MMLatest(&a->journal,rid.UTF8String) || !witnessesIntact(chains[rid]) || !reconcile(a,archive,chains[rid],false)) return false;
    }
    if (r.stage==MMPrepared && !MMRecord(&a->journal,&r,MMIsolated,"isolated")) return false;
    if (r.stage==MMIsolated && !MMRecord(&a->journal,&r,MMCommitting,"committing")) return false;
    int manifests=MMPrivateDir(a->dir,"legacy-manifests",true);
    if (manifests<0) return false;
    NSMutableDictionary *hashes=[NSMutableDictionary dictionary];
    bool ok=true;
    for (NSString *rid in [chains.allKeys sortedArrayUsingSelector:@selector(compare:)]) @autoreleasepool {
        NSData *data=encode(chains[rid]);
        if (!data || !MMPublish(manifests,rid.UTF8String,data.bytes,data.length) ||
            !reconcile(a,archive,chains[rid],true)) { ok=false; break; }
        hashes[rid]=hash(data);
    }
    close(manifests);
    if (!ok) return false;
    NSDictionary *left=folders(a);
    if (!left || left.count) return false;
    for (NSString *rid in chains) @autoreleasepool {
        NSDictionary *c=chains[rid];
        if (!verify(c)) return false;
        for (NSDictionary *tree in c[@"trees"]) if (!git(a,tree,nil)) return false;
    }
    if (r.stage==MMCommitting && !MMRecord(&a->journal,&r,MMDone,"migrated")) return false;
    MMCrash("post-done");
    MMEntry *entries=calloc(roots.count+1,sizeof *entries);
    if (!entries) return false;
    size_t n=0;
    for (NSString *rid in roots) {
        NSString *root=roots[rid];
        MMEntry *e=entries+n++;
        strcpy(e->rid,rid.UTF8String);
        strcpy(e->root,root.UTF8String);
        strcpy(e->host,a->host);
        if (hashes[root]) strcpy(e->digest,[hashes[root] UTF8String]);
        e->open=[chains[root][@"open"] boolValue];
    }
    ok=MMSeal(a,entries,n);
    free(entries);
    return ok;
}

// Recovery copies can contain nested paths whose parents left with the
// original checkout. Preflight the nearest existing parent, then create
// missing directories only after approval and the restoring receipt.
static bool destination(MMActor *a,NSString *path,bool create) {
    if (!text(path) || ![path hasPrefix:[@(a->home) stringByAppendingString:@"/"]] ||
        [path.pathComponents containsObject:@"."] || [path.pathComponents containsObject:@".."]) return false;
    NSMutableArray *missing=[NSMutableArray array];
    NSString *candidate=path;
    char leaf[NAME_MAX+1];
    int fd;
    while ((fd=MMRemovalWallWhyNot(a,candidate.fileSystemRepresentation,leaf))<0) {
        [missing addObject:candidate];
        candidate=candidate.stringByDeletingLastPathComponent;
        if (candidate.length<=strlen(a->home) || missing.count>64) return false;
    }
    bool ok=MMAbsent(fd,leaf);
    while (ok && create && missing.count) {
        ok=!MMStudioStop(a) && !mkdirat(fd,leaf,0700) && MMSyncDir(fd);
        close(fd);
        if (!ok) return false;
        candidate=missing.lastObject;
        [missing removeLastObject];
        fd=MMRemovalWallWhyNot(a,candidate.fileSystemRepresentation,leaf);
        if (fd<0) return false;
        ok=MMAbsent(fd,leaf);
    }
    close(fd);
    return ok;
}

static bool restoreItem(MMActor *a,NSDictionary *c,NSDictionary *item) {
    NSString *source=location(c,item),*target=item[@"destination"];
    char leaf[NAME_MAX+1];
    bool copy=[item[@"kind"] isEqual:@"copy"];
    if (!destination(a,target,true)) return false;
    int dest=MMRemovalWallWhyNot(a,target.fileSystemRepresentation,leaf);
    if (dest<0) return false;
    int from=MMStartupDir(source.stringByDeletingLastPathComponent.fileSystemRepresentation);
    const char *name=source.lastPathComponent.fileSystemRepresentation;
    struct stat st;
    NSDictionary *holder=c[@"witnesses"][source.stringByDeletingLastPathComponent];
    bool ok=from>=0 && MMAbsent(dest,leaf) && [digestWithLinks(source,false,item[@"links"],NULL) isEqual:item[@"sha256"]] &&
        !MMStudioStop(a) && (!holder || (!fstat(from,&st) && matches(&st,holder))) &&
        (copy || (!fstatat(from,name,&st,AT_SYMLINK_NOFOLLOW) && matches(&st,item))) &&
        (copy ? !clonefileat(from,name,dest,leaf,CLONE_NOFOLLOW|CLONE_ACL) :
            !renameatx_np(from,name,dest,leaf,RENAME_EXCL)) && MMSyncDir(from) && MMSyncDir(dest) &&
        verifyItem(item,target,true);
    if (from>=0) close(from);
    close(dest);
    return ok;
}

static NSDictionary *manifest(MMActor *a,MMReceipt *r) {
    int manifests=MMPrivateDir(a->dir,"legacy-manifests",false);
    if (manifests<0) return nil;
    NSData *data=readData(manifests,r->rid);
    close(manifests);
    if (![hash(data) isEqual:@(r->manifest)]) return nil;
    NSDictionary *c=decode(data);
    return dict(c) && [c[@"rid"] isEqual:@(r->rid)] ? c : nil;
}

// Reconcile an interrupted owner-approved file restore without moving
// another item. A mixed outcome or Git operation requires manual review.
bool MMLegacyInterrupted(MMActor *a,MMReceipt *r) {
    NSDictionary *c=manifest(a,r);
    if (!c || [c[@"trees"] count] || ![c[@"items"] count]) return false;
    bool held=verify(c),back=witnessesIntact(c);
    for (NSDictionary *item in c[@"items"]) {
        NSString *src=location(c,item),*dst=item[@"destination"];
        held=held && destination(a,dst,false);
        back=back && verifyItem(item,dst,false);
        if (back && ![item[@"kind"] isEqual:@"copy"]) {
            int fd=MMStartupDir(src.stringByDeletingLastPathComponent.fileSystemRepresentation);
            back=fd>=0 && MMAbsent(fd,src.lastPathComponent.fileSystemRepresentation);
            if (fd>=0) close(fd);
        }
    }
    int dir=MMPrivateDir(a->returns,r->rid,false);
    if (dir<0) return false;
    bool ok=false;
    if (held && !back && MMAbsent(dir,".restored")) {
        r->canRestore=true;
        strcpy(r->mode,"migration");
        ok=MMRecord(&a->journal,r,MMDone,"migrated");
    } else if (back && !held) {
        ok=MMPublish(dir,".restored",r->manifest,64) && MMRecord(&a->journal,r,MMRestored,"restored");
    }
    close(dir);
    return ok;
}

bool MMLegacyRestore(MMActor *a,MMReceipt *r) {
    if (!MMLegacyLookup(a,r)) return false;
    NSDictionary *c=manifest(a,r);
    if (!c || !verify(c) || (![c[@"items"] count] && ![c[@"trees"] count])) return false;
    NSMutableSet *targets=[NSMutableSet set];
    for (NSDictionary *tree in c[@"trees"]) {
        if (!git(a,tree,nil)) return false;
        NSString *path=tree[@"worktree"];
        char leaf[NAME_MAX+1];
        int parent=MMRemovalWallWhyNot(a,path.fileSystemRepresentation,leaf);
        if (parent<0) return false;
        bool free=MMAbsent(parent,leaf);
        close(parent);
        if (!free || [targets containsObject:path]) return false;
        [targets addObject:path];
    }
    for (NSDictionary *item in c[@"items"]) {
        NSString *path=item[@"destination"];
        if ([targets containsObject:path]) return false;
        [targets addObject:path];
        if ([item[@"kind"] isEqual:@"copy"]) {
            if (!destination(a,path,false)) return false;
            continue;
        }
        char leaf[NAME_MAX+1];
        int parent=MMRemovalWallWhyNot(a,path.fileSystemRepresentation,leaf);
        if (parent<0) {
            bool checkout=false;
            for (NSDictionary *tree in c[@"trees"])
                checkout|=[path hasPrefix:[tree[@"worktree"] stringByAppendingString:@"/"]];
            if (!checkout) return false;
        } else {
            bool free=MMAbsent(parent,leaf);
            close(parent);
            if (!free) return false;
        }
    }
    int dir=MMPrivateDir(a->returns,r->rid,false);
    if (dir<0) return false;
    r->canRestore=false;
    strcpy(r->mode,"undo");
    bool ok=MMAbsent(dir,".restored") && MMRecord(&a->journal,r,MMRestoring,"restoring");
    for (NSDictionary *tree in c[@"trees"]) ok=ok && git(a,tree,c[@"items"]);
    for (NSDictionary *item in c[@"items"]) {
        if (![item[@"kind"] isEqual:@"tracked"]) ok=ok && restoreItem(a,c,item);
    }
    for (NSDictionary *item in c[@"items"])
        ok=ok && verifyItem(item,item[@"destination"],false);
    if (ok) MMCrash("undo-moved");
    ok=ok && MMPublish(dir,".restored",r->manifest,64) && MMRecord(&a->journal,r,MMRestored,"restored");
    if (!ok && r->stage==MMRestoring) a->journal.blocked=true;
    close(dir);
    return ok;
}
#endif
