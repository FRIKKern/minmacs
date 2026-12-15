#pragma once
#include "MMProbe.h"
#include <limits.h>
#include <sys/stat.h>

typedef struct {
    char home[PATH_MAX], support[PATH_MAX], host[33], git[PATH_MAX], registry[PATH_MAX];
    char select[33];
    int homeFD, supportFD;
    dev_t dev;
    bool foreground;
    uint64_t gitDev, gitIno;
    MMReply reply;
} MMProbe;

int MMDir(int parent, const char *relative, dev_t dev);
bool MMRead(int dir, const char *name, char *out, size_t cap);
bool MMAbsent(int dir, const char *name);
int MMRun(char *argv[], char *out, size_t cap);
MMRow *MMAdd(MMProbe *p, const char *kind, const char *id, const char *owner);
void MMMeasure(MMProbe *p, int dir, MMRow *row, char hash[65]);
void MMDiscover(MMProbe *p);
void MMOwners(MMProbe *p, unsigned slice);
void MMGitCheck(MMProbe *p, MMRow *row, int dir, const char *path, const char *inventory);
const char *MMActivity(MMProbe *p, const MMRow *row, uint64_t generation);
bool MMGitIdentity(MMProbe *p);
bool MMGitBinary(MMProbe *p);
void MMStaged(MMProbe *p);
void MMPorts(MMProbe *p);
bool MMRegistryHas(MMProbe *p, const char *kind, const char *key);
