#ifdef MM_ACTOR_BUILD
#import <Foundation/Foundation.h>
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

static NSData *readData(int dir,const char *name) {
    struct stat st;
    if (fstatat(dir,name,&st,AT_SYMLINK_NOFOLLOW) || !S_ISREG(st.st_mode) ||
        st.st_size<0 || st.st_size>256*1024*1024) return nil;
    char *bytes=malloc(st.st_size+1);
    if (!bytes || !MMRead(dir,name,bytes,st.st_size+1)) { free(bytes); return nil; }
    return [NSData dataWithBytesNoCopy:bytes length:st.st_size freeWhenDone:YES];
}

static id decode(NSData *data) {
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}

static NSArray *query(char *uri,char *sql) {
    size_t cap=256*1024*1024;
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
        if ([series isEqual:@"core.disk.free"] || [series isEqual:@"core.memory.used"]) {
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
        NSNumber *mem=hours[key][@"core.memory.used"],*disk=hours[key][@"core.disk.free"];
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

static NSString *digest(NSString *path,bool sync) {
    if (!text(path)) return nil;
    int parent=MMStartupDir(path.stringByDeletingLastPathComponent.fileSystemRepresentation);
    if (parent<0) return nil;
    char hex[65];
    bool ok=MMDigest(parent,path.lastPathComponent.fileSystemRepresentation,hex,NULL,NULL,sync);
    close(parent);
    return ok ? @(hex) : nil;
}

static bool identity(MMActor *a,int dir,NSString *name,NSDictionary *item) {
    struct stat st;
    return number(item[@"ino"]) && (item[@"vol"] ? [item[@"vol"] isEqual:@(a->volume)] : number(item[@"dev"])) &&
        !fstatat(dir,name.fileSystemRepresentation,&st,AT_SYMLINK_NOFOLLOW) && st.st_dev==a->dev &&
        st.st_uid==getuid() && st.st_ino==[item[@"ino"] unsignedLongLongValue] &&
        (S_ISDIR(st.st_mode) || (S_ISREG(st.st_mode) && st.st_nlink==1));
}

static bool same(NSDictionary *w,NSDictionary *item) {
    return dict(w) && [w[@"ino"] isEqual:item[@"ino"]] && [w[@"from"] isEqual:item[@"from"]] &&
        ((!w[@"vol"] && !item[@"vol"]) || [w[@"vol"] isEqual:item[@"vol"]]);
}

static bool validDestination(MMActor *a,NSString *path) {
    if (!text(path)) return false;
    char leaf[NAME_MAX+1];
    int dest=MMRemovalWallWhyNot(a,path.fileSystemRepresentation,leaf);
    if (dest<0) return false;
    close(dest);
    return true;
}

// The database and independent list must agree. The sealed manifest also
// pins each source's digest, including the list that witnessed the move.
static bool addItem(MMActor *a,NSMutableArray *items,NSString *source,NSString *target,
                    NSDictionary *entry,NSString *kind) {
    if (!validDestination(a,target)) return false;
    NSString *sha=digest(source,true);
    if (!sha) return false;
    if (entry) {
        int dir=MMStartupDir(source.stringByDeletingLastPathComponent.fileSystemRepresentation);
        if (dir<0) return false;
        bool ok=identity(a,dir,source.lastPathComponent,entry);
        close(dir);
        if (!ok) return false;
    }
    [items addObject:@{@"source":source,@"destination":target,@"sha256":sha,@"kind":kind}];
    return true;
}

static bool trash(MMActor *a,NSDictionary *body,NSMutableArray *items,NSMutableDictionary *evidence) {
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
        bool found=false;
        for (NSDictionary *w in list[@"items"]) {
            if (!dict(w) || !text(w[@"from"]) || !number(w[@"ino"])) return false;
            if (same(w,e) && [w[@"to"] isEqual:e[@"to"]]) found=true;
        }
        if (!found) return false;
        if (e!=held) {
            if (!addItem(a,items,e[@"to"],e[@"from"],e,@"trash")) return false;
            continue;
        }
        int fd=MMDir(a->homeFD,".Trash",a->dev);
        if (fd<0) return false;
        bool ok=identity(a,fd,[e[@"to"] lastPathComponent],e);
        close(fd);
        if (!ok) return false;
        for (NSDictionary *member in held[@"members"]) {
            if (!dict(member) || !text(member[@"name"]) || !number(member[@"ino"])) return false;
            NSString *name=member[@"name"];
            if ([name containsString:@"/"] || [name isEqual:@"."] || [name isEqual:@".."]) return false;
            NSMutableDictionary *idn=[member mutableCopy];
            idn[@"vol"]=held[@"memberVol"];
            idn[@"dev"]=held[@"memberDev"];
            if (!addItem(a,items,[e[@"to"] stringByAppendingPathComponent:name],
                [[e[@"from"] stringByDeletingLastPathComponent] stringByAppendingPathComponent:name],idn,@"trash")) return false;
        }
    }
    return true;
}

static bool git(MMActor *a,NSDictionary *b,bool restore) {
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
    if (ok && restore) ok=!MMStudioStop(a) && run(@[@"worktree",@"add",@"--detach",tree,head]);
    free(probe);
    return ok;
}

static bool expert(MMActor *a,NSDictionary *body,NSMutableArray *items,NSMutableDictionary *evidence,
                   NSMutableArray *trees) {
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
    } else if ([body[@"state"] isEqual:@"done"]) b=p[@"worktree"];
    if (b) {
        if (!git(a,b,false)) return false;
        [trees addObject:b];
    }
    if (!copy) return true;
    NSString *folder=[base stringByAppendingFormat:@"/recovery/%@",rid];
    if (![folder isEqual:copy[@"dir"]] || !text(copy[@"root"]) || !array(copy[@"saved"])) return false;
    NSString *sha=digest(folder,true);
    if (!sha) return false;
    evidence[folder]=sha;
    for (NSString *rel in copy[@"saved"]) {
        if (!text(rel) || [rel hasPrefix:@"/"] || [rel.pathComponents containsObject:@".."] ||
            [rel.pathComponents containsObject:@"."]) return false;
        NSString *src=[folder stringByAppendingPathComponent:rel],*dst=[copy[@"root"] stringByAppendingPathComponent:rel];
        NSString *sum=digest(src,true);
        if (!sum || ![dst hasPrefix:[@(a->home) stringByAppendingString:@"/"]]) return false;
        [items addObject:@{@"kind":@"copy",@"source":src,@"destination":dst,@"sha256":sum}];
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
    if (parts || held || [p[@"trashed"] count] || [p[@"staged"] count] || p[@"bundle"] || p[@"recovery"]) return true;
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
    for (NSString *key in @[@"staged",@"trashed"])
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
                   NSMutableArray *items,bool closed) {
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
        if (!closed && !addItem(a,items,[source stringByAppendingPathComponent:name],w[@"from"],w,@"staged")) {
            ok=false; break;
        }
    }
    close(fd);
    return ok;
}

