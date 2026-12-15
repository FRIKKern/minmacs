#define main MMReceiptMain
#include "Probe/MMReceipt.c"
#undef main
#include <assert.h>

int main(void) {
    char valid[] = "{\"data\":{\"repository\":{\"databaseId\":1234,\"pullRequest\":{"
        "\"baseRefName\":\"main\",\"state\":\"MERGED\",\"headRefOid\":\"abc\"}}}}";
    char bad[] = "{\"data\":{\"repository\":null},\"errors\":[{}]}";
    assert(decode(valid));
    assert(!decode(bad));
    Response r = {.quota=-1};
    char line[] = "X-RateLimit-Remaining: 5\r\n";
    assert(header(line,1,strlen(line),&r) == strlen(line) && r.quota == 5);
    return 0;
}
