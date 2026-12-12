// P42: hide private paths and credentials before compacting the facts sent to a model.
#import "Core/Review/MMReview.h"
#include <math.h>
#include <stdlib.h>

static NSRegularExpression *MMPrivacyPattern(NSString *pattern) {
    return [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
}

static NSString *const MMCredentialReplacement = @"$1$2$4<redacted>$3$5";

/// Match a path in prose, a finding ID, or a local file URL.
static NSString *const MMPathStart = @"(?:(?<![\\w/])|(?i:(?<=(?<![\\w+.-])file://(?:localhost)?)))";
// Remember the opening quote, including before a local file URL, when looking for its closer.
static NSString *const MMHomePathQuote = @"(?>(?<=(?<homeQuote>['\"])(?i:file://(?:localhost)?)?)|)";
static NSString *const MMHomeAccountWord = @"[^/\\p{Cc}\\p{Zs}#?'\"<>,;:|)\\]]+";

static NSString *MMSpacedAccountSuffix(void) {
    // A later path may already start with ~/ after a home alias was shortened.
    return [NSString stringWithFormat:@"(?:\\p{Zs}+(?!~/)%@)+", MMHomeAccountWord];
}

static NSArray<NSRegularExpression *> *MMHomePatterns(NSString *home) {
    if (home.length <= 1) return @[];
    NSMutableOrderedSet<NSString *> *paths = [NSMutableOrderedSet orderedSetWithObject:home];
    char resolved[PATH_MAX];
    if (realpath(home.fileSystemRepresentation, resolved)) [paths addObject:@(resolved)];
    NSString *dataVolume = @"/System/Volumes/Data";
    for (NSString *path in paths.array) {
        if ([path hasPrefix:@"/private/var/"] || [path hasPrefix:@"/private/tmp/"])
            [paths addObject:[path substringFromIndex:@"/private".length]];
        if ([path hasPrefix:@"/var/"] || [path hasPrefix:@"/tmp/"])
            [paths addObject:[@"/private" stringByAppendingString:path]];
        if ([path hasPrefix:@"/Users/"]) [paths addObject:[dataVolume stringByAppendingString:path]];
        if ([path hasPrefix:[dataVolume stringByAppendingString:@"/Users/"]])
            [paths addObject:[path substringFromIndex:dataVolume.length]];
    }

    NSMutableArray *patterns = [NSMutableArray new];
    NSString *boundary = @"(?=$|[/#?'\"\\s,;:|)\\]>])";
    // More words can extend the account name up to a subpath or the matching closing quote.
    NSString *otherAccount = [NSString stringWithFormat:@"(?!%@(?:/|\\p{Zs}*\\k<homeQuote>))", MMSpacedAccountSuffix()];
    for (NSString *path in paths.reverseObjectEnumerator) {
        BOOL userAccount = [path containsString:@"/Users/"];
        [patterns addObject:MMPrivacyPattern([NSString stringWithFormat:@"%@%@%@%@%@", MMPathStart,
                                              userAccount ? MMHomePathQuote : @"",
                                              [NSRegularExpression escapedPatternForString:path], boundary,
                                              userAccount ? otherAccount : @""])];
    }
    return patterns;
}

static NSString *MMRedactText(NSString *text, NSArray<NSRegularExpression *> *homes) {
    if (![text isKindOfClass:NSString.class]) return nil;
    static NSRegularExpression *otherHome, *declaration, *declaredArgument;
    static NSArray<NSArray *> *rules;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Spaces can extend the account name when a subpath or matching quote follows it.
        otherHome = MMPrivacyPattern([NSString stringWithFormat:
            @"%@%@(?i:(?:/System/Volumes/Data)?/Users/)\\p{Zs}*%@"
             "(?:%@(?=/|\\p{Zs}*\\k<homeQuote>))?",
            MMPathStart, MMHomePathQuote, MMHomeAccountWord, MMSpacedAccountSuffix()]);
        NSString *key = @"(?:token|secret|password|passwd|pwd|api[ _-]?key|auth|credential|private[ _-]?key|session|cookie|bearer)";
        // Quoted values may contain escaped quotes and whitespace.
        NSString *doubleQuoted = @"(?:\\\\[\\s\\S]|[^\"\\\\])*";
        NSString *singleQuoted = @"[^']*";
        NSString *quoted = [NSString stringWithFormat:@"(\")%@(\")?|(')%@(')?", doubleQuoted, singleQuoted];
        NSString *bare = @"\\\\[^\\r\\n]|[^\\s'\"<>;&\\\\%@]";
        NSString *pairValue = [NSString stringWithFormat:@"(?:%@|(?:%@)+)", quoted,
                               [NSString stringWithFormat:bare, @",}\\])"]];
        // A shell word can continue before or after each fragment. Keep quotes around a standalone quoted value.
        NSString *continuations = @"(?:\\\\\\r?\\n)*";
        NSString *shellBare = [NSString stringWithFormat:bare, @"|()"];
        NSString *shellFragment = [NSString stringWithFormat:@"(?:%@|\"%@\"?|'%@'?)", shellBare, doubleQuoted, singleQuoted];
        NSString *shellValue = [NSString stringWithFormat:@"%@(?:(?>%@)%@(?=$|[\\s<>;&|()])|(?:%@%@)+)",
                                continuations, quoted, continuations, shellFragment, continuations];
        NSString *pair = [NSString stringWithFormat:@"(?i)(\\b[\\w.-]*%@[\\w.-]*(?:['\"]\\s*:\\s*|['\"]?\\h*[:=]\\h*))"
                                                    "(?:(?:bearer|basic)\\h+)?%@",
                          key, pairValue];
        // A plain YAML scalar can continue across blank lines while it stays deeper than the key.
        NSString *yamlIndent = @"(?:\\h*\\R)+\\k<indent>\\h++";
        NSString *yamlLineTail = @"(?:[^\\h\\r\\n]++|\\h++(?!#|$))*";
        NSString *yaml = [NSString stringWithFormat:@"(?im)(^(?<indent>\\h*)[\\w.-]*%@[\\w.-]*\\h*:%@)"
                                                     "(?:%@|[^\\s'\"{\\[|>#]%@(?>%@[^\\s#]%@)*)",
                          key, yamlIndent, quoted, yamlLineTail, yamlIndent, yamlLineTail];
        NSString *assignmentKey = [NSString stringWithFormat:@"(?=[a-z_][a-z0-9_]*=)\\w*%@\\w*=", key];
        // Explicit assignment commands give commas in all their arguments shell meaning.
        NSString *shellWord = [NSString stringWithFormat:@"%@(?:%@%@)+", continuations, shellFragment, continuations];
        NSString *shellGap = [NSString stringWithFormat:@"%@(?:\\h%@)+", continuations, continuations];
        declaration = MMPrivacyPattern([NSString stringWithFormat:@"(?<![\\w./-])(?:export|env|readonly|local|declare|typeset)(?:%@%@)+",
                                       shellGap, shellWord]);
        declaredArgument = MMPrivacyPattern([NSString stringWithFormat:@"(?i)(%@%@)%@|%@%@",
                                             shellGap, assignmentKey, shellValue, shellGap, shellWord]);
        // A list separator can be followed by spaces or line breaks. A comma followed by another key
        // also marks a list, unless the assignment word is followed by a shell command.
        NSString *assignmentStart = @"(?:(?<![\\s,\\[{(])\\s++|(?<![^;|])|(?<=&&))";
        NSString *command = @"\\h+(?:[a-z_][a-z0-9_]*=[^\\s]+\\h+)*[\\w./-]+(?=$|[\\s;|&()])";
        NSString *assignment = [NSString stringWithFormat:@"(?i)(%@%@)"
                                                           "(?:(?!(?:%@)*,\\h*[\\w.-]+\\h*[:=])|(?=(?>%@)%@))%@",
                                assignmentStart, assignmentKey, shellBare, shellWord, command, shellValue];
        NSString *flagSpace = [NSString stringWithFormat:@"\\h+(?!%@--[A-Za-z])", continuations];
        NSString *flag = [NSString stringWithFormat:@"(?i)((?<![\\w.-])--?[\\w-]*%@[\\w-]*(?:=|%@))"
                                                    "(?:(?:bearer|basic)%@)?%@",
                          key, flagSpace, flagSpace, shellValue];
        rules = @[
            // Match the shell argument before a shorter key/value or URL match inside it.
            @[MMPrivacyPattern(flag), MMCredentialReplacement],
            @[MMPrivacyPattern(assignment), MMCredentialReplacement],
            @[MMPrivacyPattern(@"(://)[^/\\s:@]+:[^/\\s@]+@"), @"$1<redacted>@"],
            @[MMPrivacyPattern(yaml), @"$1$3$5<redacted>$4$6"],
            @[MMPrivacyPattern(pair), MMCredentialReplacement],
            @[MMPrivacyPattern(@"(?i)(\\bbearer\\h+)[A-Za-z0-9._~+/\\-]+=*"), @"$1<redacted>"],
            @[MMPrivacyPattern(@"(?<![A-Za-z0-9_])(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-)[A-Za-z0-9_-]{8,}"), @"<redacted>"],
            @[MMPrivacyPattern(@"[A-Za-z0-9+_\\-]{40,}"), @"<redacted>"],
        ];
    });
    NSMutableString *out = [text mutableCopy];
    NSArray<NSTextCheckingResult *> *declarations = [declaration matchesInString:out options:0 range:NSMakeRange(0, out.length)];
    for (NSTextCheckingResult *match in declarations.reverseObjectEnumerator) {
        NSArray<NSTextCheckingResult *> *arguments = [declaredArgument matchesInString:out options:0 range:match.range];
        for (NSTextCheckingResult *argument in arguments.reverseObjectEnumerator) {
            if ([argument rangeAtIndex:1].location == NSNotFound) continue;
            NSString *replacement = [declaredArgument replacementStringForResult:argument inString:out offset:0 template:MMCredentialReplacement];
            [out replaceCharactersInRange:argument.range withString:replacement];
        }
    }
    for (NSArray *rule in rules)
        [rule[0] replaceMatchesInString:out options:0 range:NSMakeRange(0, out.length) withTemplate:rule[1]];
    for (NSRegularExpression *pattern in homes)
        [pattern replaceMatchesInString:out options:0 range:NSMakeRange(0, out.length) withTemplate:@"~"];
    [otherHome replaceMatchesInString:out options:0 range:NSMakeRange(0, out.length) withTemplate:@"<redacted>"];
    return out;
}

