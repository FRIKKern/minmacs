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
                [NSString stringWithFormat:@"/System/Volumes/Data%@/project", other], @"<redacted>/project");
        NSString *similar = [@"/opt/mirror" stringByAppendingString:other];
        Redacts("Users folder at another path stays visible", similar, similar);
        NSString *local = [users stringByAppendingPathComponent:@"Fixture.Name-with"];
        Check("local home in file URLs with and without localhost",
              [MMRedactWithHomeForTests(@"file://localhost/Users/Fixture.Name-with/project "
                                         "file:///Users/Fixture.Name-with/project", local)
                  isEqual:@"file://localhost~/project file://~/project"]);
        Check("another account sharing the local name's prefix",
              [MMRedactWithHomeForTests([other stringByAppendingString:@"/code"], local) isEqual:@"<redacted>/code"]);
        Check("finding ID whose account shares the local home prefix",
              [MMRedactWithHomeForTests(@"server:/Users/alice-build-agent/code", @"/Users/alice")
                  isEqual:@"server:<redacted>/code"]);
        Check("bare local home before prose",
              [MMRedactWithHomeForTests(@"Check /Users/alice for leftover cache files", @"/Users/alice")
                  isEqual:@"Check ~ for leftover cache files"]);
        Check("bare local home before prose and another path",
              [MMRedactWithHomeForTests(@"home is /Users/alice and /tmp/x", @"/Users/alice")
                  isEqual:@"home is ~ and /tmp/x"]);
        Check("bare local home before a double-quoted path",
              [MMRedactWithHomeForTests(@"Check /Users/alice for \"/tmp/x\"", @"/Users/alice")
                  isEqual:@"Check ~ for \"/tmp/x\""]);
        Check("bare local home before a single-quoted path",
              [MMRedactWithHomeForTests(@"Check /Users/alice for '/tmp/x'", @"/Users/alice")
                  isEqual:@"Check ~ for '/tmp/x'"]);
        Check("bare local home aliases before prose",
              [MMRedactWithHomeForTests(@"file://localhost/Users/alice and /System/Volumes/Data/Users/alice for cache",
                                        @"/Users/alice") isEqual:@"file://localhost~ and ~ for cache"]);
        Check("bare local home before a second home alias",
              [MMRedactWithHomeForTests(@"home is /Users/alice and /System/Volumes/Data/Users/alice/cache",
                                        @"/Users/alice") isEqual:@"home is ~ and ~/cache"]);
        Check("multi-word account with the same first word as the local account",
              [MMRedactWithHomeForTests(@"/Users/alice smith/Desktop and /Users/Jane Doe/Documents", @"/Users/alice")
                  isEqual:@"<redacted>/Desktop and <redacted>/Documents"]);
        Check("quoted multi-word account sharing the local account's first word",
              [MMRedactWithHomeForTests(@"\"file://localhost/Users/alice smith  \"", @"/Users/alice")
                  isEqual:@"\"file://localhost<redacted>  \""]);
        Check("multi-word account in both kinds of quotes and before a subpath",
              [MMRedactWithHomeForTests(@"\"/Users/alice smith\" and '/Users/alice smith' and \"/Users/alice smith/Desktop\"",
                                        @"/Users/alice") isEqual:@"\"<redacted>\" and '<redacted>' and \"<redacted>/Desktop\""]);
        Redacts("other account before prose and a separate path",
                @"Check /Users/fixture and /tmp/x", @"Check <redacted> and /tmp/x");
        Redacts("other account before later quoted paths",
                @"Check /Users/fixture for \"/tmp/x\" and /Users/fixture for '/tmp/x'",
                @"Check <redacted> for \"/tmp/x\" and <redacted> for '/tmp/x'");
        Redacts("other account before a path with a different quote",
                @"\"/Users/fixture for '/tmp/x'\"", @"\"<redacted> for '/tmp/x'\"");
        Redacts("bare other accounts before trailing prose and punctuation",
                @"Check /Users/fixture for cache, then /System/Volumes/Data/Users/fixture for logs",
                @"Check <redacted> for cache, then <redacted> for logs");
        Redacts("bare other account at the start of a line before prose",
                @"/Users/fixture has leftover files", @"<redacted> has leftover files");
        Redacts("trailing spaces after a quoted multi-word account",
                @"'/System/Volumes/Data/Users/Jane Doe  '", @"'<redacted>  '");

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
        Redacts("multiline JSON credentials retain whitespace and punctuation",
                @"{\"password\":\n  \"fixture-value\",\r\n \"api_key\"\n :\r\n\t\"second \\\"quoted\\\" value\", \"mode\":\"test\"}",
                @"{\"password\":\n  \"<redacted>\",\r\n \"api_key\"\n :\r\n\t\"<redacted>\", \"mode\":\"test\"}");
        Redacts("indented YAML credentials retain comments and sibling keys",
                @"password:\n  fixture-value, with spaces # fixture comment\nmode: test\n"
                 "parent:\r\n  api-key:\r\n\r\n    'second fixture'\r\n  enabled: true",
                @"password:\n  <redacted> # fixture comment\nmode: test\n"
                 "parent:\r\n  api-key:\r\n\r\n    '<redacted>'\r\n  enabled: true");
        Redacts("a YAML label does not swallow same-indent prose",
                @"  api_key:\n  unrelated prose\n  mode: test", @"  api_key:\n  unrelated prose\n  mode: test");
        Redacts("a folded YAML credential redacts every indented line",
                @"password:\n  fixture-first\n  fixture-second\nmode: test",
                @"password:\n  <redacted>\nmode: test");
        Redacts("nested YAML scalar continuations keep the comment and sibling key",
                @"outer:\r\n  api-key:\r\n    fixture-first\r\n\r\n      fixture-second # fixture comment\r\n  enabled: true",
                @"outer:\r\n  api-key:\r\n    <redacted> # fixture comment\r\n  enabled: true");
        Redacts("a folded YAML value under a non-credential key stays visible",
                @"description:\n  fixture-first\n  fixture-second\nmode: test",
                @"description:\n  fixture-first\n  fixture-second\nmode: test");
        Redacts("bare shell assignment redacts the entire comma-separated word",
                @"DATABASE_PASSWORD=first,second npm start", @"DATABASE_PASSWORD=<redacted> npm start");
        Redacts("shell assignments with mixed quotes and shell separators",
                @"env db_password=first' second',third npm start;TOKEN='first,second'|next",
                @"env db_password=<redacted> npm start;TOKEN='<redacted>'|next");
        Redacts("shell assignment continuations retain the following command",
                @"TOKEN=first\\\nsecond,third API_KEY=\\\r\n'key, part' npm start",
                @"TOKEN=<redacted> API_KEY='<redacted>' npm start");
        Redacts("a shell word can contain an equals sign after a comma",
                @"PWD=first,second=third MODE=test npm start", @"PWD=<redacted> MODE=test npm start");
        Redacts("an equals sign after a comma can precede a quoted shell fragment",
                @"PWD=first,second=\"third part\" npm start", @"PWD=<redacted> npm start");
        Redacts("export redacts the entire shell word before end of line",
                @"export DATABASE_PASSWORD=first,second=third", @"export DATABASE_PASSWORD=<redacted>");
        Redacts("export handles multiple assignments and continued arguments",
                @"export -- MODE=test \\\r\n  TOKEN=first,second=third API_KEY='comma, equals=value'; npm start",
                @"export -- MODE=test \\\r\n  TOKEN=<redacted> API_KEY='<redacted>'; npm start");
        Redacts("env redacts an assignment even without a following executable",
                @"env MODE=test PWD=first,second=third", @"env MODE=test PWD=<redacted>");
        Redacts("a standalone shell assignment keeps an escaped comma in the value",
                @"API_KEY=first\\,second=third", @"API_KEY=<redacted>");
        Redacts("shell credentials with quoted or escaped spaces",
                @"serve --api-key 'fixture key' --token my\\ token --port 3000",
                @"serve --api-key '<redacted>' --token <redacted> --port 3000");
        Redacts("mixed shell flag credentials in space form",
                @"serve --token prefix\"part]tail\" --token \"pre\"tail --token pre'part]tail' --token a\"b\"'c'd --port 3000",
                @"serve --token <redacted> --token <redacted> --token <redacted> --token <redacted> --port 3000");
        Redacts("mixed shell flag credentials in equals form before shell separators",
                @"serve --token=prefix\"part]tail\"|serve --token=\"pre\"tail; (serve --token=pre'part]tail')",
                @"serve --token=<redacted>|serve --token=<redacted>; (serve --token=<redacted>)");
        Redacts("standalone quoted flag credentials retain their quotes",
                @"serve --token \"abc\" --token='abc' --port 3000",
                @"serve --token \"<redacted>\" --token='<redacted>' --port 3000");
        Redacts("shell flag continuation before a quoted fragment",
                @"serve --token prefix\\\n\"part]tail\" --port 3000",
                @"serve --token <redacted> --port 3000");
        Redacts("shell flag continuation between bare fragments",
                @"serve --token prefix\\\npart]tail --port 3000",
                @"serve --token <redacted> --port 3000");
        Redacts("shell flag CRLF continuation before a quoted fragment",
                @"serve --token prefix\\\r\n\"part]tail\" --port 3000",
                @"serve --token <redacted> --port 3000");
        Redacts("shell flag continuation after a quoted fragment",
                @"serve --token \"prefix\"\\\n'part]tail' --port 3000",
                @"serve --token <redacted> --port 3000");
        Redacts("backslash-newline within standalone quoted flag credentials",
                @"serve --token \"prefix\\\npart]tail\" --token 'prefix\\\npart]tail' --port 3000",
                @"serve --token \"<redacted>\" --token '<redacted>' --port 3000");
        Redacts("shell flag continuation after equals",
                @"serve --token=\\\npart]tail --token=\\\r\n\"part]tail\" --port 3000",
                @"serve --token=<redacted> --token=\"<redacted>\" --port 3000");
        Redacts("unescaped newline ends a bare flag credential",
                @"serve --token abc\nnext line", @"serve --token <redacted>\nnext line");
        Redacts("newline after an escaped backslash ends a bare flag credential",
                @"serve --token abc\\\\\nnext line", @"serve --token <redacted>\nnext line");
        Redacts("bare shell flag credentials with commas",
                @"serve --password first,second --port 3000", @"serve --password <redacted> --port 3000");
        Redacts("bare shell flag equals form with commas",
                @"serve --password=--first,second --port 3000", @"serve --password=<redacted> --port 3000");
        Redacts("bare shell flag credentials with brackets and braces",
                @"serve --token secret]tail --password=p}w --port 3000",
                @"serve --token <redacted> --password=<redacted> --port 3000");
        Redacts("shell separators after bare flag credentials stay visible",
                @"serve --token secret]tail|next; (serve --password p}w)",
                @"serve --token <redacted>|next; (serve --password <redacted>)");
        Redacts("comma between bare key-value pairs stays visible",
                @"db--password=fixture,mode=test", @"db--password=<redacted>,mode=test");
        Redacts("comma between log fields with shell-compatible keys stays visible",
                @"level=info password=fixture,mode=test", @"level=info password=<redacted>,mode=test");
        Redacts("CSV fields retain their delimiters around a credential",
                @"200, password=fixture,ready", @"200, password=<redacted>,ready");
        Redacts("brackets and braces after bare key-value pairs stay visible",
                @"[{token=fixture}, password=fixture]", @"[{token=<redacted>}, password=<redacted>]");
        Redacts("spaces inside a structured list do not start a shell word",
                @"[ token=fixture], { password=fixture}", @"[ token=<redacted>], { password=<redacted>}");
        Redacts("multiline structured pairs keep their closing bracket, brace and parenthesis",
                @"[\ntoken=fixture]\n{\r\n  password=fixture}\n(\n  api_key=fixture)",
                @"[\ntoken=<redacted>]\n{\r\n  password=<redacted>}\n(\n  api_key=<redacted>)");
        Redacts("an indented pair keeps its closing bracket",
                @"[\n  token=fixture]", @"[\n  token=<redacted>]");
        Redacts("a multiline list keeps its commas and neighboring fields",
                @"[\n  mode=test,\n  token=fixture,\n  api_key=fixture]",
                @"[\n  mode=test,\n  token=<redacted>,\n  api_key=<redacted>]");
        Redacts("Bearer header and standalone JWT",
                @"Authorization: Bearer abc.def/ghi+=; request uses bEaReR abc.def.ghi.",
                @"Authorization: <redacted>; request uses bEaReR <redacted>");
        Redacts("short embedded provider keys",
                @"keys (sk-fixture123,ghp_fixture456,xoxb-fixture789)",
                @"keys (<redacted>,<redacted>,<redacted>)");
        Redacts("URL user info and query token",
                @"https://fixture:password@example.test/?api_key=shortkey&ok=1",
                @"https://<redacted>@example.test/?api_key=<redacted>&ok=1");
        Redacts("query parameters keep delimiters after multiple credentials",
                @"https://example.test/?ok=1&password=fixture&token=shortkey&mode=test",
                @"https://example.test/?ok=1&password=<redacted>&token=<redacted>&mode=test");
        Redacts("bare credential labels at end of line",
                @"api_key:\nordinary words\n--token --port 3000",
                @"api_key:\nordinary words\n--token --port 3000");
        Redacts("a continued line with another flag still has no credential",
                @"serve --token \\\n--port 3000", @"serve --token \\\n--port 3000");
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
        NSMutableDictionary *siblingIDs = [NSMutableDictionary new];
        NSDictionary *siblings = @{@"zulu": @{@"id": privateID}, @0: @{@"id": @"ignored"},
                                    @"alpha": @{@"id": @"fixture:token=shortkey"}};
        NSData *siblingWire = MMReviewPrompt(siblings, siblingIDs);
        Check("sibling aliases follow sorted string keys",
              [siblingIDs isEqual:@{@"mm-review-item-1": @"fixture:token=shortkey", @"mm-review-item-2": privateID}] &&
              [[[NSString alloc] initWithData:siblingWire encoding:NSUTF8StringEncoding]
                  isEqual:@"{\"alpha\":{\"id\":\"mm-review-item-1\"},\"zulu\":{\"id\":\"mm-review-item-2\"}}"]);
    }
    return 0;
}
