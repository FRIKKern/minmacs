#include "MMRead.h"
#include "MMFields.h"
#include <arpa/inet.h>
#include <CommonCrypto/CommonDigest.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <time.h>
#include <unistd.h>

// Only the resolver job runs codesign. The supervisor pins the returned slot
// and inode for the entire run. Every invocation checks that binding again.
static bool candidate(const char *path, struct stat *st) {
    char parent[PATH_MAX];
    if (*path != '/' || strlcpy(parent,path,sizeof parent) >= sizeof parent) return false;
    char *name = strrchr(parent,'/');
    if (!name) return false;
    *name++ = 0;
    int dir = MMStartupDir(parent);
    if (dir < 0) return false;
    struct stat base;
    bool ok = !fstat(dir,&base) && !fstatat(dir,name,st,AT_SYMLINK_NOFOLLOW) &&
        st->st_dev == base.st_dev && S_ISREG(st->st_mode) && !st->st_uid &&
        !(st->st_mode & 022) && (st->st_mode & 0111);
    close(dir);
    return ok;
}

bool MMGitBinary(MMProbe *p) {
    for (unsigned i = 0; i < MMGitCount; i++) {
        struct stat st, end;
        char buf[256];
        const char *path = MMGitPaths[i];
        if (!candidate(path,&st)) continue;
        char *check[] = {"/usr/bin/codesign","--verify","-R=anchor apple and identifier \"com.apple.git\"",
                         (char *)path,NULL};
        if (MMRun(check,buf,sizeof buf) || !candidate(path,&end) ||
            end.st_dev != st.st_dev || end.st_ino != st.st_ino) continue;
        strcpy(p->git,path);
        p->gitDev = (uint32_t)st.st_dev;
        p->gitIno = st.st_ino;
        return true;
    }
    return false;
}

bool MMGitIdentity(MMProbe *p) {
    struct stat st;
    return candidate(p->git,&st) && p->gitDev == (uint32_t)st.st_dev && p->gitIno == st.st_ino;
}

typedef struct {
    MMProbe *p;
    MMRow *row;
    const char *path, *inventory;
    int tree, common, admin;
    char outputDir[48], branch[PATH_MAX], releaseHash[65], receiptHash[65], producerHash[65], indexHash[65];
    bool caseDrift;
    uint64_t generation;
    char origin[192], head[65], commonPath[PATH_MAX], registration[NAME_MAX+1];
} Tree;

static int git(Tree *t, char *out, size_t cap, char *verb, char *a, char *b, char *c, char *d) {
    if (!MMGitIdentity(t->p)) return -1;
    char *argv[] = {t->p->git,"--no-optional-locks","-c","core.fsmonitor=false",
        "-c","core.untrackedCache=false","-c","gc.auto=0","-c","core.hooksPath=/dev/null",
        "-c","protocol.allow=never","--no-replace-objects","-C",(char *)t->path,verb,a,b,c,d,NULL};
    return MMRun(argv,out,cap);
}

static char *trim(char *s) {
    s += strspn(s," \t");
    size_t n = strlen(s);
    while (n && strchr(" \t\r",s[n-1])) s[--n] = 0;
    return s;
}

// Deliberately smaller than Git's config grammar. Reject continuations,
// dotted sections, malformed data and unknown variables before the first exec.
static bool config(Tree *t, int dir, const char *file) {
    char buf[65536];
    if (!MMRead(dir,file,buf,sizeof buf)) return false;
    char *cursor = buf, *line, *section = "";
    while ((line = strsep(&cursor,"\n"))) {
        line = trim(line);
        if (!*line || *line == '#' || *line == ';') continue;
        if (strchr(line,'\\') || strchr(line,'\r')) return false;
        if (*line == '[') {
            char *end = strchr(line,']');
            if (!end || end[1]) return false;
            *end = 0;
            section = trim(line+1);
            char *sub = strchr(section,' ');
            if (sub) {
                *sub++ = 0;
                if (strlen(sub) < 3 || *sub != '"' || sub[strlen(sub)-1] != '"' || strchr(sub+1,'"') != sub+strlen(sub)-1)
                    return false;
                if (!strcasecmp(section,"remote") && strcmp(sub,"\"origin\"")) return false;
            }
            if (strcasecmp(section,"core") && strcasecmp(section,"user") && strcasecmp(section,"branch") &&
                strcasecmp(section,"remote") && strcasecmp(section,"extensions")) return false;
            continue;
        }
        char *eq = strchr(line,'=');
        if (!eq) return false;
        *eq++ = 0;
        char *key = trim(line), *v = trim(eq);
        if (!strcasecmp(section,"core")) {
            if (strcasecmp(key,"repositoryformatversion") && strcasecmp(key,"filemode") &&
                strcasecmp(key,"bare") && strcasecmp(key,"logallrefupdates") && strcasecmp(key,"ignorecase") &&
                strcasecmp(key,"precomposeunicode") && strcasecmp(key,"symlinks")) return false;
        } else if (!strcasecmp(section,"remote")) {
            if (!strcasecmp(key,"url")) {
                if (*t->origin || strlcpy(t->origin,v,sizeof t->origin) >= sizeof t->origin) return false;
            } else if (strcasecmp(key,"fetch")) return false;
        } else if (!strcasecmp(section,"branch")) {
            if (strcasecmp(key,"remote") && strcasecmp(key,"merge") && strcasecmp(key,"vscode-merge-base"))
                return false;
        } else if (!strcasecmp(section,"user")) {
            if (strcasecmp(key,"name") && strcasecmp(key,"email")) return false;
        } else if (strcasecmp(section,"extensions") || strcasecmp(key,"worktreeconfig")) return false;
    }
    return true;
}

