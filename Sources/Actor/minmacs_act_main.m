#ifdef MM_ACTOR_BUILD
#import <Foundation/Foundation.h>
#include "MMAuth.h"
#include "MMPreview.h"
#include "MMMigration.h"
#include "Core/V2/MMPulse.h"
#include "Probe/MMFields.h"
#include <arpa/inet.h>
#include <libproc.h>
#include <poll.h>
#include <pthread.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <signal.h>

typedef struct {
    char id[67], plan[33], hash[65], mode[12], request[65], rid[65];
} Request;

static bool parse(char *wire,size_t n,const char *host,Request *q) {
    if (memchr(wire,0,n)) return false;
    wire[n]=0;
    char *object=strchr(wire,'{');
    char *args=object ? strchr(object+1,'{') : NULL;
    char *end=args ? strchr(args,'}') : NULL;
    if (!end || !end[1]) return false;
    char *key=args;
    while (key>wire && strchr(" \t\r\n",key[-1])) key--;
    if (key==wire || *--key!=':') return false;
    while (key>wire && strchr(" \t\r\n",key[-1])) key--;
    if (key-wire<6 || memcmp(key-6,"\"args\"",6)) return false;
    char save=end[1];
    end[1]=0;
    MMField act[]={MMText(planId,q->plan),MMText(planHash,q->hash),MMText(reclaim,q->mode),MMText(requestId,q->request)};
    MMField undo[]={MMText(rid,q->rid),MMText(requestId,q->request)};
    bool action=MMParse(args,act);
    if (!action) {
        memset(q,0,sizeof *q);
        if (!MMParse(args,undo) || !MMName(q->rid)) return false;
        strcpy(q->mode,"undo");
    } else if (strlen(q->plan)!=32 || strspn(q->plan,"0123456789abcdef")!=32 ||
               strlen(q->hash)!=64 || strspn(q->hash,"0123456789abcdef")!=64 ||
               (strcmp(q->mode,"permanent") && strcmp(q->mode,"reversible"))) return false;
    end[1]=save;
    memmove(args+3,end+1,strlen(end+1)+1);
    memcpy(args,"\"x\"",3);
    char machine[33],verb[12],id[65],dummy[2];
    uint64_t v,number;
    MMField fields[]={MMNumber(v,v),MMText(id,id),MMText(verb,verb),MMText(execution_host_id,machine),MMText(args,dummy)};
    if (MMParse(wire,fields)) {
        if (!MMToken(id,64)) return false;
        snprintf(q->id,sizeof q->id,"\"%s\"",id);
    } else {
        fields[1]=(MMField)MMNumber(id,number);
        if (!MMParse(wire,fields)) return false;
        snprintf(q->id,sizeof q->id,"%llu",number);
    }
    return v==1 && MMToken(q->request,64) && !strcmp(machine,host) && !strcmp(verb,action ? "act" : "undo");
}

static MMActor actor;
static MMDelivery plans[32],incoming;
static MMPulse pulse;
static pthread_mutex_t mutex=PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake=PTHREAD_COND_INITIALIZER;
static bool active,blocked,quit,journalFull,parentUnverified;
enum { JobCapacity=6000000/sizeof(MMReceipt) };
static MMReceipt jobs[JobCapacity];
static unsigned jobCount;
// Request replay is independent of the journal and of legacy population.
// Entries point into the bounded jobs array, all under the request mutex.
static NSMutableDictionary<NSString *,NSNumber *> *requests;
// Reader index under mutex. Keep only IDs, independent of job eviction.
// Imported roots still get their receipt from the verified legacy index.
static NSMutableOrderedSet<NSString *> *openIDs;
static NSMutableDictionary<NSString *,NSString *> *returnJobs;
static NSString *returnRevision;
static struct {
    MMDelivery plan;
    MMApproval approval;
    MMReceipt receipt;
} work;

static void newID(char out[33]) {
    unsigned char bytes[16];
    arc4random_buf(bytes,sizeof bytes);
    for (unsigned i=0;i<16;i++) snprintf(out+2*i,3,"%02x",bytes[i]);
}

