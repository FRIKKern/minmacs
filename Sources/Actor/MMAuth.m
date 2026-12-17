#ifdef MM_ACTOR_BUILD
#define __STDC_WANT_LIB_EXT1__ 1
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <LocalAuthentication/LocalAuthentication.h>
#include "MMAuth.h"
#include "Probe/MMFields.h"
#include <errno.h>
#include <libproc.h>
#include <sys/socket.h>
#include <sys/un.h>

// macOS 14 and 15 expose this XNU flavor only in sys/proc_info_private.h.
// Keep the same proc_pidinfo query and exact response-size check on older SDKs.
#ifndef PROC_PIDARCHINFO
#define PROC_PIDARCHINFO 19
struct proc_archinfo {
    cpu_type_t p_cputype;
    cpu_subtype_t p_cpusubtype;
};
#endif

// The list is an array of exact {identifier, arch, cdhash} records.
// Parse the literal token subset, including duplicate-key rejection.
static bool allowed(MMActor *a,const char *identifier,const char *arch,const char *hash) {
    const char *path="/Library/Application Support/no.guerrilla.minmacs/allowed-cdhashes.json";
    uid_t owner=0;
    bool fixture=false;
#ifdef MM_TEST_MODE
    if (a->allow) { path=a->allow; owner=getuid(); fixture=true; }
#else
    (void)a;
#endif
    int fd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW_ANY|O_NONBLOCK);
    if (fd<0) return false;
    char buf[65537];
    struct stat st;
    bool valid=!fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_nlink==1 && st.st_uid==owner &&
        !(st.st_mode&022) && (fixture || (!st.st_gid && (st.st_mode&07777)==0644)) &&
        st.st_size>0 && st.st_size<(off_t)sizeof buf && read(fd,buf,sizeof buf)==st.st_size &&
        !memchr(buf,0,st.st_size);
    close(fd);
    if (!valid) return false;
    buf[st.st_size]=0;
    const char *ws=" \n\r\t";
    char *s=buf+strspn(buf,ws);
    if (*s++!='[') return false;
    bool found=false;
    for (;;) {
        s+=strspn(s,ws);
        char *end=strchr(s,'}');
        if (!end) return false;
        char ident[256],cpu[16],cd[41],save=end[1];
        end[1]=0;
        MMField fields[]={MMText(identifier,ident),MMText(arch,cpu),MMText(cdhash,cd)};
        if (!MMParse(s,fields) || !*ident || strlen(cd)!=40 || strspn(cd,"0123456789abcdef")!=40 ||
            (strcmp(cpu,"arm64") && strcmp(cpu,"x86_64"))) return false;
        found|=!strcmp(ident,identifier) && !strcmp(cpu,arch) && !strcmp(cd,hash);
        end[1]=save;
        s=end+1; s+=strspn(s,ws);
        if (*s==']') return found && !s[1+strspn(s+1,ws)];
        if (*s++!=',') return false;
    }
}

bool MMAuthenticate(MMActor *a,int fd,MMPeer *peer) {
    uid_t uid;
    gid_t gid;
    socklen_t n=sizeof peer->audit;
    if (getpeereid(fd,&uid,&gid) || uid!=getuid() ||
        getsockopt(fd,SOL_LOCAL,LOCAL_PEERTOKEN,&peer->audit,&n) || n!=sizeof peer->audit) return false;
    struct proc_archinfo cpu;
    pid_t pid=(pid_t)peer->audit.val[5];
    if (pid<=1 || proc_pidinfo(pid,PROC_PIDARCHINFO,0,&cpu,sizeof cpu)!=sizeof cpu) return false;
    const char *arch=cpu.p_cputype==CPU_TYPE_ARM64 ? "arm64" :
                     cpu.p_cputype==CPU_TYPE_X86_64 ? "x86_64" : NULL;
    NSData *token=[NSData dataWithBytes:&peer->audit length:n];
    NSDictionary *attrs=@{(__bridge id)kSecGuestAttributeAudit:token};
    SecCodeRef guest=NULL;
    if (!arch || SecCodeCopyGuestWithAttributes(NULL,(__bridge CFDictionaryRef)attrs,kSecCSDefaultFlags,&guest))
        return false;
    CFDictionaryRef info=NULL;
    bool valid=!SecCodeCheckValidity(guest,kSecCSDefaultFlags,NULL) &&
        !SecCodeCopySigningInformation(guest,kSecCSSigningInformation,&info);
    CFRelease(guest);
    if (!valid) return false;
    NSDictionary *signing=CFBridgingRelease(info);
    NSString *identifier=signing[(__bridge id)kSecCodeInfoIdentifier];
    NSData *cd=signing[(__bridge id)kSecCodeInfoUnique];
    NSNumber *flags=signing[(__bridge id)kSecCodeInfoFlags];
    if (!flags || !identifier.length || cd.length!=20) return false;
#ifndef MM_TEST_MODE
    NSDictionary *rights=signing[(__bridge id)kSecCodeInfoEntitlementsDict];
    if (!(flags.unsignedIntValue & kSecCodeSignatureRuntime) ||
        [rights[@"com.apple.security.get-task-allow"] boolValue] || [rights[@"get-task-allow"] boolValue] ||
        [rights[@"com.apple.security.cs.disable-library-validation"] boolValue] ||
        [rights[@"com.apple.security.cs.allow-dyld-environment-variables"] boolValue]) return false;
#endif
    const unsigned char *bytes=cd.bytes;
    for (unsigned i=0;i<20;i++) snprintf(peer->cdhash+2*i,3,"%02x",bytes[i]);
    return allowed(a,identifier.UTF8String,arch,peer->cdhash);
}