static bool line(int dir, const char *file, char *out, size_t cap) {
    if (!MMRead(dir,file,out,cap)) return false;
    size_t n = strlen(out);
    if (n && out[n-1] == '\n') out[--n] = 0;
    return n && !strchr(out,'\n');
}

// Git may consult the gitdir backlink of another registration while listing
// worktrees. Admit every parent first, even for registrations outside our roots.
static bool safeRegistrations(Tree *t) {
    int fd = MMDir(t->common,"worktrees",t->p->dev);
    if (fd < 0) return false;
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); return false; }
    struct dirent *entry;
    bool ok = true;
    while ((entry = readdir(dir))) {
        if (!strcmp(entry->d_name,".") || !strcmp(entry->d_name,"..")) continue;
        int admin = MMDir(fd,entry->d_name,t->p->dev);
        char back[PATH_MAX];
        ok = admin >= 0 && line(admin,"gitdir",back,sizeof back) && MMHomePath(t->p,back);
        if (admin >= 0) close(admin);
        if (!ok) break;
        char *leaf = strrchr(back,'/');
        if (!leaf || strcmp(leaf,"/.git")) { ok = false; break; }
        *leaf = 0;
        int parent = MMDir(t->p->homeFD,back+strlen(t->p->home)+1,t->p->dev);
        if (parent < 0) { ok = false; break; }
        struct stat st;
        ok = !fstatat(parent,".git",&st,AT_SYMLINK_NOFOLLOW) && S_ISREG(st.st_mode) &&
             st.st_dev == t->p->dev && st.st_nlink == 1;
        close(parent);
        if (!ok) break;
    }
    closedir(dir);
    return ok;
}

bool MMGitRecoverySafe(MMProbe *p,int common) {
    Tree t={.p=p,.common=common};
    return config(&t,common,"config") &&
        (MMAbsent(common,"config.worktree") || config(&t,common,"config.worktree")) &&
        MMAbsent(common,"objects/info/alternates") && MMAbsent(common,"objects/info/http-alternates") &&
        MMAbsent(common,"info/grafts") && (MMAbsent(common,"worktrees") || safeRegistrations(&t));
}

static bool linked(Tree *t) {
    char admin[PATH_MAX], back[PATH_MAX], value[PATH_MAX];
    MMProbe *p = t->p;
    if (!MMGitPathsForTree(p,t->tree,admin,t->commonPath)) return false;
    if (strlcpy(t->registration,strrchr(admin,'/')+1,sizeof t->registration)>=sizeof t->registration) return false;
    size_t n = strlen(p->home);
    t->admin = MMDir(p->homeFD,admin+n+1,p->dev);
    if (t->admin < 0 || !line(t->admin,"commondir",value,sizeof value) || strcmp(value,"../..") ||
        !line(t->admin,"gitdir",back,sizeof back) ||
        snprintf(value,sizeof value,"%s/.git",t->path) >= (int)sizeof value || strcmp(value,back)) return false;
    t->common = MMDir(p->homeFD,t->commonPath+n+1,p->dev);
    return t->common >= 0;
}

