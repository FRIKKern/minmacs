#pragma once
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <mach/message.h>
#include <stdio.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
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
static bool MMAllowedCode(const char *fixturePath,const char *identifier,const char *arch,const char *hash) {
    const char *path="/Library/Application Support/no.guerrilla.minmacs/allowed-cdhashes.json";
    uid_t owner=0;
    bool fixture=false;
#ifdef MM_TEST_MODE
    if (fixturePath) { path=fixturePath; owner=getuid(); fixture=true; }
#else
    (void)fixturePath;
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

static bool MMVerifyCode(pid_t pid, NSDictionary *attrs, NSString *expected,
                         const char *fixturePath, char cdhash[41]) {
    struct proc_archinfo cpu;
    if (pid<=1 || proc_pidinfo(pid,PROC_PIDARCHINFO,0,&cpu,sizeof cpu)!=sizeof cpu) return false;
    const char *arch=cpu.p_cputype==CPU_TYPE_ARM64 ? "arm64" :
                     cpu.p_cputype==CPU_TYPE_X86_64 ? "x86_64" : NULL;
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
    if (!flags || ![identifier isEqual:expected] || cd.length!=20) return false;
#ifndef MM_TEST_MODE
    NSDictionary *rights=signing[(__bridge id)kSecCodeInfoEntitlementsDict];
    if (!(flags.unsignedIntValue & kSecCodeSignatureRuntime) ||
        [rights[@"com.apple.security.get-task-allow"] boolValue] || [rights[@"get-task-allow"] boolValue] ||
        [rights[@"com.apple.security.cs.disable-library-validation"] boolValue] ||
        [rights[@"com.apple.security.cs.allow-dyld-environment-variables"] boolValue]) return false;
#endif
    const unsigned char *bytes=cd.bytes;
    for (unsigned i=0;i<20;i++) snprintf(cdhash+2*i,3,"%02x",bytes[i]);
    return MMAllowedCode(fixturePath,identifier.UTF8String,arch,cdhash);
}

static bool MMVerifyPeer(int fd, NSString *expected, const char *fixturePath,
                         audit_token_t *audit, char cdhash[41]) {
    uid_t uid;
    gid_t gid;
    socklen_t n=sizeof *audit;
    if (getpeereid(fd,&uid,&gid) || uid!=getuid() ||
        getsockopt(fd,SOL_LOCAL,LOCAL_PEERTOKEN,audit,&n) || n!=sizeof *audit) return false;
    NSData *token=[NSData dataWithBytes:audit length:n];
    return MMVerifyCode((pid_t)audit->val[5],@{(__bridge id)kSecGuestAttributeAudit:token},
                        expected,fixturePath,cdhash);
}
