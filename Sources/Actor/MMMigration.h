#pragma once
#include "MMActor.h"

typedef struct MMLegacyIndex {
    uint32_t crc;
    char rid[65], root[65], digest[65], host[33];
    uint8_t open;
} MMEntry;

bool MMPublish(int dir,const char *name,const void *data,size_t size);
bool MMImportPlan(MMActor *a,char *uri,int archive,const char *database,const char *wal);
bool MMSQL(char *uri,char *query,char *out,size_t size,bool readonly);
bool MMSeal(MMActor *a,MMEntry *entries,size_t count);