static bool registered(Tree *t, char *buf, int n) {
    if (n <= 0 || buf[n-1]) return false;
    bool first = true, found = false, branch = false, head = false;
    for (char *s = buf; s < buf+n; s += strlen(s)+1) {
        if (!strncmp(s,"worktree ",9)) {
            if (found) break;
            found = !strcmp(s+9,t->path);
            if (found && first) return false;
            first = false;
        } else if (found && !strncmp(s,"branch refs/heads/",18)) branch = !strcmp(s+7,t->branch);
        else if (found && !strncmp(s,"HEAD ",5)) head = !strcmp(s+5,t->head);
        else if (found && (!strncmp(s,"locked",6) || !strncmp(s,"detached",8) ||
                           !strncmp(s,"prunable",8))) return false;
    }
    return found && branch && head;
}

static bool gone(uint64_t pid, uint64_t start) {
    if (pid <= 1 || pid > INT_MAX || !start) return false;
    struct proc_bsdinfo info;
    errno = 0;
    int n = proc_pidinfo((pid_t)pid,PROC_PIDTBSDINFO,0,&info,sizeof info);
    if (n != sizeof info) return errno == ESRCH;
    return info.pbi_start_tvsec * 1000000 + info.pbi_start_tvusec != start;
}

static bool record(Tree *t, const char *folder, const char *suffix, char *buf, size_t size) {
    char file[96];
    snprintf(file,sizeof file,"%s.%s",t->row->id,suffix);
    int fd = MMDir(t->p->supportFD,folder,t->p->dev);
    if (fd < 0) return false;
    bool ok = MMRead(fd,file,buf,size);
    close(fd);
    return ok;
}

static bool oid(const char *s) {
    return (strlen(s) == 40 || strlen(s) == 64) && strspn(s,"0123456789abcdef") == strlen(s);
}

static bool id(const char *s) {
    return strlen(s) >= 2 && strspn(s,"abcdefghijklmnopqrstuvwxyz0123456789_-") == strlen(s);
}

static const char *release(Tree *t, char proof[65]) {
    char raw[4096], host[33], tree[33], repo[33], head[65], session[33];
    uint64_t generation, expires;
    MMField fields[] = {MMText(host,host),MMText(treeId,tree),MMText(repoId,repo),MMText(head,head),
        MMText(session,session),MMNumber(generation,generation),MMNumber(expiresAt,expires)};
    if (!record(t,"v2/releases","json",raw,sizeof raw)) return "missing_release";
    MMHash(raw,strlen(raw),t->releaseHash);
    if (!MMParse(raw,fields) || !generation || !id(session) || !id(repo) ||
        strcmp(host,t->p->host) || strcmp(tree,t->row->id)) return "invalid_release";
    if (strcmp(head,t->head)) return "head_changed";
    uint64_t now = time(NULL);
    if (expires <= now) return "expired";
    int releases = MMDir(t->p->supportFD,"v2/releases",t->p->dev);
    char lock[48];
    snprintf(lock,sizeof lock,"%s.lock",tree);
    bool absent = MMAbsent(releases,lock);
    if (releases >= 0) close(releases);
    if (!absent) return "lockfile";
    char current[33], repository[128], ownerRepo[33], target[128], targetOid[65], common[65], digest[65];
    uint64_t gen, pid, start, confirmed, pr;
    MMField owner[] = {MMText(session,current),MMNumber(generation,gen),MMNumber(pid,pid),
        MMNumber(startTime,start),MMText(repoId,ownerRepo),MMText(commonId,common),
        MMText(repository,repository),MMText(targetBranch,target),MMText(targetOid,targetOid),
        MMNumber(confirmedAt,confirmed),MMNumber(pr,pr)};
    if (!record(t,"v2/owners","json",raw,sizeof raw) || !MMParse(raw,owner)) return "missing_owner";
    MMHash(t->commonPath,strlen(t->commonPath),digest);
    if (strcmp(common,digest) || strcmp(repo,ownerRepo)) return "wrong_repo";
    if (gen != generation || strcmp(current,session)) return "reopened";
    t->generation = generation;
    if (!gone(pid,start)) return "live_session";
    if (!*target) return "missing_target";
    t->row->expires = expires;
    MMHash(raw,strlen(raw),proof);
    char output[256];
    if (oid(targetOid) && confirmed && confirmed <= now && now-confirmed < 300 &&
        MMAbsent(t->common,"shallow") && MMAbsent(t->common,"objects/info/alternates") &&
        MMAbsent(t->common,"info/grafts") &&
        !git(t,output,sizeof output,"merge-base","--is-ancestor","HEAD",targetOid,NULL)) {
        if (confirmed+300 < expires) t->row->expires = confirmed+300;
        return NULL;
    }
    if (!pr) return "no_local_proof";
    char https[192], ssh[192];
    snprintf(https,sizeof https,"https://github.com/%s.git",repository);
    snprintf(ssh,sizeof ssh,"git@github.com:%s.git",repository);
    if (strcmp(t->origin,https) && strcmp(t->origin,ssh)) return "wrong_repo";
    if (!t->p->foreground) return "github_pending";
    char receipt[1024];
#if MM_TEST_MODE
    if (!record(t,"v2/receipts","json",receipt,sizeof receipt)) return "missing_token";
#else
    char helper[PATH_MAX], number[32];
    snprintf(number,sizeof number,"%llu",pr);
    if (!MMExecutable(helper,"minmacs-receipt")) return "offline";
    char *args[] = {helper,repository,number,NULL};
    if (MMRun(args,receipt,sizeof receipt) <= 0) return "offline";
#endif
    if (!strcmp(receipt,"missing_token")) return "missing_token";
    if (!strcmp(receipt,"offline")) return "offline";
    if (!strcmp(receipt,"rate_limited")) { t->p->reply.quota = 1; return "rate_limited"; }
    char resultRepo[33], base[128], state[32], resultHead[65];
    MMField result[] = {MMText(repoId,resultRepo),MMText(baseRefName,base),MMText(state,state),
                        MMText(headRefOid,resultHead)};
    MMHash(receipt,strlen(receipt),t->receiptHash);
    if (!MMParse(receipt,result)) return "invalid_receipt";
    if (strcmp(repo,resultRepo)) return "wrong_repo";
    if (strcmp(target,base)) return "wrong_base";
    if (strcmp(state,"MERGED")) return "unmerged";
    if (strcmp(head,resultHead)) return "head_changed";
    return NULL;
}