NSString *MMRedact(NSString *text) {
    static NSArray<NSRegularExpression *> *homes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ homes = MMHomePatterns(NSHomeDirectory()); });
    return MMRedactText(text, homes);
}

#ifdef MM_TESTS
NSString *MMRedactWithHomeForTests(NSString *text, NSString *home) {
    return MMRedactText(text, MMHomePatterns(home));
}
#endif

static NSString *MMClipLength(NSString *text, NSUInteger max) {
    if (!max || text.length <= max) return text;
    NSRange last = [text rangeOfComposedCharacterSequenceAtIndex:max - 1];
    return [[text substringToIndex:last.location] stringByAppendingString:@"…"];
}

NSString *MMClip(NSString *text, NSUInteger max) {
    text = MMRedact(text);
    if (!text.length) return nil;
    text = [[[text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
             filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" "];
    return text.length ? MMClipLength(text, max) : nil;
}

static NSString *const MMPrivateIDPrefix = @"mm-review-item-";

/// F5. Drop empty facts, redact text, and clip it while retaining whole characters. Keep 0 and false.
static id MMCompactReviewValue(id v, NSString *key, NSMutableDictionary<NSString *, NSString *> *originalIDs) {
    if (!v || v == NSNull.null) return nil;
    if ([v isKindOfClass:NSString.class]) {
        NSString *s = MMClipLength(MMRedact(v), 400);
        if (originalIDs && [key isEqualToString:@"id"] && s.length &&
            (![s isEqualToString:v] || [s hasPrefix:MMPrivateIDPrefix])) {
            NSString *alias = [MMPrivateIDPrefix stringByAppendingFormat:@"%lu", (unsigned long)originalIDs.count + 1];
            originalIDs[alias] = v;
            return alias;
        }
        return s.length ? s : nil;
    }
    if ([v isKindOfClass:NSNumber.class]) return isfinite([v doubleValue]) ? v : nil;
    if ([v isKindOfClass:NSDate.class]) return [NSISO8601DateFormatter stringFromDate:v timeZone:NSTimeZone.localTimeZone
                                                                        formatOptions:NSISO8601DateFormatWithInternetDateTime];
    if ([v isKindOfClass:NSArray.class]) {
        NSMutableArray *a = [NSMutableArray new];
        for (id x in v) { id c = MMCompactReviewValue(x, nil, originalIDs); if (c) [a addObject:c]; }
        return a.count ? a : nil;
    }
    if ([v isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *d = [NSMutableDictionary new];
        NSMutableArray<NSString *> *keys = [NSMutableArray new];
        for (id k in v) if ([k isKindOfClass:NSString.class]) [keys addObject:k];
        if (originalIDs) [keys sortUsingSelector:@selector(compare:)];
        for (NSString *k in keys) {
            id c = MMCompactReviewValue(v[k], k, originalIDs);
            if (c) d[k] = c;
        }
        return d.count ? d : nil;
    }
    return MMCompactReviewValue([v description], key, originalIDs);
}

id MMCompactFacts(id value, NSString *key) {
    return MMCompactReviewValue(value, key, nil);
}

/// Compact JSON with sorted keys, so a batch whose facts did not change gives the same bytes.
NSData *MMReviewJSON(id value) {
    if (!value) return NSData.data;
    return [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes
                                             error:nil] ?: NSData.data;
}

NSData *MMReviewPrompt(NSDictionary *input, NSMutableDictionary<NSString *, NSString *> *originalIDs) {
    return MMReviewJSON(MMCompactReviewValue(input, nil, originalIDs) ?: @{});
}

NSDictionary *MMReviewRestoreIDs(NSDictionary *answer, NSDictionary<NSString *, NSString *> *originalIDs) {
    NSArray *items = answer[@"items"];
    if (!originalIDs.count || ![items isKindOfClass:NSArray.class]) return answer;
    NSMutableArray *restored = [NSMutableArray arrayWithCapacity:items.count];
    for (id item in items) {
        NSString *alias = [item isKindOfClass:NSDictionary.class] ? item[@"id"] : nil;
        NSString *original = [alias isKindOfClass:NSString.class] ? originalIDs[alias] : nil;
        if (original) {
            NSMutableDictionary *copy = [item mutableCopy];
            copy[@"id"] = original;
            [restored addObject:copy];
        } else {
            [restored addObject:item];
        }
    }
    NSMutableDictionary *copy = [answer mutableCopy];
    copy[@"items"] = restored;
    return copy;
}
