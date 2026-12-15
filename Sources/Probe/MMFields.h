#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

// Restricted, flat owner records. String and integer fields are distinct.
typedef struct {
    const char *key;
    size_t cap;
    char *text;
    uint64_t *number;
} MMField;
#define MMText(key,buf) {#key,sizeof(buf),buf,NULL}
#define MMNumber(key,var) {#key,0,NULL,&var}
#define MMParse(bytes,fields) MMFields(bytes,fields,sizeof(fields)/sizeof(*fields))
bool MMFields(const char *bytes, MMField *fields, size_t count);