static void appendJob(const MMReceipt *r) {
    if (jobCount==JobCapacity) {
        memmove(jobs,jobs+1,(JobCapacity-1)*sizeof *jobs);
        jobCount--;
        [requests removeAllObjects];
        for (unsigned i=0;i<jobCount;i++) {
            const char *key=jobs[i].request;
            if (*key && !requests[@(key)]) requests[@(key)]=@(i);
        }
    }
    if (*r->request && !requests[@(r->request)]) requests[@(r->request)]=@(jobCount);
    jobs[jobCount++]=*r;
}

static void publish(const MMReceipt *r) {
    if (r->stage==MMDone && r->canRestore && !strcmp(r->mode,"reversible") && !strcmp(r->host,actor.host)) {
        [openIDs addObject:@(r->rid)];
        returnJobs[@(r->rid)]=@(r->job);
        returnRevision=nil;
    }
    if (r->stage==MMRestored) {
        [openIDs removeObject:@(r->rid)];
        [returnJobs removeObjectForKey:@(r->rid)];
        returnRevision=nil;
        for (unsigned i=0;i<jobCount;i++) if (!strcmp(jobs[i].rid,r->rid)) jobs[i].canRestore=false;
    }
    for (unsigned i=0;i<jobCount;i++) if (!strcmp(jobs[i].job,r->job) && !strcmp(jobs[i].rid,r->rid)) {
        jobs[i]=*r;
        return;
    }
    appendJob(r);
    // Keep the aggregate first in reverse enumeration, including when
    // replay starts with its prepared receipt before any child.
    if (jobCount<2) return;
    MMReceipt *prior=jobs+jobCount-2;
    if (!strcmp(prior->job,r->job) && (prior->kind=='J' ||
        (prior->kind=='W' && r->kind=='Q') || (active && !strcmp(prior->rid,work.receipt.rid)))) {
        jobs[jobCount-1]=*prior;
        *prior=*r;
        requests[@(r->request)]=@(jobCount-1);
    }
}

static void progress(const MMReceipt *r) {
    pthread_mutex_lock(&mutex);
    publish(r);
    pthread_mutex_unlock(&mutex);
}

static unsigned reservationSize(const MMApproval *b) {
    if (*b->rid) return 0;
    // A P1 can require one separate five-record producer transaction.
    return (!strcmp(b->mode,"permanent") ? 9 : 4)*b->count+2;
}

static bool connected(void) {
    pthread_mutex_lock(&mutex);
    bool live=!quit;
    pthread_mutex_unlock(&mutex);
    return live;
}

static bool stillCurrent(bool undo) {
    MMApproval *b=&work.approval;
    if (!connected() || !MMVerifiedParent(&actor,getppid()) || !b->monoApprovedAt ||
        strcmp(b->request,work.receipt.request) || MMNow()>=b->expires ||
        !MMJournalCheck(&actor.journal,reservationSize(b))) return false;
    if (undo) {
        if (MMPulseReadFile(actor.dir,actor.host,time(NULL),&actor.approvalPulse)!=MMFreshPulse ||
            strcmp(actor.approvalPulse.run,actor.run)) return false;
        if (!strcmp(work.receipt.mode,"migration"))
            return !strcmp(work.receipt.rid,b->rid) && !strcmp(work.receipt.manifest,b->hash) &&
                MMLegacyLookup(&actor,&work.receipt);
        MMReceipt *r=MMLatest(&actor.journal,b->rid);
        return r && r->canRestore && r->stage==MMDone && !strcmp(r->manifest,b->hash) &&
            !strcmp(r->rid,work.receipt.rid) && !strcmp(r->host,actor.host);
    }
    return work.plan.count==b->count && !strcmp(work.plan.hash,b->hash) && !strcmp(work.plan.mode,b->mode) &&
        MMCurrent(&actor,work.plan.targets,b->expires);
}

