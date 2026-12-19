#include "MMActor.h"
#include <sys/clonefile.h>
#include <dirent.h>

// Recursive clonefile creates children after their directory. Reapply
// directory times bottom-up before comparing the two independent digests.
static bool timesForCopy(int src,int dst) {
    struct stat st;
    if (fstat(src,&st)) return false;
    DIR *list=fdopendir(dup(src));
    if (!list) return false;
    bool ok=true;
    while (ok) {
        errno=0;
        struct dirent *e=readdir(list);
        if (!e) { ok=!errno; break; }
        const char *name=e->d_name;
        if (!strcmp(name,".") || !strcmp(name,"..")) continue;
        struct stat child;
        if (fstatat(src,name,&child,AT_SYMLINK_NOFOLLOW)) { ok=false; break; }
        if (!S_ISDIR(child.st_mode)) continue;
        int a=MMDir(src,name,st.st_dev),b=MMDir(dst,name,st.st_dev);
        ok=a>=0 && b>=0 && timesForCopy(a,b);
        if (a>=0) close(a);
        if (b>=0) close(b);
    }
    closedir(list);
    struct timespec times[]={st.st_atimespec,st.st_mtimespec};
    return ok && !futimens(dst,times);
}

static bool cloneTree(int parent,const char *leaf,int dir,const char *name,dev_t dev) {
    if (clonefileat(parent,leaf,dir,name,CLONE_NOFOLLOW|CLONE_ACL)) return false;
    int a=MMDir(parent,leaf,dev),b=MMDir(dir,name,dev);
    bool ok=a>=0 && b>=0 && timesForCopy(a,b);
    if (a>=0) close(a);
    if (b>=0) close(b);
    return ok;
}

static bool git(MMProbe *p,const MMTarget *t,char *verb,char *op,char *arg,char *extra,char *out,size_t size) {
    if (!MMGitIdentity(p)) return false;
    char *args[]={p->git,"--no-optional-locks","-c","core.fsmonitor=false","-c","core.untrackedCache=false",
        "-c","gc.auto=0","-c","core.hooksPath=/dev/null","-c","protocol.allow=never","--no-replace-objects",
        "--git-dir",(char *)t->common,verb,op,arg,extra,NULL};
    return MMRun(args,out,size)>=0;
}

static bool matches(int dir,const char *leaf,const MMManifest *m,bool original,bool sync) {
    struct stat st;
    uint64_t files,bytes;
    char digest[65];
    return !fstatat(dir,leaf,&st,AT_SYMLINK_NOFOLLOW) && (uint32_t)st.st_dev==m->dev &&
        (!original || st.st_ino==m->ino) && MMDigest(dir,leaf,digest,&files,&bytes,sync) &&
        !strcmp(digest,m->digest) && bytes==m->bytes && files==m->files;
}

static bool verifyTree(int dir,const MMManifest *m) {
    char hash[65];
    return matches(dir,"tree",m,false,true) && MMDigest(dir,"admin",hash,NULL,NULL,true) &&
        !strcmp(hash,m->gitDigest) && MMDigest(dir,"commits.bundle",hash,NULL,NULL,true) &&
        !strcmp(hash,m->bundle) && MMSyncDir(dir);
}

static bool secure(MMActor *a,MMProbe *p,const MMTarget *t,int parent,const char *leaf,int dir,MMManifest *m) {
    char name[NAME_MAX+1],bundle[PATH_MAX],out[4096];
    int gitParent=MMRemovalWallWhyNot(a,t->admin,name);
    if (gitParent<0) return false;
    struct stat st;
    bool ok=!fstat(gitParent,&st);
    if (ok) m->adminParent=st.st_ino;
    strcpy(m->admin,t->admin);
    ok=ok && MMDigest(gitParent,name,m->gitDigest,NULL,NULL,false) &&
        cloneTree(parent,leaf,dir,"tree",a->dev) &&
        cloneTree(gitParent,name,dir,"admin",a->dev);
    close(gitParent);
#ifdef MM_TEST_MODE
    if (!MMAbsent(a->dir,"interrupt-copy")) return false;
#endif
    if (!ok || snprintf(bundle,sizeof bundle,"%s/v2/returns/%s/commits.bundle",a->root,m->rid)>=PATH_MAX)
        return false;
    int admin=MMDir(dir,"admin",a->dev);
    if (admin<0) return false;
    ok=MMRead(admin,"HEAD",out,sizeof out) && !strncmp(out,"ref: refs/heads/",16);
    close(admin);
    if (!ok) return false;
    out[strcspn(out,"\n")]=0;
    if (strlcpy(m->branch,out+5,sizeof m->branch)>=sizeof m->branch ||
        !git(p,t,"rev-parse","--verify",m->branch,NULL,out,sizeof out)) return false;
    out[strcspn(out,"\n")]=0;
    if (strlen(out)!=40) return false;
    strcpy(m->head,out);
    return git(p,t,"bundle","create",bundle,m->branch,out,sizeof out) &&
        git(p,t,"bundle","verify",bundle,NULL,out,sizeof out) &&
        MMDigest(dir,"commits.bundle",m->bundle,NULL,NULL,true) && verifyTree(dir,m);
}