// A producer must attest the exact output set and bytes. Neither an ignored
// directory nor a registry name by itself proves that a file is regenerable.
static bool generated(Tree *t, char *list, int n) {
    if (!n) return true;
    if (n < 0 || list[n-1]) return false;
    char raw[4096], producer[48], recipe[48], expected[65], dir[48];
    uint64_t pid, start;
    MMField fields[] = {MMText(producer,producer),MMText(recipe,recipe),MMText(directory,dir),
        MMText(outputs,expected),MMNumber(pid,pid),MMNumber(startTime,start)};
    if (!record(t,"v2/producers","json",raw,sizeof raw) || !MMParse(raw,fields) || !gone(pid,start)) return false;
    MMHash(raw,strlen(raw),t->producerHash);
    char registry[4096];
    int fd = MMStartupDir(t->p->registry);
    if (fd < 0) return false;
    bool ok = MMRead(fd,"producers.tsv",registry,sizeof registry);
    close(fd);
    if (!ok) return false;
    char prefix[160];
    snprintf(prefix,sizeof prefix,"%s\t%s\t%s\t",dir,producer,recipe);
    char *cursor = registry, *rule;
    while ((rule = strsep(&cursor,"\n")) && strncmp(rule,prefix,strlen(prefix))) {}
    if (!rule || !MMToken(dir,47)) return false;
    if ((!strcmp(dir,"node_modules") && !MMRegistryHas(t->p,"clutter","node-modules")) ||
        (!strcmp(dir,"target") && !MMRegistryHas(t->p,"clutter","cargo-target"))) return false;
    char *manifest = rule+strlen(prefix);
    struct stat st;
    if (strchr(manifest,'/') || fstatat(t->tree,manifest,&st,AT_SYMLINK_NOFOLLOW) ||
        !S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_size <= 0) return false;
    char data[65536];
    char chain[65] = "";
    unsigned count = 0;
    for (char *s = list; s < list+n; s += strlen(s)+1) {
        char path[PATH_MAX], digest[65], step[PATH_MAX+132];
        if (++count > 2048 || strncmp(s,dir,strlen(dir)) || s[strlen(dir)] != '/' ||
            strlcpy(path,s,sizeof path) >= sizeof path) { ok = false; break; }
        char *base = strrchr(path,'/');
        *base++ = 0;
        int parent = MMDir(t->tree,path,t->p->dev);
        if (parent < 0) { ok = false; break; }
        int file = MMRegular(parent,base,t->p->dev);
        close(parent);
        if (file < 0) { ok = false; break; }
        ok = !fstat(file,&st) && S_ISREG(st.st_mode) && st.st_nlink == 1 && st.st_dev == t->p->dev &&
            st.st_size >= 0;
        CC_SHA256_CTX ctx;
        CC_SHA256_Init(&ctx);
        off_t bytes = 0;
        while (ok) {
            ssize_t got = read(file,data,sizeof data);
            if (!got) break;
            if (got < 0 || (bytes += got) > st.st_size) { ok=false; break; }
            CC_SHA256_Update(&ctx,data,(CC_LONG)got);
        }
        ok = ok && bytes == st.st_size;
        close(file);
        if (!ok) break;
        unsigned char rawHash[32];
        CC_SHA256_Final(rawHash,&ctx);
        for (unsigned j=0; j<32; j++) snprintf(digest+2*j,3,"%02x",rawHash[j]);
        int length = snprintf(step,sizeof step,"%s:%s:%s",chain,s,digest);
        MMHash(step,length,chain);
    }
    if (!ok || strcmp(chain,expected)) return false;
    strcpy(t->outputDir,dir);
    return true;
}

