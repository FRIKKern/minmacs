#include "MMFields.h"
#include <string.h>

static const char *space(const char *s) {
    return s + strspn(s, " \r\n\t");
}

static bool string(const char **cursor, char *out, size_t cap) {
    const char *p = *cursor;
    if (*p++ != '"') return false;
    size_t n = strspn(p, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-/");
    if (n >= cap || p[n] != '"') return false;
    memcpy(out, p, n);
    out[n] = 0;
    *cursor = space(p+n+1);
    return true;
}

bool MMFields(const char *bytes, MMField *fields, size_t count) {
    const char *s = space(bytes);
    if (count > 32 || *s++ != '{') return false;
    unsigned seen = 0;
    for (size_t i = 0; i < count; i++) {
        if (i && *s++ != ',') return false;
        s = space(s);
        char key[48];
        if (!string(&s, key, sizeof key) || *s++ != ':') return false;
        size_t k = 0;
        while (k < count && strcmp(fields[k].key, key)) k++;
        if (k == count || (seen & (1u << k))) return false;
        seen |= 1u << k;
        s = space(s);
        if (fields[k].text) {
            if (!string(&s, fields[k].text, fields[k].cap)) return false;
        } else {
            uint64_t v = 0;
            size_t n = strspn(s, "0123456789");
            if (!n || (n > 1 && *s == '0')) return false;
            while (n--) {
                unsigned d = *s++ - '0';
                if (v > (UINT64_MAX - d)/10) return false;
                v = v*10 + d;
            }
            *fields[k].number = v;
            s = space(s);
        }
    }
    return *s == '}' && !*space(s+1);
}