static NSDictionary *inventory(MMActor *a,char *uri,NSString *database,NSString *wal) {
    NSArray *rows=query(uri,"SELECT json_group_array(json_object('row',row,'rid',rid,'expert',expert,'subject',subject,'state',state,"
        "'at',at,'body',json(body))) FROM (SELECT * FROM rows WHERE tbl='undo' ORDER BY row)");
    NSDictionary *paths=folders(a);
    if (!rows || !paths) return nil;
    NSMutableDictionary *latest=[NSMutableDictionary dictionary],*roots=[NSMutableDictionary dictionary];
    NSMutableDictionary *families=[NSMutableDictionary dictionary],*chains=[NSMutableDictionary dictionary];
    NSMutableSet *parents=[NSMutableSet set];
    for (NSDictionary *row in rows) {
        if (!valid(row)) return nil;
        latest[row[@"rid"]]=row[@"body"];
    }
    for (NSString *rid in latest) {
        NSString *root=rid;
        NSUInteger depth=0;
        while (latest[root][@"parentRid"]) {
            root=latest[root][@"parentRid"];
            if (++depth>128 || !latest[root]) return nil;
            [parents addObject:root];
        }
        roots[rid]=root;
        if (!families[root]) families[root]=[NSMutableDictionary dictionary];
        families[root][rid]=latest[rid];
    }
    for (NSString *rid in paths) if (![rid isEqual:roots[rid]]) return nil;
    for (NSString *root in families) @autoreleasepool {
        NSDictionary *members=families[root],*body=latest[root];
        NSMutableArray *items=[NSMutableArray array],*trees=[NSMutableArray array];
        NSMutableDictionary *evidence=[NSMutableDictionary dictionary];
        bool open=false,needsFolder=false;
        for (NSString *rid in [members.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSDictionary *part=members[rid],*payload=part[@"payload"];
            bool can=recoverable(part,[parents containsObject:rid]);
            if ([part[@"state"] isEqual:@"pending"] && !can && !paths[root]) return nil;
            if (!can) continue;
            open=true;
            needsFolder|=[payload[@"staged"] count]>0;
            if (!trash(a,part,items,evidence) || !expert(a,part,items,evidence,trees)) return nil;
        }
        if (needsFolder && !paths[root]) return nil;
        if (!open && !paths[root]) continue;
        bool closed=!open && [body[@"state"] isEqual:@"restored"];
        NSMutableDictionary *chain=[@{@"rid":root,@"members":members,@"items":items,
            @"trees":trees,@"evidence":evidence} mutableCopy];
        if (paths[root]) {
            NSString *source=[@(a->root) stringByAppendingFormat:@"/%@/%@",paths[root],root];
            if (!staged(a,root,source,members,items,closed)) return nil;
            NSString *sha=digest(source,true);
            if (!sha) return nil;
            bool archive=closed && [body[@"at"] doubleValue]+30*86400<time(NULL);
            NSString *dest=[@(a->root) stringByAppendingFormat:@"/v2/%@/%@",archive ? @"archive" : @"returns",root];
            chain[@"source"]=source;
            chain[@"destination"]=dest;
            chain[@"sha256"]=sha;
            chain[@"archive"]=@(archive);
            if (!closed) open=true;
        }
        chain[@"open"]=@(open);
        chains[root]=chain;
    }
    return @{@"database":database,@"wal":wal,@"host":@(a->host),@"rows":rows,@"roots":roots,@"chains":chains};
}

static NSString *location(NSDictionary *c,NSDictionary *item) {
    if (![item[@"kind"] isEqual:@"staged"]) return item[@"source"];
    return [c[@"destination"] stringByAppendingPathComponent:[item[@"source"] lastPathComponent]];
}

static bool verify(NSDictionary *c) {
    if (c[@"source"] && ![digest(c[@"destination"],false) isEqual:c[@"sha256"]]) return false;
    for (NSString *path in c[@"evidence"])
        if (![digest(path,false) isEqual:c[@"evidence"][path]]) return false;
    for (NSDictionary *item in c[@"items"])
        if (![digest(location(c,item),false) isEqual:item[@"sha256"]]) return false;
    return true;
}

// Only recorded support-relative directories may move. A matching destination
// alone is a completed rename, including a crash before either parent sync.
static bool moveFolder(MMActor *a,int archive,NSDictionary *c,bool move) {
    if (!c[@"source"]) return true;
    NSString *base=[[c[@"source"] stringByDeletingLastPathComponent] lastPathComponent];
    if (![@[@"staged",@"returns"] containsObject:base]) return false;
    int from=MMDir(a->supportFD,base.UTF8String,a->dev);
    if (from<0) return false;
    int to=[c[@"archive"] boolValue] ? archive : a->returns;
    const char *rid=[c[@"rid"] UTF8String];
    bool moved=MMAbsent(from,rid);
    bool ok=moved!=MMAbsent(to,rid) && [digest(c[moved ? @"destination" : @"source"],false) isEqual:c[@"sha256"]];
    if (ok && move) {
        if (!moved) ok=!MMStudioStop(a) && !renameatx_np(from,rid,to,rid,RENAME_EXCL);
        ok=ok && MMSyncDir(from) && MMSyncDir(to) && verify(c);
        if (ok) MMCrash("post-move");
    }
    close(from);
    return ok;
}

static bool reconcile(MMActor *a,int archive,int manifests,NSDictionary *c,NSData *data) {
    const char *rid=[c[@"rid"] UTF8String];
    bool open=[c[@"open"] boolValue];
    MMReceipt r={.mode="migration"};
    strcpy(r.host,a->host);
    strcpy(r.rid,rid);
    MMHash(data.bytes,data.length,r.manifest);
    strlcpy(r.job,r.manifest,sizeof r.job);
    MMReceipt *prior=MMLatest(&a->journal,rid);
    if (prior) {
        if (strcmp(prior->mode,r.mode) || strcmp(prior->host,r.host) || strcmp(prior->manifest,r.manifest))
            return false;
        r=*prior;
    }
    if (!MMPublish(manifests,rid,data.bytes,data.length)) return false;
    if (!r.stage && !MMRecord(&a->journal,&r,MMPrepared,"prepared")) return false;
    if (r.stage==MMPrepared && !MMRecord(&a->journal,&r,MMIsolated,"isolated")) return false;
    if (r.stage==MMIsolated && !MMRecord(&a->journal,&r,MMCommitting,"committing")) return false;
    if (r.stage!=MMCommitting && r.stage!=MMDone) return false;
    if (!c[@"source"]) {
        int dir=MMPrivateDir(a->returns,rid,true);
        if (dir<0) return false;
        close(dir);
    }
    if (!moveFolder(a,archive,c,true) || !verify(c)) return false;
    if (open) {
        int dir=MMPrivateDir(a->returns,rid,false);
        if (dir<0) return false;
        bool unused=MMAbsent(dir,".restored");
        close(dir);
        if (!unused) return false;
    }
    if (r.stage==MMDone) return r.canRestore==open;
    r.canRestore=open;
    if (!MMRecord(&a->journal,&r,MMDone,open ? "migrated" : "archived")) return false;
    MMCrash("post-done");
    return true;
}

bool MMImportPlan(MMActor *a,char *uri,int archive,const char *database,const char *wal) {
    const char *name="migrate-plan.json";
    NSDictionary *plan;
    if (MMAbsent(a->dir,name)) {
        if (!MMAbsent(a->dir,"legacy-undo.idx")) return false;
        plan=inventory(a,uri,@(database),@(wal));
        if (!plan) return false;
        NSData *data=encode(plan);
        if (!data || !MMPublish(a->dir,"migrate-plan.sha256",hash(data).UTF8String,64) ||
            !MMPublish(a->dir,name,data.bytes,data.length)) return false;
        MMCrash("inventory");
    } else {
        NSData *data=readData(a->dir,name);
        char expected[66];
        if (!MMRead(a->dir,"migrate-plan.sha256",expected,sizeof expected) ||
            ![hash(data) isEqual:@(expected)]) return false;
        plan=decode(data);
        if (!dict(plan) || ![plan[@"database"] isEqual:@(database)] || ![plan[@"wal"] isEqual:@(wal)] ||
            ![plan[@"host"] isEqual:@(a->host)]) return false;
    }
    NSDictionary *chains=plan[@"chains"],*roots=plan[@"roots"];
    if (!dict(chains) || !dict(roots)) return false;
    NSDictionary *remaining=folders(a);
    if (!remaining) return false;
    for (NSString *rid in remaining) {
        NSString *expected=[@(a->root) stringByAppendingFormat:@"/%@/%@",remaining[rid],rid];
        if (![expected isEqual:chains[rid][@"source"]]) return false;
    }
    unsigned needed=0;
    for (NSString *rid in chains) {
        MMReceipt *r=MMLatest(&a->journal,rid.UTF8String);
        if (!r) needed+=4;
        else if (r->stage<MMDone) needed+=MMDone-r->stage;
        if (!moveFolder(a,archive,chains[rid],false)) return false;
    }
    if ((needed && !MMJournalCheck(&a->journal,needed)) || MMStudioStop(a) || !points(a,archive,uri)) return false;
    int manifests=MMPrivateDir(a->dir,"legacy-manifests",true);
    if (manifests<0) return false;
    NSMutableDictionary *hashes=[NSMutableDictionary dictionary];
    bool ok=true;
    for (NSString *rid in [chains.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSData *data=encode(chains[rid]);
        if (!data || !reconcile(a,archive,manifests,chains[rid],data)) { ok=false; break; }
        hashes[rid]=hash(data);
    }
    close(manifests);
    if (!ok) return false;
    NSDictionary *left=folders(a);
    if (!left || left.count) return false;
    for (NSString *rid in chains) {
        NSDictionary *c=chains[rid];
        if (!verify(c)) return false;
        for (NSDictionary *tree in c[@"trees"]) if (!git(a,tree,false)) return false;
    }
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
    if (copy && !destination(a,target,true)) return false;
    int dest=MMRemovalWallWhyNot(a,target.fileSystemRepresentation,leaf);
    if (dest<0) return false;
    int from=MMStartupDir(source.stringByDeletingLastPathComponent.fileSystemRepresentation);
    const char *name=source.lastPathComponent.fileSystemRepresentation;
    bool ok=from>=0 && MMAbsent(dest,leaf) && [digest(source,false) isEqual:item[@"sha256"]] &&
        !MMStudioStop(a) && (copy ? !clonefileat(from,name,dest,leaf,CLONE_NOFOLLOW|CLONE_ACL) :
            !renameatx_np(from,name,dest,leaf,RENAME_EXCL)) && MMSyncDir(from) && MMSyncDir(dest) &&
        [digest(target,true) isEqual:item[@"sha256"]];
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
    bool held=verify(c),back=true;
    for (NSDictionary *item in c[@"items"]) {
        NSString *src=location(c,item),*dst=item[@"destination"];
        held=held && destination(a,dst,false);
        back=back && [digest(dst,false) isEqual:item[@"sha256"]];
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
        if (!git(a,tree,false)) return false;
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
    for (NSDictionary *tree in c[@"trees"]) ok=ok && git(a,tree,true);
    for (NSDictionary *item in c[@"items"]) ok=ok && restoreItem(a,c,item);
    if (ok) MMCrash("undo-moved");
    ok=ok && MMPublish(dir,".restored",r->manifest,64) && MMRecord(&a->journal,r,MMRestored,"restored");
    if (!ok && r->stage==MMRestoring) a->journal.blocked=true;
    close(dir);
    return ok;
}
#endif
