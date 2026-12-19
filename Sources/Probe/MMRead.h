#pragma once
#include "MMProbe.h"
#include <limits.h>
#include <sys/stat.h>

typedef struct {
    char owner[65], release[65], head[65], branch[PATH_MAX], metadata[65], afterRemoval[65], receipt[65], ancestors[65];
} MMGitProof;

// Only completed removals from the current serial plan. Both digests
// come from one walk, differing by exactly one registration.
typedef struct {
    const char *common, *registration;
    char before[65], after[65];
} MMRemovedRegistration;

typedef struct {
    MMGitProof proof;
    const MMRemovedRegistration *removed;
    unsigned removedCount;
    char outputDir[48];
    char home[PATH_MAX], support[PATH_MAX], host[33], git[PATH_MAX], registry[PATH_MAX];
    char select[33];
    int homeFD, supportFD;
    dev_t dev;
    bool foreground, outputTargets;
    uint64_t gitDev, gitIno;
    // Optional local observer, including excluded links and unregistered roots.
    void (*observePath)(const char *id,const char *path);
    MMReply reply;
} MMProbe;

bool MMStartupVolumes(void);
int MMStartupDir(const char *path);
int MMRegular(int dir, const char *name, dev_t dev);
int MMDir(int parent, const char *relative, dev_t dev);
bool MMRead(int dir, const char *name, char *out, size_t cap);
bool MMAbsent(int dir, const char *name);
int MMRun(char *argv[], char *out, size_t cap);
#ifdef MM_ACTOR_BUILD
bool MMRunObserved(char *argv[],int host,int repo,uint64_t deadline,void (*overtime)(void *),void *context);
#endif
int MMRunTimed(char *argv[], char *out, size_t cap, unsigned timeoutMS);
MMRow *MMAdd(MMProbe *p, const char *kind, const char *id, const char *owner);
bool MMGitMetadata(MMProbe *p,int common,const char *registration,char hash[65],char after[65]);
bool MMGitRecoverySafe(MMProbe *p,int common);
void MMMeasure(MMProbe *p, int dir, MMRow *row, char hash[65]);
typedef void (*MMVisit)(MMProbe *p, MMRow *row, int dir, const char *path);
void MMDiscover(MMProbe *p, MMVisit visit);
bool MMHomePath(const MMProbe *p, const char *path);
bool MMGitPathsForTree(const MMProbe *p, int tree, char admin[PATH_MAX], char common[PATH_MAX]);
void MMOwners(MMProbe *p, unsigned slice);
void MMGitCheck(MMProbe *p, MMRow *row, int dir, const char *path);
bool MMGitIdentity(MMProbe *p);
bool MMGitBinary(MMProbe *p);
void MMStaged(MMProbe *p);
void MMPorts(MMProbe *p);
bool MMRegistryHas(MMProbe *p, const char *kind, const char *key);
