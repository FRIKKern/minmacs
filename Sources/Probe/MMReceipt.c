// Separate from the libSystem-only worker. No token crosses a process boundary.
#include "MMFields.h"
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <curl/curl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char body[8192];
    size_t used;
    long quota;
} Response;

static size_t body(char *data, size_t size, size_t n, void *context) {
    Response *r = context;
    if (size*n >= sizeof r->body-r->used) return 0;
    memcpy(r->body+r->used,data,size*n);
    r->used += size*n;
    return size*n;
}

static size_t header(char *data, size_t size, size_t n, void *context) {
    Response *r = context;
    const char key[] = "X-RateLimit-Remaining:";
    size_t len = size*n;
    if (len > sizeof key && len < 80 && !strncasecmp(data,key,sizeof key-1)) {
        char line[80] = {0};
        memcpy(line,data,len);
        r->quota = strtol(line+sizeof key-1,NULL,10);
    }
    return len;
}

static bool authorization(char auth[256]) {
    const void *keys[] = {kSecClass,kSecAttrService,kSecAttrAccount,kSecReturnData,kSecUseAuthenticationUI};
    // The suggested LAContext replacement needs Objective-C. This is the C
    // API's explicit fail-without-interaction option.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    const void *values[] = {kSecClassGenericPassword,CFSTR("no.guerrilla.minmacs.github.readonly"),
        CFSTR("github.com"),kCFBooleanTrue,kSecUseAuthenticationUIFail};
#pragma clang diagnostic pop
    CFDictionaryRef q = CFDictionaryCreate(NULL,keys,values,5,NULL,NULL);
    CFTypeRef value = NULL;
    OSStatus result = SecItemCopyMatching(q,&value);
    CFRelease(q);
    if (result || !value) return false;
    CFIndex length = CFDataGetLength(value);
    bool ok = length > 0 && length < 200;
    if (ok) {
        strcpy(auth,"Authorization: Bearer ");
        char *token = auth+strlen(auth);
        memcpy(token,CFDataGetBytePtr(value),length);
        token[length] = 0;
        ok = strspn(token,"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_") == (size_t)length;
    }
    CFRelease(value);
    return ok;
}

// GraphQL preserves selection order. Only the complete, error-free response
// to this fixed selection is a receipt. No search through arbitrary JSON.
static bool decode(char *body) {
    char *out = body;
    bool quoted = false;
    for (char *s = body; *s; s++) {
        if (*s == '\\') return false;
        if (*s == '"') quoted = !quoted;
        if (quoted || !strchr(" \r\t\n",*s)) *out++ = *s;
    }
    *out = 0;
    const char prefix[] = "{\"data\":{\"repository\":{\"databaseId\":";
    if (strncmp(body,prefix,sizeof prefix-1)) return false;
    char *repo = body+sizeof prefix-1;
    size_t n = strspn(repo,"0123456789");
    if (!n || n > 20 || strncmp(repo+n,",\"pullRequest\":",15)) return false;
    repo[n] = 0;
    char *pr = repo+n+15;
    if (strlen(pr) < 5 || strcmp(out-4,"}}}}")) return false;
    out[-3] = 0;
    char base[128], state[32], head[65];
    MMField fields[] = {MMText(baseRefName,base),MMText(state,state),MMText(headRefOid,head)};
    if (!MMParse(pr,fields)) return false;
    printf("{\"repoId\":\"%s\",%s",repo,pr+1);
    return true;
}

int main(int argc, char **argv) {
    if (argc != 3 || !argv[2][0] || strlen(argv[2]) > 10 ||
        strspn(argv[2],"0123456789") != strlen(argv[2]) || strlen(argv[1]) >= 128 ||
        strspn(argv[1],"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-/") != strlen(argv[1]))
        return 64;
    char *name = strchr(argv[1],'/');
    if (!name || name == argv[1] || !name[1] || strchr(name+1,'/')) return 64;
    *name++ = 0;
    char query[512], auth[256];
    snprintf(query,sizeof query,"{\"query\":\"query { repository(owner:\\\"%s\\\",name:\\\"%s\\\") "
        "{ databaseId pullRequest(number:%s) { baseRefName state headRefOid } } }\"}",argv[1],name,argv[2]);
    if (!authorization(auth)) { fputs("missing_token",stdout); return 0; }
    CURL *c = curl_easy_init();
    if (!c) return 1;
    struct curl_slist *headers = curl_slist_append(NULL,auth);
    headers = curl_slist_append(headers,"Content-Type: application/json");
    Response response = {.quota=-1};
    curl_easy_setopt(c,CURLOPT_URL,"https://api.github.com/graphql");
    curl_easy_setopt(c,CURLOPT_PROXY,"");
    curl_easy_setopt(c,CURLOPT_USERAGENT,"MinMacs-ReadOnly");
    curl_easy_setopt(c,CURLOPT_HTTPHEADER,headers);
    curl_easy_setopt(c,CURLOPT_POSTFIELDS,query);
    curl_easy_setopt(c,CURLOPT_TIMEOUT_MS,4500L);
    curl_easy_setopt(c,CURLOPT_WRITEFUNCTION,body);
    curl_easy_setopt(c,CURLOPT_WRITEDATA,&response);
    curl_easy_setopt(c,CURLOPT_HEADERFUNCTION,header);
    curl_easy_setopt(c,CURLOPT_HEADERDATA,&response);
    CURLcode result = curl_easy_perform(c);
    long code = 0;
    curl_easy_getinfo(c,CURLINFO_RESPONSE_CODE,&code);
    curl_slist_free_all(headers);
    curl_easy_cleanup(c);
    if (code == 429 || (response.quota >= 0 && response.quota <= 10)) fputs("rate_limited",stdout);
    else if (result || code != 200 || response.quota < 0 || !decode(response.body)) fputs("offline",stdout);
    return 0;
}