static bool MMRemovalTrashListWhyNot(MMActor *a,int dir,const MMManifest *m,int *from,const char **name) {
    MMManifest list;
    int fd=MMOpenFile(dir,"trash-list",O_RDONLY);
    if (fd<0) return true;
    bool ok=read(fd,&list,sizeof list)==sizeof list;
    close(fd);
    MMManifest check=*m;
    memset(check.source,0,sizeof check.source);
    if (!ok || memcmp(&list,&check,sizeof list)) return true;
    char trash[PATH_MAX];
    int n=snprintf(trash,sizeof trash,"%s/.Trash/",a->home);
    if (n>=PATH_MAX || strncmp(trash,m->source,n) || !m->source[n] || strchr(m->source+n,'/')) return true;
    *name=m->source+n;
    *from=MMDir(a->homeFD,".Trash",a->dev);
    return *from<0 || !matches(*from,*name,m,true,false);
}

bool MMReadManifest(MMActor *a,const MMReceipt *r,MMManifest *m) {
    int dir=MMPrivateDir(a->returns,r->rid,false);
    if (dir<0) return false;
    int fd=MMOpenFile(dir,"manifest",O_RDONLY);
    if (fd<0 && (r->stage==MMIsolated || r->stage==MMCommitting) && MMAbsent(dir,"manifest"))
        fd=MMOpenFile(dir,"trash-list",O_RDONLY);
    close(dir);
    if (fd<0) return false;
    struct stat st;
    bool ok=!fstat(fd,&st) && st.st_size==sizeof *m && read(fd,m,sizeof *m)==sizeof *m;
    close(fd);
    if (!ok) return false;
    char hash[65];
    MMHash(m,sizeof *m,hash);
    if (r->stage==MMCommitting && m->kind=='T' && *m->source) {
        // The committing receipt covers the pre-move list. Verify the
        // resulting Trash name independently before publishing its new hash.
        MMManifest prior=*m;
        memset(prior.source,0,sizeof prior.source);
        MMHash(&prior,sizeof prior,hash);
    }
    return !strcmp(hash,r->manifest) && !memcmp(r->rid,m->rid,sizeof m->rid) &&
        !m->host[32] && !m->path[PATH_MAX-1] && !m->source[PATH_MAX-1] && !m->admin[PATH_MAX-1] &&
        !m->digest[64] && !m->bundle[64] && !m->gitDigest[64] &&
        !strcmp(a->host,m->host) && (m->dev==(uint32_t)a->dev ||
        r->stage==MMPrepared || r->stage==MMIsolated);
}

static bool ready(MMActor *a,const MMTarget *t,MMActFacts *facts,int parent,const char *leaf,
                  MMManifest *m,uint64_t expires) {
    MMEndFacts(facts);
    const MMRow *row=&t->row;
    bool occupied=false;
    return !MMMustKeep(a,t,facts) && matches(parent,leaf,m,true,false) &&
        MMActivity(a->home,&row,1,&occupied) && !occupied &&
        MMNow()<expires && !MMStudioStop(a) && MMUnchanged(facts);
}

static void completedTree(MMActor *a,const MMTarget *t,const MMGitProof *proof) {
    if (*t->row.rid || a->removedCount>=64) return;
    MMRemovedRegistration *entry=a->removed+a->removedCount++;
    entry->common=t->common;
    entry->registration=strrchr(t->admin,'/')+1;
    strcpy(entry->before,proof->metadata);
    strcpy(entry->after,proof->afterRemoval);
}

