// The review verb: the last review of each expert, a new one with --now, the model reviews ask with --model,
// and today's model use against the daily budget, decision 10. Reads the Store through Core and asks no model.
#import "CLI/MMCLI.h"
#import "Core/MMCore.h"

static id Or(id v) { return v ?: NSNull.null; }

/// A count with a comma every three figures, whatever the locale, so the line reads the same everywhere.
static NSString *Thousands(NSInteger n) {
    NSString *s = [NSString stringWithFormat:@"%ld", (long)labs(n)];
    NSMutableString *o = [NSMutableString new];
    for (NSUInteger i = 0; i < s.length; i++) {
        if (i && (s.length - i) % 3 == 0) [o appendString:@","];
        [o appendFormat:@"%C", [s characterAtIndex:i]];
    }
    return n < 0 ? [@"-" stringByAppendingString:o] : o;
}

/// A list cost in dollars, with four places below a cent so a small call does not read $0.00.
static NSString *Dollars(double usd) { return [NSString stringWithFormat:usd > 0 && usd < 0.01 ? @"$%.4f" : @"$%.2f", usd]; }

/// Today's uncached tokens and list cost, in all and by expert, against the daily budget.
static NSDictionary *UsageJSON(void) {
    MMBudget *b = MMBudget.shared;
    NSDictionary<NSString *, MMUsage *> *today = [b todayByExpert];
    NSInteger uncached = 0; double cost = 0;
    NSMutableDictionary *by = [NSMutableDictionary new];
    for (NSString *e in today) {
        MMUsage *u = today[e];
        uncached += u.uncached; cost += u.listCostUSD;
        by[e] = @{@"uncached": @(u.uncached), @"listCost": @(u.listCostUSD)};
    }
    return @{@"uncachedToday": @(uncached), @"dailyUncached": @(b.dailyUncached), @"listCostToday": @(cost),
             @"scheduledWait": @(![b allows:@"scheduled"]), @"byExpert": by};
}

int MMReviewVerb(MMArgs *a) {
    NSArray<id<MMExpert>> *experts = MMExpertsFrom([a word:0]);
    if (!experts) { [a error:@"no expert named %@; the experts are %@", [a word:0], MMExpertIDs()]; return [a usageError]; }
    // The model every review asks, the pref review.model. A pref, as mode and removal are, so it needs no app.
    if ([a has:@"--model"]) {
        NSString *model = [a option:@"--model"].lowercaseString;
        if (![MMReviewModelNames() containsObject:model ?: @""]) { [a error:@"the models are %@", [MMReviewModelNames() componentsJoinedByString:@", "]]; return [a usageError]; }
        if (!a.dryRun) MMSetSetting(MMReviewModelKey, model, @"cli");
        if (a.json) [a printJSON:@{@"model": model, @"dryRun": @(a.dryRun)}];
        else if (a.dryRun) [a print:@"Reviews would ask %@. Dry run. Nothing was changed.", model];
        else [a print:@"Reviews ask %@.", model];
        return 0;
    }
    // A dry run of --now names the reviews it would start and starts none, so it needs no app.
    if ([a has:@"--now"] && a.dryRun) {
        if (a.json) { [a printJSON:@{@"wouldStart": [experts valueForKey:@"expertID"], @"dryRun": @YES}]; return 0; }
        for (id<MMExpert> e in experts) [a print:@"Would start a review for %@. Dry run. Nothing was changed.", MMPlainName(e.expertID, e.name)];
        return 0;
    }
    if ([a has:@"--now"]) {
        int r = [a needsApp];
        if (r) return r;
        for (id<MMExpert> e in experts) [MMReviewBroker.shared wake:@"manual" expert:e.expertID];
        if (a.json) { [a printJSON:@{@"started": [experts valueForKey:@"expertID"]}]; return 0; }
        for (id<MMExpert> e in experts) [a print:@"Review started for %@.", MMPlainName(e.expertID, e.name)];
        return 0;
    }
    MMSnapshot *s = a.snapshot;
    NSMutableArray *out = [NSMutableArray new];
    for (id<MMExpert> e in experts) {
        MMReview *r = [s reviewFor:e.expertID] ?: [MMReview lastFor:e.expertID];
        NSMutableDictionary *j = [@{@"expert": e.expertID, @"name": e.name ?: e.expertID} mutableCopy];
        if (r) {
            NSMutableDictionary *counts = [NSMutableDictionary new];
            MMVerdictWords *words = e.words;
            for (MMVerdict *v in r.verdicts.allValues) {
                NSString *w = v.word ?: [words wordFor:v.kind] ?: @"unsure";
                counts[w] = @([counts[w] integerValue] + 1);
            }
            [j addEntriesFromDictionary:@{@"at": Or(r.at), @"trigger": Or(r.trigger), @"summary": Or(r.summary), @"error": Or(r.error),
                                          @"mode": MMModeName((MMMode)r.mode), @"verdicts": counts}];
        }
        [out addObject:j];
    }
    NSDictionary *usage = UsageJSON();
    if (a.json) { [a printJSON:@{@"reviews": out, @"usage": usage}]; return 0; }
    for (NSDictionary *j in out) {
        if (!j[@"at"]) { [a print:@"%@no review yet", MMPad(MMPlainName(j[@"expert"], j[@"name"]), 12)]; continue; }
        NSString *when = j[@"at"] == NSNull.null ? @"" : [NSDateFormatter localizedStringFromDate:j[@"at"] dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
        NSMutableArray *c = [NSMutableArray new];
        for (NSString *k in [[j[@"verdicts"] allKeys] sortedArrayUsingSelector:@selector(compare:)]) [c addObject:[NSString stringWithFormat:@"%@ %@", j[@"verdicts"][k], k]];
        [a print:@"%@%@, %@%@", MMPad(MMPlainName(j[@"expert"], j[@"name"]), 12), when, j[@"mode"], c.count ? [@", " stringByAppendingString:[c componentsJoinedByString:@", "]] : @""];
        if (j[@"summary"] != NSNull.null && [j[@"summary"] length]) [a print:@"  %@", j[@"summary"]];
        if (j[@"error"] != NSNull.null && [j[@"error"] length]) [a print:@"  The review failed: %@", j[@"error"]];
    }
    // Today's model use, the two numbers decision 10 measures, then one line per expert that asked the model today.
    [a print:@"Today: %@ of %@ uncached tokens, %@ list cost. Scheduled reviews %@.", Thousands([usage[@"uncachedToday"] integerValue]),
        Thousands([usage[@"dailyUncached"] integerValue]), Dollars([usage[@"listCostToday"] doubleValue]),
        [usage[@"scheduledWait"] boolValue] ? @"wait for tomorrow" : @"still run"];
    NSDictionary *by = usage[@"byExpert"];
    for (NSString *e in [by.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [a print:@"  %@%@ uncached tokens, %@", MMPad(MMPlainName(e, nil), 12), Thousands([by[e][@"uncached"] integerValue]), Dollars([by[e][@"listCost"] doubleValue])];
    return 0;
}