static bool preflight(MMReceipt *r,bool preview) {
    if (strcmp(work.plan.mode,"permanent")) return true;
    MMActFacts *f=calloc(1,sizeof *f);
    if (!f) return false;
    bool ok=true;
    for (unsigned i=0;ok && i<work.plan.count;i++) {
        MMTarget *t=work.plan.targets+i;
        ok=!MMMustKeep(&actor,t,f);
        if (ok) {
            const char *output=*t->row.rid ? "" : f->probe.outputDir;
            ok=!strcmp(t->output,output);
            if (ok && *output) {
                const MMRow *child=f->probe.reply.rows+1;
                ok=f->probe.reply.count==2 && !strcmp(child->rid,t->row.id) &&
                    !strcmp(child->id,t->outputId) && !strcmp(child->fingerprint,t->outputHash) &&
                    child->bytes==t->outputBytes &&
                    !strcmp(child->grade,"P") && !strcmp(child->reason,"verified");
            }
            if (preview) {
                strcpy(work.approval.targets[i].path,t->path);
                work.approval.targets[i].producer=*t->row.rid!=0;
                strcpy(work.approval.targets[i].output,output);
            } else {
                ok=ok && !strcmp(work.approval.targets[i].path,t->path) &&
                    work.approval.targets[i].producer==(*t->row.rid!=0) &&
                    !strcmp(work.approval.targets[i].output,output);
            }
        }
        if (!ok) {
            const char *why=f->probe.reply.count ? f->probe.reply.rows[0].reason : "unverified";
            strlcpy(r->reason,!strcmp(why,"verified") ? "identity_changed" : why,sizeof r->reason);
        }
        MMEndFacts(f);
    }
    free(f);
    return ok;
}

static void execute(void) {
    MMReceipt result=work.receipt;
    bool undo=*work.approval.rid;
    if (!MMJournalCheck(&actor.journal,reservationSize(&work.approval))) {
        result.stage=MMFailed;
        strcpy(result.reason,"journal");
    } else if (!undo && !MMCurrent(&actor,work.plan.targets,work.approval.expires)) {
        result.stage=MMFailed;
        strcpy(result.reason,"stale");
    } else if (!undo && !preflight(&result,true)) {
        result.stage=MMFailed;
        if (!*result.reason) strcpy(result.reason,"unverified");
    } else if (!MMApprove(&actor,&work.approval)) {
        result.stage=MMFailed;
        strcpy(result.reason,MMNow()>=work.approval.expires ? "expired" : "denied");
    } else if (!stillCurrent(undo)) {
        result.stage=MMFailed;
        strcpy(result.reason,"stale");
    } else if (undo) {
        if (!MMRestore(&actor,&result)) {
            result.stage=MMFailed;
            strcpy(result.reason,"restore_refused");
        }
    } else if (!preflight(&result,false)) {
        result.stage=MMFailed;
        if (!*result.reason) strcpy(result.reason,"unverified");
    } else {
        bool multi=work.plan.count>1;
        result.permanentConsent=!strcmp(work.approval.mode,"permanent");
        if (multi && !MMRecord(&actor.journal,&result,MMPrepared,"job")) {
            result.stage=MMFailed;
            strcpy(result.reason,"journal");
        }
        for (unsigned i=0;result.stage!=MMFailed && i<work.plan.count;i++) {
            MMReceipt target=work.receipt;
            if (multi) {
                newID(target.rid);
                target.kind=0;
            }
#ifdef MM_TEST_MODE
            if (i && MMFault && !strcmp(MMFault,"between-trees")) {
                if (!MMWriteNew(actor.dir,"first-done","",0)) abort();
                for (unsigned k=0;k<1000 && MMAbsent(actor.dir,"continue");k++) usleep(10000);
                if (MMAbsent(actor.dir,"continue")) abort();
            }
#endif
            target.permanentConsent=!strcmp(work.approval.mode,"permanent");
            // The daemon can exit during approval or between two targets.
            MMTarget *item=work.plan.targets+i;
            bool ok=connected() && MMCurrent(&actor,item,work.plan.expires) &&
                MMRunAction(&actor,item,&target,work.plan.expires);
            if (!ok && target.stage>=MMPrepared && target.stage<=MMCommitting) {
                actor.journal.blocked=true;
                target.stage=MMUnknown;
                strcpy(target.reason,"reconcile_blocked");
            }
            if (!target.stage) { target.stage=MMFailed; strcpy(target.reason,"kept"); }
            if (!multi) { result=target; break; }
            if (!target.serial && target.stage==MMFailed)
                MMRecord(&actor.journal,&target,MMFailed,target.reason);
            progress(&target);
            if (!i) result.beforeBytes=target.beforeBytes;
            result.afterBytes=target.afterBytes;
            if (!ok || i+1==work.plan.count) {
                // A target put back during a refusal has its own restored
                // receipt. The job itself never owns a return.
                MMStage stage=ok ? MMDone : MMFailed;
                if (!ok && (i || target.stage==MMPartial)) stage=MMPartial;
                const char *why=(!ok && i) ? "kept" : target.reason;
                if (!MMRecord(&actor.journal,&result,stage,why)) {
                    result.stage=MMUnknown;
                    strcpy(result.reason,"reconcile_blocked");
                    actor.journal.blocked=true;
                }
                break;
            }
        }
    }
    actor.removedCount=0;
    // A refusal is visible in the job cache. It neither closes the return
    // nor competes with a real restore for the reserved journal segment.
    if (result.stage==MMFailed && undo) {
        result.canRestore=false;
        strcpy(result.mode,"undo");
    } else if (result.stage==MMFailed && !result.serial) {
        MMRecord(&actor.journal,&result,MMFailed,result.reason);
    }
    bool full=!MMJournalCheck(&actor.journal,6);
    pthread_mutex_lock(&mutex);
    if (undo && result.stage==MMRestored) MMLegacyClosed(&actor,&result);
    journalFull=full;
    publish(&result);
    blocked|=actor.journal.blocked;
    active=false;
    pthread_mutex_unlock(&mutex);
}