// A gitlink can survive the removal of .gitmodules. Likewise status can
// omit changes to skip-worktree and assume-unchanged paths. Admit only
// ordinary entries of a complete v2/v3 SHA-1 index. No index refresh.
static uint32_t be32(const unsigned char *p) {
    uint32_t n;
    memcpy(&n,p,4);
    return ntohl(n);
}

static bool ordinary(const unsigned char *p, size_t size) {
    if (size < 32 || memcmp(p,"DIRC",4) || (be32(p+4) != 2 && be32(p+4) != 3)) return false;
    size_t pos = 12, end = size-20;
    uint32_t entries = be32(p+8);
    for (unsigned i = 0; i < entries; i++) {
        if (pos+63 > end || (be32(p+pos+24) & 0170000) != 0100000 || (p[pos+60] & 0xf0)) return false;
        const unsigned char *nul = memchr(p+pos+62,0,end-pos-62);
        if (!nul) return false;
        pos += ((size_t)(nul-p-pos)+8) & ~(size_t)7;
    }
    while (pos < end) {
        if (end-pos < 8 || p[pos] < 'A' || p[pos] > 'Z') return false;
        pos += 8ULL+be32(p+pos+4);
    }
    return pos == end;
}

static bool safeIndex(Tree *t) {
    int fd = MMRegular(t->admin,"index",t->p->dev);
    if (fd < 0) return false;
    struct stat st;
    bool ok = !fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_dev == t->p->dev &&
        st.st_nlink == 1 && st.st_size > 0 && st.st_size <= 8*1024*1024;
    unsigned char *bytes = ok ? malloc(st.st_size) : NULL;
    ok = bytes && read(fd,bytes,st.st_size) == st.st_size && ordinary(bytes,st.st_size);
    if (ok) MMHash(bytes,st.st_size,t->indexHash);
    free(bytes);
    close(fd);
    return ok;
}

// Read disk content independently of Git's stat cache, attributes and
// core.filemode. This reader accepts ordinary SHA-1 blobs only.
static bool blob(Tree *t, const char *path, unsigned mode, const char *oidText) {
    if (!*path || *path == '/' || strstr(path,"../")) return false;
    char relative[PATH_MAX], root[PATH_MAX], actual[PATH_MAX];
    if (strlcpy(relative,path,sizeof relative) >= sizeof relative) return false;
    char *leaf = strrchr(relative,'/');
    if (leaf) *leaf++ = 0;
    int parent = leaf ? MMDir(t->tree,relative,t->p->dev) : t->tree;
    if (parent < 0) return false;
    int fd = MMRegular(parent,leaf ? leaf : relative,t->p->dev);
    if (leaf) close(parent);
    if (fd < 0) return false;
    // On case-insensitive APFS an open by the index name can succeed
    // after a case-only rename anywhere along the path.
    if (fcntl(t->tree,F_GETPATH,root) || fcntl(fd,F_GETPATH,actual)) { close(fd); return false; }
    size_t prefix = strlen(root);
    if (strncmp(actual,root,prefix) || actual[prefix] != '/' || strcmp(actual+prefix+1,path)) {
        t->caseDrift = true;
        close(fd);
        return false;
    }
    struct stat st;
    bool ok = !fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_dev == t->p->dev &&
        st.st_nlink == 1 && mode == ((st.st_mode & S_IXUSR) ? 0100755u : 0100644u);
    if (ok) {
        CC_SHA1_CTX ctx;
        CC_SHA1_Init(&ctx);
        char data[32768];
        int n = snprintf(data,sizeof data,"blob %lld",st.st_size);
        CC_SHA1_Update(&ctx,data,n+1);
        off_t total = 0;
        ssize_t got;
        while ((got = read(fd,data,sizeof data)) > 0) {
            CC_SHA1_Update(&ctx,data,(CC_LONG)got);
            total += got;
        }
        unsigned char digest[20];
        CC_SHA1_Final(digest,&ctx);
        for (unsigned i = 0; i < sizeof digest; i++) snprintf(data+2*i,3,"%02x",digest[i]);
        ok = !got && total == st.st_size && !memcmp(data,oidText,40);
    }
    close(fd);
    return ok;
}