#ifdef MM_TEST_MODE
bool MMApprovalDelay(const char *decision,bool *approve,unsigned *milliseconds) {
    const char yes[]="delay_approve:",no[]="delay_cancel:";
    bool accept=!strncmp(decision,yes,sizeof yes-1);
    if (!accept && strncmp(decision,no,sizeof no-1)) return false;
    const char *digits=decision+(accept ? sizeof yes-1 : sizeof no-1);
    if (*digits<'0' || *digits>'9') return false;
    char *end;
    errno=0;
    unsigned long value=strtoul(digits,&end,10);
    if (errno || *end || value>300000) return false;
    *milliseconds=(unsigned)value;
    *approve=accept;
    return true;
}
#endif

// Present the whole list in bounded pages before creating an LAContext.
// Reject ambiguous names and oversized entries instead of eliding a path.
NSArray<NSString *> *MMApprovalPages(const MMApproval *b) {
    if (strcmp(b->mode,"permanent") || b->count<2 || b->count>64 || *b->rid) return nil;
    NSMutableArray *pages=[NSMutableArray array];
    NSMutableString *page=[NSMutableString string];
    NSMutableCharacterSet *unsafe=[NSCharacterSet.controlCharacterSet mutableCopy];
    [unsafe formUnionWithCharacterSet:NSCharacterSet.newlineCharacterSet];
    for (unsigned i=0;i<b->count;i++) {
        NSString *path=[NSString stringWithUTF8String:b->targets[i].path];
        NSString *output=[NSString stringWithUTF8String:b->targets[i].output];
        if (![path hasPrefix:@"/"] || [path rangeOfCharacterFromSet:unsafe].location!=NSNotFound ||
            !output || (output.length && (b->targets[i].producer ||
            (![output isEqual:@"node_modules"] && ![output isEqual:@"target"])))) return nil;
        NSString *line=[NSString stringWithFormat:@"%u. %@ %@",i+1,b->targets[i].producer ? @"P2" : @"P1",path];
        if (output.length) line=[line stringByAppendingFormat:@"\n    P2 %@/%@",path,output];
        if (line.length>320) return nil;
        if (page.length && page.length+1+line.length>320) {
            [pages addObject:page];
            page=[NSMutableString string];
        }
        if (page.length) [page appendString:@"\n"];
        [page appendString:line];
    }
    [pages addObject:page];
    for (NSUInteger i=0;i<pages.count;i++)
        pages[i]=[NSString stringWithFormat:@"permanent · cannot be undone\nPlan %.12s · %lu of %lu\n%@",
                  b->hash,(unsigned long)i+1,(unsigned long)pages.count,pages[i]];
    return pages;
}

static bool evaluate(MMActor *a,const MMApproval *b) {
    if (!strcmp(b->mode,"permanent")) {
        NSArray<NSString *> *pages=MMApprovalPages(b);
        if (!pages.count) return false;
#ifdef MM_TEST_MODE
        if (MMFault && !strcmp(MMFault,"reviewed")) {
            if (!MMWriteNew(a->dir,"review-ready","",0)) return false;
            for (unsigned i=0;i<1000 && MMAbsent(a->dir,"continue");i++) usleep(10000);
            if (MMAbsent(a->dir,"continue")) return false;
        }
#else
        for (NSUInteger i=0;i<pages.count;i++) {
            uint64_t now=MMNow();
            if (now>=b->expires || MMStudioStop(a)) return false;
            CFOptionFlags response=kCFUserNotificationCancelResponse;
            if (CFUserNotificationDisplayAlert(b->expires-now,kCFUserNotificationCautionAlertLevel,
                NULL,NULL,NULL,CFSTR("MinMacs · Fix Everything"),(__bridge CFStringRef)pages[i],CFSTR("Cancel"),
                i+1==pages.count ? CFSTR("Continue to authentication") : CFSTR("Next"),NULL,&response) ||
                response!=kCFUserNotificationAlternateResponse) return false;
        }
        if (MMNow()>=b->expires || MMStudioStop(a)) return false;
#endif
    }
#ifdef MM_TEST_MODE
    const char *d=a->decision;
    if (!d) return false;
    unsigned delay;
    bool approve;
    if (MMApprovalDelay(d,&approve,&delay)) {
        [NSThread sleepForTimeInterval:delay/1000.0];
        return approve;
    }
    return !strcmp(d,"approve");
#else
    LAContext *context=[[LAContext alloc] init];
    if (![context canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:nil]) return false;
    NSString *reason=[NSString stringWithFormat:@"MinMacs on %s · %u targets · %s · %.12s",
        a->host,b->count,!strcmp(b->mode,"permanent") ? "permanent · cannot be undone" : b->mode,*b->rid ? b->rid : b->hash];
    dispatch_semaphore_t done=dispatch_semaphore_create(0);
    __block BOOL success=NO;
    [context evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:reason
                      reply:^(BOOL ok,NSError *error) {
        success=ok && !error;
        dispatch_semaphore_signal(done);
    }];
    uint64_t now=MMNow();
    bool ok=now<b->expires && !dispatch_semaphore_wait(done,
        dispatch_time(DISPATCH_TIME_NOW,(int64_t)(b->expires-now)*NSEC_PER_SEC)) && success;
    [context invalidate];
    return ok;
#endif
}