static void *worker(void *unused) {
    (void)unused;
    pthread_mutex_lock(&mutex);
    for (;;) {
        while (!active && !quit) pthread_cond_wait(&wake,&mutex);
        if (!active) break;
        pthread_mutex_unlock(&mutex);
        @autoreleasepool { execute(); }
        pthread_mutex_lock(&mutex);
    }
    pthread_mutex_unlock(&mutex);
    return NULL;
}

static const char *submit(Request *q,MMPeer peer,char job[33]) {
    bool undo=*q->rid;
    char payload[240],digest[65];
    int length=snprintf(payload,sizeof payload,"%s/%s/%s/%s",q->plan,q->hash,q->mode,q->rid);
    MMHash(payload,length,digest);
    if (!strcmp(q->mode,"permanent")) {
        if (strncmp(q->plan,q->hash,32)) return "invalid";
        strcpy(digest,q->hash);
    }
    NSNumber *existing=requests[@(q->request)];
    if (existing) {
        MMReceipt *prior=jobs+existing.unsignedIntValue;
        if (strcmp(prior->payload,digest)) return "conflict";
        strcpy(job,prior->job);
        return NULL;
    }
    if (!undo) for (unsigned i=0;i<jobCount;i++)
        if (!strcmp(jobs[i].payload,digest)) return "conflict";
    if (active) return "busy";
    if (blocked || (!undo && MMStudioStop(&actor))) return "denied";
    if (!undo && journalFull) return "unavailable";
    uint64_t now=MMNow();
    MMApproval b={.peer=peer,.started=now,.expires=now+300,.count=1};
    MMReceipt r={0};
    if (undo) {
        if (!MMLegacyReceipt(&actor,q->rid,&r)) {
            MMReceipt *prior=MMLatest(&actor.journal,q->rid);
            if (!prior || !prior->canRestore || prior->stage!=MMDone ||
                !strcmp(prior->mode,"migration") || strcmp(prior->host,actor.host)) return "conflict";
            r=*prior;
        }
        strcpy(b.rid,r.rid);
        strcpy(b.hash,r.manifest);
    } else {
        MMDelivery *p=NULL;
        for (unsigned i=0;i<32;i++) if (!strcmp(plans[i].id,q->plan)) p=plans+i;
        if (!p || strcmp(p->hash,q->hash) || strcmp(p->mode,q->mode)) return "invalid";
        if (!strcmp(q->mode,"permanent")) {
            if (p->count<2) return "denied";
            for (unsigned i=0;i<p->count;i++) {
                MMRow *target=&p->targets[i].row;
                if (strcmp(target->kind,"trees") || strcmp(target->grade,"P") ||
                    strcmp(target->reason,"verified")) return "denied";
            }
        }
        if (p->expires<=now || p->expires-now>=300) return "expired";
        memcpy(&work.plan,p,MMDeliveryHeader+p->count*sizeof(MMTarget));
        b.count=p->count;
        b.expires=p->expires;
        strcpy(b.hash,p->hash);
        newID(r.rid);
        strcpy(r.mode,q->mode);
        strcpy(r.host,actor.host);
    }
    if (MMPulseReadFile(actor.dir,actor.host,time(NULL),&pulse)!=MMFreshPulse ||
        strcmp(pulse.run,actor.run)) return "stale";
    actor.approvalPulse=pulse;
    newID(job);
    strcpy(r.job,job);
    if (!undo && b.count>1) {
        r.kind='J';
        strcpy(r.rid,job);
    }
    strcpy(r.request,q->request);
    strcpy(r.payload,digest);
    strcpy(b.mode,q->mode);
    strcpy(b.request,q->request);
    work.approval=b;
    work.receipt=r;
    r.stage=0; r.ts=time(NULL); r.canRestore=false;
    if (undo) strcpy(r.mode,"undo");
    strcpy(r.reason,"pending_approval");
    appendJob(&r);
    active=true;
    pthread_cond_signal(&wake);
    return NULL;
}