static bool tracked(Tree *t) {
    size_t cap = 2*1024*1024;
    char *head = malloc(cap), *index = malloc(cap);
    bool ok = false;
    if (!head || !index) goto done;
    int h = git(t,head,cap,"ls-tree","-rz",t->head,NULL,NULL);
    int n = git(t,index,cap,"ls-files","-sz",NULL,NULL,NULL);
    if (h < 0 || n < 0 || (h && head[h-1]) || (n && index[n-1])) goto done;
    // ls-tree: mode SP blob SP oid TAB path. ls-files: mode SP oid SP stage TAB path.
    int x = 0, y = 0;
    while (x < h && y < n) {
        char *a = head+x, *b = index+y;
        if (strlen(a) <= 53 || strlen(b) <= 50 || memcmp(a,b,7) || memcmp(a+6," blob ",6) ||
            memcmp(a+12,b+7,40) || a[52] != '\t' || memcmp(b+47," 0\t",3) ||
            strcmp(a+53,b+50) || !blob(t,a+53,(unsigned)strtoul(a,NULL,8),a+12)) goto done;
        x += strlen(a)+1;
        y += strlen(b)+1;
    }
    ok = x == h && y == n;
done:
    free(head);
    free(index);
    return ok;
}

// Hash fixed-width digests and numeric identities, including every ancestor
// from the admitted home down to (but excluding) the checkout.
static bool parents(Tree *t, char hash[65]) {
    char path[PATH_MAX];
    if (strlcpy(path,t->path+strlen(t->p->home)+1,sizeof path) >= sizeof path) return false;
    int fd = dup(t->p->homeFD);
    char *cursor = path;
    while (fd >= 0 && strchr(cursor,'/')) {
        struct stat st;
        if (fstat(fd,&st)) { close(fd); return false; }
        char input[128];
        int n = snprintf(input,sizeof input,"%s:%u:%llu",hash,st.st_dev,st.st_ino);
        MMHash(input,n,hash);
        int next = MMDir(fd,strsep(&cursor,"/"),t->p->dev);
        close(fd);
        fd = next;
    }
    if (fd < 0) return false;
    struct stat st, tree;
    bool ok = !fstat(fd,&st) && !fstatat(fd,cursor,&tree,AT_SYMLINK_NOFOLLOW) &&
        tree.st_ino == t->row->ino && (uint32_t)tree.st_dev == t->row->dev;
    close(fd);
    if (!ok) return false;
    char input[128];
    int n = snprintf(input,sizeof input,"%s:%u:%llu",hash,st.st_dev,st.st_ino);
    MMHash(input,n,hash);
    return true;
}

static bool childTarget(Tree *t, const char *name, bool output) {
    struct stat st;
    if (fstatat(t->tree,name,&st,AT_SYMLINK_NOFOLLOW) ||
        (output ? !S_ISDIR(st.st_mode) : (!S_ISREG(st.st_mode) || st.st_nlink != 1)) ||
        st.st_dev != t->p->dev || st.st_size < 0) return false;
    char key[256], digest[65];
    int n = snprintf(key,sizeof key,"%s/%s",t->row->id,name);
    MMHash(key,n,digest);
    MMRow *item = MMAdd(t->p,"trees",digest,t->row->owner);
    if (!item) return false;
    strcpy(item->rid,t->row->id);
    strcpy(item->grade,"R");
    strcpy(item->reason,"local_config");
    item->bytes = st.st_size;
    if (output) {
        int fd=MMDir(t->tree,name,t->p->dev);
        if (fd<0) return false;
        item->bytes=MMUnknownSize;
        MMMeasure(t->p,fd,item,NULL);
        close(fd);
        if (item->bytes==MMUnknownSize) { t->p->reply.count--; return false; }
        strcpy(item->grade,"P");
        strcpy(item->reason,"verified");
    }
    item->dev = (uint32_t)st.st_dev;
    item->ino = st.st_ino;
    item->expires = t->row->expires;
    n = snprintf(key,sizeof key,"%s:%s:%llu:%llu:%u:%llu:%ld.%09ld",
        t->row->fingerprint,item->id,item->dev,item->ino,st.st_mode,item->bytes,
        st.st_mtimespec.tv_sec,st.st_mtimespec.tv_nsec);
    MMHash(key,n,item->fingerprint);
    return true;
}

