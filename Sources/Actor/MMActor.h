#pragma once
#include "MMChannel.h"
#include "Core/V2/MMState.h"
#include "Core/V2/MMPulse.h"
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef enum { MMPrepared=1, MMIsolated, MMCommitting, MMDone, MMFailed, MMPartial,
               MMUnknown, MMRestoring, MMRestored } MMStage;
typedef struct {
    uint32_t crc, stage;
    uint64_t serial, ts, beforeBytes, afterBytes;
    char rid[65], job[33], request[65];
    // Permanent plans already bind mode and ID in the canonical hash.
    union { char payload[65], planHash[65]; };
    char manifest[65], reason[48], mode[12], host[33];
    bool canRestore;
    uint8_t permanentConsent;
    char kind;
} MMReceipt;
_Static_assert(sizeof(MMReceipt)==432,"preserve M3a journal stride");

typedef struct {
    int dir;
    unsigned count, sizes[6];
    uint64_t serial;
    MMReceipt *records, **byRid;
    bool blocked;
} MMJournal;

typedef struct {
    char root[PATH_MAX],uuid[37];
    dev_t dev;
    int fd;
} MMAllowedVolume;

typedef struct {
    int dir, supportFD, homeFD, returns, lock, repo;
    void (*publish)(const MMReceipt *);
    char root[PATH_MAX], home[PATH_MAX], host[33], run[33], volume[37];
    dev_t dev;
    bool migrating;
    MMAllowedVolume extra[16];
    unsigned volumes;
    MMJournal journal;
    MMRemovedRegistration removed[64];
    unsigned removedCount;
    MMPulse approvalPulse;
    struct MMLegacyIndex *legacy;
    size_t legacyCount;
#ifdef MM_TEST_MODE
    const char *allow, *decision, *quarantine;
    bool stop;
    uint64_t (*clock)(void);
#endif
} MMActor;

typedef struct {
    uint64_t dev, ino, files, bytes, parent, adminParent;
    char rid[65], host[33], path[PATH_MAX], source[PATH_MAX], admin[PATH_MAX],
         digest[65], gitDigest[65], bundle[65], head[65], branch[PATH_MAX], kind;
} MMManifest;

typedef struct {
    int queue, watches[3];
    struct stat watched[3];
    MMProbe probe;
} MMActFacts;

static inline uint64_t MMNow(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC)/1000000000; }
static inline bool MMName(const char *s) { return MMToken(s,64) && strcmp(s,".") && strcmp(s,".."); }
bool MMFullSyncFile(int fd);
bool MMSyncDir(int fd);
#ifdef MM_TEST_MODE
extern const char *MMFault;
extern int MMFaultDir;
void MMCrash(const char *step);
#else
#define MMCrash(step) ((void)0)
#endif
uint32_t MMCRC(const void *data, size_t length);
bool MMWriteNew(int dir, const char *name, const void *data, size_t size);
int MMPrivateDir(int parent, const char *name, bool create);
bool MMJournalOpen(MMJournal *j, int dir);
bool MMJournalCheck(MMJournal *j, unsigned reserve);
bool MMRecord(MMJournal *j, MMReceipt *r, MMStage stage, const char *reason);
MMReceipt *MMLatest(MMJournal *j, const char *rid);
bool MMStudioStop(const MMActor *a);
bool MMActorOpen(MMActor *a);
bool MMVolume(int fd, char uuid[37]);
bool MMVolumePolicy(MMActor *a);
int MMRemovalWallWhyNot(const MMActor *a, const char *path, char leaf[NAME_MAX+1]);
bool MMMustKeep(MMActor *a, const MMTarget *t, MMActFacts *facts);
bool MMRecheckTree(MMActor *a,const MMTarget *t,MMActFacts *f,const MMGitProof *original);
bool MMUnchanged(MMActFacts *f);
void MMEndFacts(MMActFacts *f);
bool MMDigest(int parent, const char *name, char digest[65], uint64_t *files, uint64_t *bytes, bool sync);
bool MMRunAction(MMActor *a, const MMTarget *t, MMReceipt *r, uint64_t expires);
bool MMRemovalApply(MMActor *a,const MMTarget *t,MMReceipt *r,uint64_t expires,
                    MMActFacts *f,int parent,const char *leaf);
typedef struct {
    char common[PATH_MAX];
    uint64_t dev, ino;
} MMRepository;
bool MMRepositoryBind(MMActor *a,const char *common,MMRepository *binding);
bool MMRepositoryLock(MMActor *a,const MMRepository *binding);
void MMRepositoryUnlock(MMActor *a);
bool MMReservation(MMActor *a,const char *id,const char *owner,const char *release);
bool MMSaveWorktree(MMActor *a,const MMTarget *t,MMReceipt *r,const MMGitProof *proof,
                    int parent,const char *leaf,const char *registration);
void MMForgetWorktree(MMActor *a,const MMReceipt *r);
bool MMWorktreeWitness(MMActor *a,const MMReceipt *r);
bool MMRecoverWorktree(MMActor *a,MMReceipt *r);
bool MMQuarantine(MMActor *a,const MMTarget *t,MMReceipt *r,uint64_t expires,
                  MMActFacts *f,int parent,const char *leaf);
bool MMQuarantineRecover(MMActor *a,MMReceipt *r,int q);
int MMQuarantineRoot(MMActor *a,dev_t dev,bool create);
bool MMFreeBytes(int fd,uint64_t *bytes);
bool MMCurrent(MMActor *a,const MMTarget *t,uint64_t expires);
bool MMInventoryHash(int parent,const char *leaf,const char *skip,char digest[65]);
bool MMTrash(MMActor *a, const char *path, char result[PATH_MAX]);
bool MMReadManifest(MMActor *a, const MMReceipt *r, MMManifest *m);
bool MMRestore(MMActor *a, MMReceipt *r);
bool MMRemovalPutBack(MMActor *a, MMReceipt *r, int from, const char *name);
bool MMReconcile(MMActor *a);
bool MMMigrateV2(MMActor *a);
bool MMLegacyCheck(MMActor *a);
bool MMLegacyRestore(MMActor *a, MMReceipt *r);
bool MMInterrupted(MMActor *a,MMReceipt *r);
bool MMLegacyLookup(const MMActor *a,const MMReceipt *r);
bool MMLegacyReceipt(const MMActor *a,const char *rid,MMReceipt *r);
void MMLegacyClosed(MMActor *a,const MMReceipt *r);
#define MMPlanName "migrate-plan.ndjson"
bool MMLegacyInterrupted(MMActor *a,MMReceipt *r);