static bool acceptPlan(MMDelivery *p) {
    char hash[65],targets[8192]="",canonical[9216];
    if (!p->count) return true;
    uint64_t now=MMNow();
    if (p->expires<=now || p->expires-now>=300 || p->mode[11] ||
        (strcmp(p->mode,"reversible") && strcmp(p->mode,"permanent"))) return false;
    for (unsigned i=0;i<p->count;i++) {
        MMTarget *t=p->targets+i;
        MMRow *r=&t->row;
        if (t->path[PATH_MAX-1] || t->admin[PATH_MAX-1] || t->common[PATH_MAX-1] ||
            !MMToken(r->id,32) || !MMToken(r->fingerprint,64) || !MMToken(r->owner,23) ||
            (*r->rid && !MMToken(r->rid,32)) || (*r->grade!='P' && *r->grade!='R') ||
            (i && strcmp(p->targets[i-1].row.id,r->id)>=0)) return false;
        char item[144],json[MMPreviewCapacity],fingerprint[65];
        if (!MMPreviewTarget(t,p->exclusionsHash,json,fingerprint)) return false;
        snprintf(item,sizeof item,"%s{\"fingerprint\":\"%s\",\"id\":\"%s\"}",i ? "," : "",fingerprint,r->id);
        if (strlcat(targets,item,sizeof targets)>=sizeof targets) return false;
    }
    int len=snprintf(canonical,sizeof canonical,
        "{\"expiresAt\":%llu,\"host\":\"%s\",\"mode\":\"%s\",\"policyVersion\":1,\"run\":\"%s\","
        "\"targets\":[%s],\"uid\":%u}",p->expires,p->host,p->mode,p->run,targets,p->uid);
    if (len<0 || len>=(int)sizeof canonical || memcmp(p->canonical,canonical,len+1)) return false;
    MMHash(canonical,len,hash);
    if (memcmp(hash,p->hash,65) || strncmp(hash,p->id,32) || p->id[32]) return false;
    MMDelivery *slot=NULL;
    for (unsigned i=0;i<32;i++) {
        if (!strcmp(plans[i].id,p->id)) return true;
        if (plans[i].expires<=now) slot=plans+i;
    }
    if (!slot) return false;
    memcpy(slot,p,MMDeliveryHeader+p->count*sizeof(MMTarget));
    return true;
}