bool MMRunAction(MMActor *a,const MMTarget *t,MMReceipt *r,uint64_t expires) {
    char leaf[NAME_MAX+1],out[4096];
    int parent=MMRemovalWallWhyNot(a,t->path,leaf);
    if (parent<0) return false;
    MMManifest m={.dev=t->row.dev,.ino=t->row.ino,.kind=*t->row.rid ? 'T' : 'W'};
    strcpy(m.rid,r->rid);
    strcpy(m.path,t->path);
    strcpy(m.host,a->host);
    MMActFacts *f=calloc(1,sizeof *f);
    struct stat st;
    int dir=-1;
    bool changed=false,ok=false;
    if (!f || MMMustKeep(a,t,f) || fstat(parent,&st)) {
        const char *why=f && f->probe.reply.count ? f->probe.reply.rows[0].reason : "kept";
        if (!strcmp(why,"verified")) why="identity_changed";
        char refusal[48];
        strlcpy(refusal,why,sizeof refusal);
        if (f) { MMEndFacts(f); free(f); }
        close(parent);
        MMRecord(&a->journal,r,MMFailed,refusal);
        return false;
    }
    if (!strcmp(r->mode,"permanent")) {
        ok=MMRemovalApply(a,t,r,expires,f,parent,leaf);
        if (ok) completedTree(a,t,&f->probe.proof);
        MMEndFacts(f);
        free(f);
        close(parent);
        return ok;
    }
    m.parent=st.st_ino;
    if (!MMDigest(parent,leaf,m.digest,&m.files,&m.bytes,false) || !matches(parent,leaf,&m,true,false)) goto finish;
    // Moving to Trash does not free the payload. Use the same filesystem
    // measurement as permanent receipts, never the logical payload size.
    if (!MMFreeBytes(parent,&r->beforeBytes)) goto finish;
    r->afterBytes=UINT64_MAX;
    if (!MMRecord(&a->journal,r,MMPrepared,"prepared") || !MMAbsent(a->returns,r->rid)) goto finish;
    dir=MMPrivateDir(a->returns,r->rid,true);
    if (dir<0) goto finish;
    if (m.kind=='W') {
        if (!secure(a,&f->probe,t,parent,leaf,dir,&m) || !MMWriteNew(dir,"manifest",&m,sizeof m)) goto finish;
    } else if (!MMWriteNew(dir,"trash-list",&m,sizeof m)) goto finish;
    MMHash(&m,sizeof m,r->manifest);
    if (!MMRecord(&a->journal,r,MMIsolated,"isolated") || !ready(a,t,f,parent,leaf,&m,expires) ||
        !MMRecord(&a->journal,r,MMCommitting,"committing") || !MMUnchanged(f) ||
        MMStudioStop(a) || MMNow()>=expires || t->row.expires<=(uint64_t)time(NULL) ||
        fstatat(parent,leaf,&st,AT_SYMLINK_NOFOLLOW) || st.st_ino!=m.ino ||
        (uint32_t)st.st_dev!=m.dev) goto finish;
    changed=true;
    if (m.kind=='W') {
        // Pin both directories before Git changes the registration.
        int common=MMStartupDir(t->common);
        int registrations=MMDir(common,"worktrees",a->dev);
        bool removed=registrations>=0 && !fstat(registrations,&st) && st.st_ino==m.adminParent &&
            git(&f->probe,t,"worktree","remove","--",m.path,out,sizeof out) &&
            MMSyncDir(registrations) && MMSyncDir(common) && verifyTree(dir,&m);
        if (registrations>=0) close(registrations);
        if (common>=0) close(common);
        if (!removed) goto finish;
    } else {
        if (!MMTrash(a,m.path,m.source)) goto finish;
        MMCrash("trash-renamed");
        int from=-1;
        const char *name=NULL;
        bool verified=!MMRemovalTrashListWhyNot(a,dir,&m,&from,&name) && MMSyncDir(from);
        if (from>=0) close(from);
        if (!verified || !MMWriteNew(dir,"manifest",&m,sizeof m)) goto finish;
        MMHash(&m,sizeof m,r->manifest);
    }
    ok=MMAbsent(parent,leaf) && MMSyncDir(parent);
    if (ok) MMCrash("post-move");
finish:
    if (ok) {
        completedTree(a,t,&f->probe.proof);
        // A missing measurement must never invalidate a verified return.
        (void)MMFreeBytes(parent,&r->afterBytes);
    }
    if (f) { MMEndFacts(f); free(f); }
    close(parent);
    if (dir>=0) close(dir);
    r->canRestore=ok;
    if (!ok && changed) {
        MMRecord(&a->journal,r,MMUnknown,"reconcile_blocked");
        a->journal.blocked=true;
        return false;
    }
    return MMRecord(&a->journal,r,ok ? MMDone : MMFailed,ok ? "verified" : "kept") && ok;
}