static uint64_t nowForApproval(MMActor *a) {
#ifdef MM_TEST_MODE
    if (a->clock) return a->clock();
#else
    (void)a;
#endif
    return MMNow();
}

bool MMApprove(MMActor *a,MMApproval *binding) {
    uint64_t before=nowForApproval(a);
    if (binding->monoApprovedAt || before<binding->started || before-binding->started>=300 ||
        before>=binding->expires || MMStudioStop(a)) return false;
    arc4random_buf(binding->challenge,sizeof binding->challenge);
    MMApproval expected=*binding;
    bool ok=evaluate(a,&expected);
    uint64_t now=nowForApproval(a);
    ok=ok && !memcmp(binding,&expected,sizeof expected) && now>=before &&
        now-binding->started<300 && now<binding->expires && !MMStudioStop(a);
    binding->monoApprovedAt=now ? now : 1;
    memset_s(expected.challenge,sizeof expected.challenge,0,sizeof expected.challenge);
    memset_s(binding->challenge,sizeof binding->challenge,0,sizeof binding->challenge);
    return ok;
}
#endif
#if defined(MM_ACTOR_BUILD) && !defined(MM_TEST_MODE)
#include <sys/mount.h>

static bool internal(const char *path) {
    NSURL *url=[NSURL fileURLWithFileSystemRepresentation:path isDirectory:YES relativeToURL:nil];
    NSNumber *value=nil;
    return [url getResourceValue:&value forKey:NSURLVolumeIsInternalKey error:nil] && value.boolValue;
}

// Additional internal volumes must be explicitly enrolled by root.
// Match both an exact mount name and APFS UUID. Never probe a mount
// that is not listed, or follow a link to locate one.
bool MMVolumePolicy(MMActor *a) {
    if (!internal(a->home)) return false;
    const char *file="/Library/Application Support/no.guerrilla.minmacs/allowed-volumes.json";
    int fd=open(file,O_RDONLY|O_CLOEXEC|O_NOFOLLOW_ANY|O_NONBLOCK);
    if (fd<0) return errno==ENOENT;
    struct stat st;
    char bytes[16384];
    bool ok=!fstat(fd,&st) && S_ISREG(st.st_mode) && !st.st_uid && !st.st_gid && st.st_nlink==1 &&
        (st.st_mode&07777)==0644 && st.st_size>0 && st.st_size<(off_t)sizeof bytes &&
        read(fd,bytes,sizeof bytes)==st.st_size;
    close(fd);
    if (!ok) return false;
    NSData *data=[NSData dataWithBytes:bytes length:st.st_size];
    NSArray *list=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![list isKindOfClass:NSArray.class] || list.count>16) return false;
    for (NSDictionary *entry in list) {
        if (![entry isKindOfClass:NSDictionary.class] || entry.count!=2 ||
            ![entry[@"name"] isKindOfClass:NSString.class] || ![entry[@"uuid"] isKindOfClass:NSString.class]) return false;
        const char *name=[entry[@"name"] UTF8String];
        if (!MMName(name) || !strcasecmp(name,"SATECHI")) return false;
        MMAllowedVolume *v=a->extra+a->volumes;
        snprintf(v->root,sizeof v->root,"/Volumes/%s",name);
        v->fd=open(v->root,O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC);
        struct statfs fs;
        if (v->fd<0 || fstatfs(v->fd,&fs) || strcmp(fs.f_mntonname,v->root) ||
            !internal(v->root) || !MMVolume(v->fd,v->uuid) || ![entry[@"uuid"] isEqual:@(v->uuid)] ||
            fstat(v->fd,&st)) return false;
        v->dev=st.st_dev;
        a->volumes++;
    }
    return true;
}
#endif