// Called under mutex. Offset pages only traverse the requested open roots.
// A point read never competes with failed undo attempts for a job page.
static NSData *returnPage(const MMDelivery *p) {
    if (blocked) return [NSJSONSerialization dataWithJSONObject:@{
        @"rows":@[], @"reason":parentUnverified ? @"daemon_unverified" : @"reconcile_blocked"
    } options:0 error:NULL];
    if (!returnRevision) returnRevision=NSUUID.UUID.UUIDString;
    NSMutableArray *rows=[NSMutableArray array];
    NSString *filter=*p->filter ? @(p->filter) : nil;
    NSUInteger count=filter ? ([openIDs containsObject:filter] ? 1 : 0) : openIDs.count;
    uint64_t cursor=p->cursor;
    while (cursor<count && rows.count<p->limit) {
        NSString *rid=filter ?: openIDs[count-1-cursor];
        NSString *job=returnJobs[rid], *mode=@"reversible";
        if (!job) {
            MMReceipt r;
            if (!MMLegacyReceipt(&actor,rid.UTF8String,&r)) return nil;
            job=@(r.job);
            mode=@"migration";
        }
        [rows addObject:@{@"rid":rid, @"jobId":job, @"mode":mode, @"status":@"done", @"canRestore":@YES}];
        cursor++;
    }
    return [NSJSONSerialization dataWithJSONObject:@{@"rows":rows, @"revision":returnRevision,
        @"nextCursor":cursor<count ? @(cursor) : NSNull.null} options:0 error:NULL];
}

static bool bridge(void) {
    MMDelivery *p=&incoming;
    if (!MMTransfer(3,p,MMDeliveryHeader,false) || p->count>64 || p->uid!=getuid() ||
        !MMToken(p->host,32) || !MMToken(p->run,32) || p->filter[64] || p->mode[11] || p->limit>100 ||
        (*p->filter && !MMToken(p->filter,64)) ||
        !MMTransfer(3,p->targets,p->count*sizeof(MMTarget),false)) return false;
    if (!*actor.run) {
        if (MMPulseReadFile(actor.dir,p->host,time(NULL),&pulse)==MMInvalidPulse || strcmp(p->run,pulse.run)) return false;
        strcpy(actor.host,p->host);
        strcpy(actor.run,p->run);
        requests=[NSMutableDictionary dictionary];
        openIDs=[NSMutableOrderedSet orderedSet];
        returnJobs=[NSMutableDictionary dictionary];
        actor.publish=progress;
        // A late enrollment cannot activate an actor that skipped recovery.
        // Restart the pair to recheck the parent and reconcile a fresh run.
        parentUnverified=!MMVerifiedParent(&actor,getppid());
        if (parentUnverified)
            fputs("minmacs-act: daemon_unverified, read-only until enrollment and daemon restart\n",stderr);
        if (!parentUnverified && !MMStudioStop(&actor)) {
            actor.returns=MMPrivateDir(actor.dir,"returns",true);
            bool journal=MMJournalOpen(&actor.journal,actor.dir);
            blocked=!journal || actor.returns<0 || !MMReconcile(&actor) || !MMLegacyCheck(&actor);
            if (!blocked) journalFull=!MMJournalCheck(&actor.journal,6);
            if (!blocked) {
                for (size_t i=actor.legacyCount;i>0;i--) {
                    MMEntry *e=actor.legacy+i-1;
                    if (e->open && !strcmp(e->rid,e->root)) [openIDs addObject:@(e->rid)];
                }
                for (unsigned i=0;i<actor.journal.count;i++) publish(actor.journal.records+i);
            }
        } else blocked=true;
    }
    if (strcmp(actor.run,p->run) || strcmp(actor.host,p->host) || !acceptPlan(p)) return false;
    static const char *states[]={"pending_approval","prepared","isolated","committing","done","failed",
                                 "partial","unknown","restoring","restored"};
    char out[61000]="";
    uint32_t n=0;
    pthread_mutex_lock(&mutex);
    if (!p->count && !strcmp(p->mode,"returns")) {
        NSData *page=returnPage(p);
        pthread_mutex_unlock(&mutex);
        if (!page || page.length>=sizeof out) return false;
        n=(uint32_t)page.length;
        return MMTransfer(3,&n,sizeof n,true) && MMTransfer(3,(void *)page.bytes,n,true);
    }
    unsigned offset=0,limit=p->limit;
    if (!p->count && blocked && (!*p->filter || !strcmp(p->filter,"actor")))
        n=snprintf(out,sizeof out,"{\"id\":\"actor\",\"reason\":\"%s\"}",
                   parentUnverified ? "daemon_unverified" : "reconcile_blocked");
    // Enumerate imported roots separately, without evicting jobs or
    // allocating one operational receipt for every legacy record.
    for (size_t i=0; !p->count && i<jobCount+actor.legacyCount && limit && n<sizeof out-1024;i++) {
        MMReceipt imported,*r;
        if (i<jobCount) r=jobs+jobCount-i-1;
        else {
            MMEntry *e=actor.legacy+(i-jobCount);
            if (!e->open || strcmp(e->rid,e->root) || !MMLegacyReceipt(&actor,e->rid,&imported)) continue;
            r=&imported;
        }
        if (*p->filter && strcmp(p->filter,r->job) && strcmp(p->filter,r->rid) && strcmp(p->filter,r->request)) continue;
        if (offset++<p->cursor) continue;
        limit--;
        n+=snprintf(out+n,sizeof out-n,"%s{\"id\":\"%s\",\"jobId\":\"%s\",\"rid\":\"%s\",\"mode\":\"%s\","
            "\"status\":\"%s\",\"outcome\":\"%s\",\"reason\":\"%s\",\"ts\":%llu,\"beforeBytes\":%llu,"
            "\"afterBytes\":%llu,\"requestId\":\"%s\",\"canRestore\":%s}",n ? "," : "",r->job,r->job,r->rid,r->mode,
            states[r->stage],r->stage==MMDone && r->permanentConsent==1 && !strcmp(r->mode,"permanent") ?
                "deleted" : states[r->stage],r->reason,r->ts,r->beforeBytes,r->afterBytes,r->request,r->canRestore?"true":"false");
    }
    pthread_mutex_unlock(&mutex);
    return MMTransfer(3,&n,sizeof n,true) && MMTransfer(3,out,n,true);
}