static const char *check(Tree *t) {
    if (!linked(t)) return "not_linked";
    if (!config(t,t->common,"config") ||
        (!MMAbsent(t->common,"config.worktree") && !config(t,t->common,"config.worktree")) ||
        (!MMAbsent(t->admin,"config.worktree") && !config(t,t->admin,"config.worktree"))) return "unsafe_config";
    const char *ops[] = {"locked","index.lock","MERGE_HEAD","REBASE_HEAD","CHERRY_PICK_HEAD","REVERT_HEAD",
        "BISECT_START","rebase-apply","rebase-merge","sequencer","AUTO_MERGE","modules"};
    for (size_t i = 0; i < sizeof ops/sizeof *ops; i++)
        if (!MMAbsent(t->admin,ops[i])) return i ? "git_in_progress" : "locked";
    if (!MMAbsent(t->common,"modules")) return "submodule";
    // Validate the metadata graph too, before Git could follow an alternate or
    // an index/config symlink. Oversized or unverified metadata stays protected.
    char hash[65];
    if (!MMGitMetadata(t->p,t->common,t->registration,hash,
                       t->p->removed ? t->p->proof.afterRemoval : NULL) || !MMAbsent(t->common,"objects/info/alternates") ||
        !MMAbsent(t->common,"objects/info/http-alternates") || !MMAbsent(t->common,"info/grafts"))
        return "unsafe_metadata";
    // Keep the real digest for the last locked check and crash recovery.
    // Reconstruct the approved fingerprint only through exact, contiguous
    // before/after pairs for this repository. A reappearing entry vetoes it.
    strcpy(t->p->proof.metadata,hash);
    for (unsigned i=t->p->removedCount;i;i--) {
        const MMRemovedRegistration *entry=t->p->removed+i-1;
        if (strcmp(entry->common,t->commonPath)) continue;
        char path[NAME_MAX+16];
        if (snprintf(path,sizeof path,"worktrees/%s",entry->registration)>=(int)sizeof path ||
            !MMAbsent(t->common,path) || strcmp(entry->after,hash)) return "identity_changed";
        strcpy(hash,entry->before);
    }
    if (!safeIndex(t)) return "unsupported_index";
    if (!safeRegistrations(t)) return "unsafe_registration";
    if (!*t->p->git) return "git_unavailable";
    char buf[131072];
    if (!line(t->admin,"HEAD",buf,sizeof buf) || strncmp(buf,"ref: refs/heads/",16) ||
        strlcpy(t->branch,buf+5,sizeof t->branch) >= sizeof t->branch) return "detached_or_unregistered";
    if (git(t,buf,sizeof buf,"rev-parse","--verify","HEAD",NULL,NULL) <= 0) return "no_head";
    buf[strcspn(buf,"\n")] = 0;
    if (!oid(buf)) return "no_head";
    strcpy(t->head,buf);
    int n = git(t,buf,sizeof buf,"worktree","list","--porcelain","-z",NULL);
    if (!registered(t,buf,n)) return "detached_or_unregistered";
    // Check both loose and packed stash refs. A Git error cannot prove absence.
    if (!MMAbsent(t->common,"refs/stash")) return "stash";
    if (!MMAbsent(t->common,"packed-refs") &&
        (!MMRead(t->common,"packed-refs",buf,sizeof buf) || strstr(buf," refs/stash"))) return "stash";
    if (git(t,buf,sizeof buf,"status","--porcelain=v1","-z","--untracked-files=all",NULL)) return "dirty";
    if (!tracked(t)) return t->caseDrift ? "path_case_drift" : "dirty";
    n = git(t,buf,sizeof buf,"ls-files","-z","--others","--ignored","--exclude-standard");
    bool env = false, local = false;
    if (n < 0 || (n && buf[n-1])) return "ignored_unknown";
    int kept = 0;
    for (char *s = buf; s < buf+n;) {
        size_t length = strlen(s)+1;
        if (!strcmp(s,".env")) env = true;
        else if (!strcmp(s,".env.local")) local = true;
        else { memmove(buf+kept,s,length); kept += length; }
        s += length;
    }
    if (!generated(t,buf,kept)) return "ignored_non_p2";
    char proof[65];
    const char *why = release(t,proof);
    if (why) return why;
    if (git(t,buf,sizeof buf,"rev-parse","--verify","HEAD",NULL,NULL) <= 0) return "no_head";
    buf[strcspn(buf,"\n")] = 0;
    if (strcmp(buf,t->head)) return "head_changed";
    struct stat st;
    struct statfs fs;
    if (fstat(t->tree,&st) || fstatfs(t->tree,&fs) || st.st_ino != t->row->ino ||
        (uint32_t)st.st_dev != t->row->dev) return "identity_changed";
    const MMRow *target = t->row;
    bool occupied = false;
    if (!t->generation || !MMActivity(t->p->home,&target,1,&occupied)) return "activity_unknown";
    if (occupied) return "active";
    // Re-read both sides of the release after the process snapshot. Neither
    // a generation change nor a lock appearing during the walk may pass.
    char digest[65], lock[48], parent[65] = "", branch[65];
    if (*t->producerHash) {
        if (!record(t,"v2/producers","json",buf,4096)) return "ignored_non_p2";
        MMHash(buf,strlen(buf),digest);
        if (strcmp(digest,t->producerHash)) return "ignored_non_p2";
    }
    if (!record(t,"v2/owners","json",buf,4096)) return "missing_owner";
    MMHash(buf,strlen(buf),digest);
    if (strcmp(digest,proof) || !record(t,"v2/releases","json",buf,4096)) return "reopened";
    MMHash(buf,strlen(buf),digest);
    if (strcmp(digest,t->releaseHash)) return "reopened";
    snprintf(lock,sizeof lock,"%s.lock",t->row->id);
    int releases = MMDir(t->p->supportFD,"v2/releases",t->p->dev);
    bool absent = MMAbsent(releases,lock);
    if (releases >= 0) close(releases);
    if (!absent || !MMAbsent(t->admin,"locked") || !MMAbsent(t->admin,"index.lock")) return "lockfile";
    if (!parents(t,parent) || !line(t->admin,"HEAD",buf,sizeof buf) ||
        strncmp(buf,"ref: ",5) || strcmp(buf+5,t->branch)) return "identity_changed";
    MMHash(t->branch,strlen(t->branch),branch);
    char facts[1536];
    int len = snprintf(facts,sizeof facts,"%x.%x:%u:%llu:%u:%llu:%ld.%09ld:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%llu",
        fs.f_fsid.val[0],fs.f_fsid.val[1],st.st_dev,st.st_ino,st.st_mode,t->row->bytes,st.st_mtimespec.tv_sec,
        st.st_mtimespec.tv_nsec,parent,t->inventory,t->head,branch,t->indexHash,hash,proof,t->releaseHash,
        t->receiptHash,t->producerHash,t->row->owner,t->row->expires);
    if (len < 0 || len >= (int)sizeof facts) return "incomplete";
    MMHash(facts,len,t->row->fingerprint);
    MMGitProof *binding=&t->p->proof;
    strcpy(binding->owner,proof);
    strcpy(binding->release,t->releaseHash);
    strcpy(binding->head,t->head);
    strcpy(binding->branch,t->branch);
    strcpy(binding->receipt,t->receiptHash);
    strcpy(binding->ancestors,parent);
    strcpy(t->p->outputDir,t->outputDir);
    if (env || local) {
        unsigned before = t->p->reply.count;
        if ((env && !childTarget(t,".env",false)) || (local && !childTarget(t,".env.local",false))) {
            t->p->reply.count = before;
            return "incomplete";
        }
        return "contains_config";
    }
    if (t->p->outputTargets && *t->outputDir) {
        // A generated directory may also contain tracked files. Never
        // offer it as an independent Trash target in that case.
        if (!git(t,buf,sizeof buf,"ls-files","-z","--",t->outputDir,NULL) &&
            !childTarget(t,t->outputDir,true)) return "incomplete";
    }
    strcpy(t->row->grade,"P");
    return "verified";
}

void MMGitCheck(MMProbe *p, MMRow *r, int dir, const char *path) {
    char inventory[65];
    MMMeasure(p,dir,r,inventory);
    if (r->bytes == MMUnknownSize) {
        if (!strcmp(r->reason,"incomplete") || !strcmp(r->reason,"unreadable") ||
            !strcmp(r->reason,"memory") || !strcmp(r->reason,"volume") ||
            strstr(r->reason,"_limit")) p->reply.partial = 1;
        return;
    }
    Tree t = {.p=p,.row=r,.tree=dir,.admin=-1,.common=-1,.path=path,.inventory=inventory};
    strcpy(r->reason,check(&t));
    if (t.admin >= 0) close(t.admin);
    if (t.common >= 0) close(t.common);
}