static bool put(MMActor *a,int from,const char *name,int dest,const char *leaf,uint64_t parent) {
    struct stat st;
    return !fstat(dest,&st) && st.st_ino==parent && MMAbsent(dest,leaf) && !MMStudioStop(a) &&
        !renameatx_np(from,name,dest,leaf,RENAME_EXCL) && MMSyncDir(from) && MMSyncDir(dest);
}

bool MMRemovalPutBack(MMActor *a,MMReceipt *r,int from,const char *name) {
    if (!strcmp(r->mode,"permanent")) return !strcmp(name,r->rid) && MMQuarantineRecover(a,r,from);
    MMManifest m;
    if (!MMReadManifest(a,r,&m) || strcmp(name,r->rid) || !matches(from,name,&m,true,false)) return false;
    char leaf[NAME_MAX+1];
    int dest=MMRemovalWallWhyNot(a,m.path,leaf);
    if (dest<0) return false;
    bool ok=put(a,from,name,dest,leaf,m.parent) && matches(dest,leaf,&m,true,false);
    close(dest);
    return ok && MMRecord(&a->journal,r,MMRestored,"put_back");
}

// Restore the original administration directory only while its branch
// still names the saved commit and has not been checked out elsewhere.
// No checkout command runs during undo. In particular no existing ref
// can be reset by a restore.
static bool branchAvailable(MMActor *a,int worktrees,const MMManifest *m) {
    if (m->branch[PATH_MAX-1] || m->head[64] || strncmp(m->branch,"refs/heads/",11)) return false;
    char common[PATH_MAX],ref[PATH_MAX],buf[PATH_MAX];
    strcpy(common,m->admin);
    char *part=strstr(common,"/.git/worktrees/");
    if (!part) return false;
    part[5]=0;
    int repo=MMStartupDir(common);
    if (repo<0) return false;
    strcpy(ref,m->branch);
    char *leaf=strrchr(ref,'/');
    *leaf++=0;
    int refs=MMDir(repo,ref,a->dev);
    bool found=false;
    if (refs>=0 && MMRead(refs,leaf,buf,sizeof buf)) {
        buf[strcspn(buf,"\n")]=0;
        found=!strcmp(buf,m->head);
    } else if ((refs>=0 ? MMAbsent(refs,leaf) : errno==ENOENT)) {
        char *packed=malloc(1024*1024);
        if (packed && MMRead(repo,"packed-refs",packed,1024*1024)) {
            char *cursor=packed,*line;
            while ((line=strsep(&cursor,"\n"))) {
                char *name=strchr(line,' ');
                if (!name) continue;
                *name++=0;
                if (!strcmp(name,m->branch)) { found=!strcmp(line,m->head); break; }
            }
        }
        free(packed);
    }
    if (refs>=0) close(refs);
    bool ok=found && MMRead(repo,"HEAD",buf,sizeof buf);
    close(repo);
    if (!ok) return false;
    buf[strcspn(buf,"\n")]=0;
    if (!strncmp(buf,"ref: ",5) && !strcmp(buf+5,m->branch)) return false;
    DIR *list=fdopendir(dup(worktrees));
    if (!list) return false;
    while (ok) {
        errno=0;
        struct dirent *e=readdir(list);
        if (!e) { ok=!errno; break; }
        if (!strcmp(e->d_name,".") || !strcmp(e->d_name,"..")) continue;
        int dir=MMDir(worktrees,e->d_name,a->dev);
        if (dir<0) { ok=false; break; }
        ok=MMRead(dir,"HEAD",buf,sizeof buf);
        close(dir);
        buf[strcspn(buf,"\n")]=0;
        if (!strncmp(buf,"ref: ",5) && !strcmp(buf+5,m->branch)) ok=false;
    }
    closedir(list);
    return ok;
}