typedef struct {
    int fd;
    uint64_t deadline;
    uint32_t need,used;
    char frame[65541];
    MMPeer peer;
    bool allowed;
} Client;

static bool advance(Client *c) {
    ssize_t n=read(c->fd,c->frame+c->used,c->need-c->used);
    if (n<=0) return n<0 && (errno==EAGAIN || errno==EINTR);
    c->used+=n;
    if (c->used<c->need) return true;
    if (c->need==4) {
        uint32_t size;
        memcpy(&size,c->frame,4);
        if (!ntohl(size) || ntohl(size)>65536) return false;
        c->need+=ntohl(size);
        return true;
    }
    Request q={0};
    char job[33],reply[1024],result[128]="null",error[80]="null";
    bool valid=parse(c->frame+4,c->need-4,actor.host,&q);
    pthread_mutex_lock(&mutex);
    const char *why=!c->allowed ? "denied" : !valid ? "invalid" : submit(&q,c->peer,job);
    pthread_mutex_unlock(&mutex);
    if (why) snprintf(error,sizeof error,"\"%s\"",why);
    else snprintf(result,sizeof result,"{\"jobId\":\"%s\",\"status\":\"pending_approval\"}",job);
    int len=snprintf(reply+4,sizeof reply-4,"{\"v\":1,\"id\":%s,\"run\":\"%s\",\"seq\":%llu,"
        "\"ok\":%s,\"result\":%s,\"error\":%s}",*q.id?q.id:"null",actor.run,pulse.seq,why?"false":"true",result,error);
    uint32_t size=htonl(len);
    memcpy(reply,&size,4);
    c->need=4; c->used=0; c->deadline=MMNow()+5;
    return write(c->fd,reply,len+4)==len+4;
}

