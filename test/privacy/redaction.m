#import "Core/Review/MMReview.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static void Check(const char *name, BOOL ok) {
    printf("%s\t%s\n", name, ok ? "yes" : "no");
}

static void Redacts(const char *name, NSString *input, NSString *expected) {
    NSString *once = MMRedact(input);
    Check(name, [once isEqualToString:expected] && [MMRedact(once) isEqualToString:once]);
}

int main(int argc, const char *argv[]) {
    if (argc != 2) return 2;
    @autoreleasepool {
        NSString *users = @"/Users";
        NSString *other = [users stringByAppendingPathComponent:@"Fixture.Name-with spaces"];
        Redacts("account paths with dots, hyphens and spaces",
                [NSString stringWithFormat:@"'%@/code' and \"%@\"", other, other],
                @"'<redacted>/code' and \"<redacted>\"");
        Redacts("account path in a file URL",
                [NSString stringWithFormat:@"file://%@/project", other], @"file://<redacted>/project");
        Redacts("other account path in a localhost file URL",
                @"FILE://LOCALHOST/Users/Fixture.Name-with%20spaces/project", @"FILE://LOCALHOST<redacted>/project");
        NSString *otherURLs = @"https://localhost/Users/fixture/project file://remote/Users/fixture/project "
                              "file://localhost/opt/mirror/Users/fixture/project profile://localhost/Users/fixture/project";
        Redacts("non-home and non-local-file URLs stay visible", otherURLs, otherURLs);
        Redacts("Data volume account path",
                [@"/System/Volumes/Data" stringByAppendingString:other], @"<redacted>");
        NSString *similar = [@"/opt/mirror" stringByAppendingString:other];
        Redacts("Users folder at another path stays visible", similar, similar);
        NSString *local = [users stringByAppendingPathComponent:@"Fixture.Name-with"];
        Check("local home in file URLs with and without localhost",
              [MMRedactWithHomeForTests(@"file://localhost/Users/Fixture.Name-with/project "
                                         "file:///Users/Fixture.Name-with/project", local)
                  isEqual:@"file://localhost~/project file://~/project"]);
        Check("another account sharing the local name's prefix",
              [MMRedactWithHomeForTests([other stringByAppendingString:@"/code"], local) isEqual:@"<redacted>/code"]);

        NSString *link = @(argv[1]);
        char resolved[PATH_MAX];
        if (!realpath(link.fileSystemRepresentation, resolved)) return 3;
        NSString *aliases = [NSString stringWithFormat:@"'%@/x' and \"%s/y\"", link, resolved];
        Check("symlink and resolved home with spaces",
              [MMRedactWithHomeForTests(aliases, link) isEqual:@"'~/x' and \"~/y\""]);
        for (NSString *root in @[@"/var", @"/tmp"]) {
            NSString *home = [root stringByAppendingPathComponent:@"fixture-account"];
            NSString *physical = [@"/private" stringByAppendingString:home];
            NSString *paths = [NSString stringWithFormat:@"%@/a %@/b %@-other/c", home, physical, home];
            NSString *expected = [NSString stringWithFormat:@"~/a ~/b %@-other/c", home];
            Check([root isEqual:@"/var"] ? "/var alias and sibling path" : "/tmp alias and sibling path",
                  [MMRedactWithHomeForTests(paths, physical) isEqual:expected] &&
                  [MMRedactWithHomeForTests(paths, home) isEqual:expected]);
        }

        Redacts("quoted JSON keys and values",
                @"{\"api_key\": \"fixture \\\"quoted\\\" key\", \"mode\": \"test\"}",
                @"{\"api_key\": \"<redacted>\", \"mode\": \"test\"}");
        Redacts("shell credentials with quoted or escaped spaces",
                @"serve --api-key 'fixture key' --token my\\ token --port 3000",
                @"serve --api-key '<redacted>' --token <redacted> --port 3000");
        Redacts("bare shell flag credentials with commas",
                @"serve --password first,second --port 3000", @"serve --password <redacted> --port 3000");
        Redacts("bare shell flag equals form with commas",
                @"serve --password=--first,second --port 3000", @"serve --password=<redacted> --port 3000");
        Redacts("comma between bare key-value pairs stays visible",
                @"db--password=fixture,mode=test", @"db--password=<redacted>,mode=test");
        Redacts("Bearer header and standalone JWT",
                @"Authorization: Bearer abc.def/ghi+=; request uses bEaReR abc.def.ghi.",
                @"Authorization: <redacted>; request uses bEaReR <redacted>");
        Redacts("short embedded provider keys",
                @"keys (sk-fixture123,ghp_fixture456,xoxb-fixture789)",
                @"keys (<redacted>,<redacted>,<redacted>)");
        Redacts("URL user info and query token",
                @"https://fixture:password@example.test/?api_key=shortkey&ok=1",
                @"https://<redacted>@example.test/?api_key=<redacted>&ok=1");
        Redacts("bare credential labels at end of line",
                @"api_key:\nordinary words\n--token --port 3000",
                @"api_key:\nordinary words\n--token --port 3000");
        Redacts("clipped quoted credentials", @"token=\"fixture with spaces", @"token=\"<redacted>");
        Redacts("multiline quoted credentials", @"private_key='first\nlast line'\nnext", @"private_key='<redacted>'\nnext");
        Check("redaction runs before clipping", [MMClip(@"job Bearer short.fixture", 30) isEqual:@"job Bearer <redacted>"]);
        Check("clipping leaves a complete Unicode character",
              [MMClip(@"abc😀tail", 5) isEqual:@"abc…"] && [MMClip(@"abc😀", 5) isEqual:@"abc😀"]);

        NSString *privateID = [@"fixture:" stringByAppendingString:[other stringByAppendingString:@"/code"]];
        NSString *longID = [@"id-" stringByPaddingToLength:430 withString:@"a." startingAtIndex:0];
        NSArray *original = @[privateID, @"fixture:token=shortkey", @"fixture:#safe", @"mm-review-item-1", longID];
        NSMutableArray *items = [NSMutableArray new];
        for (NSString *itemID in original) [items addObject:@{@"id": itemID}];
        NSString *longText = [[@"" stringByPaddingToLength:398 withString:@"a " startingAtIndex:0] stringByAppendingString:@"😀 tail"];
        NSDictionary *input = @{@"blocks": @[@{@"f": items}], @"note": longText, @"empty": @"", @"invalid": @(NAN),
                                 @"zero": @0, @"false": @NO};
        NSMutableDictionary *originalIDs = [NSMutableDictionary new];
        NSData *wire = MMReviewPrompt(input, originalIDs);
        NSDictionary *parsed = [NSJSONSerialization JSONObjectWithData:wire options:0 error:nil];
        NSArray *sent = parsed[@"blocks"][0][@"f"];
        NSArray *sentIDs = [sent valueForKey:@"id"];
        Check("prompt keeps unique identifiers with private text removed",
              [NSSet setWithArray:sentIDs ?: @[]].count == original.count &&
              [sentIDs containsObject:@"fixture:#safe"] && ![sentIDs containsObject:privateID] &&
              ![sentIDs containsObject:@"fixture:token=shortkey"] && ![sentIDs containsObject:longID]);
        Check("model reply maps to the original identifiers",
              [[MMReviewRestoreIDs(@{@"items": sent ?: @[]}, originalIDs)[@"items"] valueForKey:@"id"] isEqual:original]);
        Check("prompt JSON keeps false and zero, drops invalid values, and preserves Unicode",
              [parsed[@"note"] hasSuffix:@" …"] && [parsed[@"note"] length] == 399 &&
              !parsed[@"empty"] && !parsed[@"invalid"] && [parsed[@"zero"] isEqual:@0] && [parsed[@"false"] isEqual:@NO]);
    }
    return 0;
}