bool MMRestore(MMActor *a,MMReceipt *r) {
    if (!r->canRestore || MMStudioStop(a) || strcmp(r->host,a->host)) return false;
    if (!strcmp(r->mode,"migration")) return MMLegacyRestore(a,r);
    MMManifest m;
    if (!MMReadManifest(a,r,&m)) return false;
    char leaf[NAME_MAX+1],admin[NAME_MAX+1];
    int dest=MMRemovalWallWhyNot(a,m.path,leaf),dir=MMPrivateDir(a->returns,m.rid,false);
    int gitParent=-1,from=-1;
    const char *name=NULL;
    bool ok=false;
    if (dest<0 || dir<0 || !MMAbsent(dest,leaf)) goto end;
    if (m.kind=='W') {
        gitParent=MMRemovalWallWhyNot(a,m.admin,admin);
        if (gitParent<0 || !MMAbsent(gitParent,admin) || !verifyTree(dir,&m) ||
            !branchAvailable(a,gitParent,&m)) goto end;
    } else if (m.kind!='T' || MMRemovalTrashListWhyNot(a,dir,&m,&from,&name)) goto end;
    strcpy(r->mode,"undo");
    r->canRestore=false;
    if (!MMRecord(&a->journal,r,MMRestoring,"restoring")) goto end;
    if (m.kind=='W') {
        if (!put(a,dir,"admin",gitParent,admin,m.adminParent)) goto end;
        if (!put(a,dir,"tree",dest,leaf,m.parent)) {
            // The destination may have appeared between the two exclusive
            // renames. Only roll back our own unchanged administration copy.
            char hash[65];
            if (!MMStudioStop(a) && !MMAbsent(dir,"tree") &&
                MMDigest(gitParent,admin,hash,NULL,NULL,false) && !strcmp(hash,m.gitDigest) &&
                !renameatx_np(gitParent,admin,dir,"admin",RENAME_EXCL)) {
                MMSyncDir(dir);
                MMSyncDir(gitParent);
            }
            goto end;
        }
    } else if (!put(a,from,name,dest,leaf,m.parent)) goto end;
    r->afterBytes=m.bytes;
    MMCrash("undo-moved");
    ok=matches(dest,leaf,&m,m.kind=='T',false) && MMRecord(&a->journal,r,MMRestored,"restored");
end:
    if (gitParent>=0) close(gitParent);
    if (dest>=0) close(dest);
    if (dir>=0) close(dir);
    if (from>=0) close(from);
    if (!ok && r->stage==MMRestoring) a->journal.blocked=true;
    return ok;
}

// Resolve only provable outcomes. Never replay a command after a crash.
bool MMInterrupted(MMActor *a,MMReceipt *r) {
    MMManifest m;
    if (!MMReadManifest(a,r,&m)) return r->stage==MMRestoring && MMLegacyInterrupted(a,r);
    char leaf[NAME_MAX+1];
    int dest=MMRemovalWallWhyNot(a,m.path,leaf);
    if (dest<0) return false;
    struct stat st;
    bool intact=!fstat(dest,&st) && st.st_ino==m.parent;
    bool original=intact && matches(dest,leaf,&m,m.kind=='T' || r->stage==MMCommitting,false);
    bool absent=intact && MMAbsent(dest,leaf);
    close(dest);
    if (original && r->stage==MMCommitting)
        return MMRecord(&a->journal,r,MMFailed,"interrupted");
    if (m.kind=='W') {
        char admin[NAME_MAX+1],digest[65];
        int gitParent=MMRemovalWallWhyNot(a,m.admin,admin);
        int dir=MMPrivateDir(a->returns,r->rid,false);
        bool pinned=gitParent>=0 && dir>=0 && !fstat(gitParent,&st) && st.st_ino==m.adminParent;
        bool ready=pinned && absent && MMAbsent(gitParent,admin) && verifyTree(dir,&m);
        bool back=pinned && original && r->stage==MMRestoring && MMAbsent(dir,"tree") &&
            MMAbsent(dir,"admin") && MMDigest(gitParent,admin,digest,NULL,NULL,false) &&
            !strcmp(digest,m.gitDigest);
        if (gitParent>=0) close(gitParent);
        if (dir>=0) close(dir);
        if (back) return MMRecord(&a->journal,r,MMRestored,"restored");
        if (!ready) return false;
        r->canRestore=true;
        strcpy(r->mode,"reversible");
        return MMRecord(&a->journal,r,MMDone,"verified");
    }
    if (m.kind!='T') return false;
    int dir=MMPrivateDir(a->returns,r->rid,false),from=-1;
    const char *name=NULL;
    bool held=dir>=0 && !MMRemovalTrashListWhyNot(a,dir,&m,&from,&name);
    bool restored=original && from>=0 && name && MMAbsent(from,name);
    if (dir>=0) close(dir);
    if (from>=0) close(from);
    if (r->stage==MMRestoring && restored)
        return MMRecord(&a->journal,r,MMRestored,"restored");
    if (!absent || !held) return false;
    MMHash(&m,sizeof m,r->manifest);
    r->canRestore=true;
    strcpy(r->mode,"reversible");
    return MMRecord(&a->journal,r,MMDone,"verified");
}