static int serve(void) {
    char expected[PATH_MAX],parent[PATH_MAX];
#ifdef MM_TEST_MODE
    const char *daemon="minmacsd-test";
#else
    const char *daemon="minmacsd";
#endif
    if (!MMExecutable(expected,daemon) || !proc_pidpath(getppid(),parent,sizeof parent) ||
        strcmp(expected,parent) || fcntl(3,F_SETFD,FD_CLOEXEC)) return 77;
    struct sockaddr_un addr={.sun_family=AF_UNIX,.sun_len=sizeof addr};
    const char *name="act.sock";
    if (strlen(actor.root)+sizeof "/v2/act.sock">sizeof addr.sun_path || fchdir(actor.dir) ||
        !MMPrivateFile(actor.dir,name,S_IFSOCK,true) || (unlinkat(actor.dir,name,0) && errno!=ENOENT)) return 73;
    strcpy(addr.sun_path,name);
    if (!bridge()) return 71;
    int listener=socket(AF_UNIX,SOCK_STREAM,0);
    if (listener<0 || fcntl(listener,F_SETFD,FD_CLOEXEC) || bind(listener,(struct sockaddr *)&addr,sizeof addr) ||
        fchmodat(actor.dir,name,0600,AT_SYMLINK_NOFOLLOW) || !MMPrivateFile(actor.dir,name,S_IFSOCK,false) ||
        listen(listener,16)) return 71;
    pthread_t thread;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr,8*1024*1024);
    if (pthread_create(&thread,&attr,worker,NULL)) return 71;
    pthread_attr_destroy(&attr);
    static Client clients[16];
    struct pollfd fds[18]={{.fd=3,.events=POLLIN},{.fd=listener,.events=POLLIN}};
    for (int i=2;i<18;i++) fds[i].fd=-1;
    for (;;) @autoreleasepool {
        if (poll(fds,18,1000)<0) { if (errno==EINTR) continue; break; }
        if (fds[0].revents && !bridge()) break;
        for (int i=2;i<18;i++) {
            Client *c=clients+i-2;
            if (fds[i].fd>=0 && (MMNow()>=c->deadline || (fds[i].revents && !advance(c)))) {
                close(c->fd); fds[i].fd=-1;
            }
        }
        if (fds[1].revents) {
            int fd=accept(listener,NULL,NULL),i=2;
            if (fd<0) continue;
            while (i<18 && fds[i].fd>=0) i++;
            if (i==18 || fcntl(fd,F_SETFD,FD_CLOEXEC) || fcntl(fd,F_SETFL,O_NONBLOCK)) { close(fd); continue; }
            Client *c=clients+i-2;
            c->fd=fd; c->deadline=MMNow()+5; c->used=0; c->need=4;
            c->allowed=MMAuthenticate(&actor,fd,&c->peer);
            fds[i]=(struct pollfd){.fd=fd,.events=POLLIN};
        }
    }
    pthread_mutex_lock(&mutex);
    quit=true;
    pthread_cond_signal(&wake);
    pthread_mutex_unlock(&mutex);
    pthread_join(thread,NULL);
    return 0;
}

int main(int argc,char **argv) {
    umask(077);
    if (argc<2 || (strcmp(argv[1],"serve") && strcmp(argv[1],"migrate"))) return 64;
#ifdef MM_TEST_MODE
    for (int i=2;i<argc;i++) {
        if (!strcmp(argv[i],"--studio-stop")) actor.stop=true;
        else if (i+1>=argc) return 64;
        else if (!strcmp(argv[i],"--test-cdhash-file")) actor.allow=argv[++i];
        else if (!strcmp(argv[i],"--test-la-decision")) actor.decision=argv[++i];
        else if (!strcmp(argv[i],"--fault")) MMFault=argv[++i];
        else if (!strcmp(argv[i],"--quarantine-root")) actor.quarantine=argv[++i];
        else if (!strcmp(argv[i],"--root")) {
            if (strlcpy(actor.root,argv[++i],PATH_MAX)>=PATH_MAX) return 64;
        } else return 64;
    }
#else
    if (argc!=2) return 64;
#endif
    signal(SIGPIPE,SIG_IGN);
    @autoreleasepool {
        actor.migrating=!strcmp(argv[1],"migrate");
        if (!MMActorOpen(&actor)) return 73;
        if (actor.migrating) return MMMigrateV2(&actor) ? 0 : 74;
#ifdef MM_TEST_MODE
        MMFaultDir=actor.dir;
#endif
        return serve();
    }
}
#endif
