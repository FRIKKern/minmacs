// Renders fixture menus and hover cards built with the menu kit to PNG, in light, dark and Increase Contrast.
// Nothing is scanned and no model is asked: the subjects are made up here. LocoHost's menu and cards come from its own
// spec code in Sources/Experts/LocoHost, fed fixture servers, and WorkForest's from Sources/Experts/WorkForest, fed fixture worktrees.
// The two describe one Mac, so a server and its worktree say the same thing on both sides.
// The drawing and the menu checks live in Sources/UI/MMRender, so an expert's own tests can use them too.
// Usage: render <output folder>. tools/render.sh builds and runs it.
// It also writes checks.txt, one line per DESIGN.md check, each starting with ok or FAIL.
#import <Cocoa/Cocoa.h>
#import "UI/MMUI.h"
#import "UI/MMSettings.h"
#import "UI/MMSpecMenu.h"
#import "UI/MMObservatory.h"
#import "UI/MMObservatoryWindow.h"
#import "UI/Window/MMWindowParts.h"
#import "Core/MMExpert.h"
#import "Experts/LocoHost/MMLHHost.h"
#import "Experts/WorkForest/MMWFTree.h"
#import "Experts/NooNoo/MMNNMenu.h"
#import "Experts/Insomnia/MMInsomnia.h"

#pragma mark Checks

static NSMutableArray<NSString *> *gChecks;
static void Check(BOOL ok, NSString *what, NSString *detail) {
    [gChecks addObject:ok ? [@"ok    " stringByAppendingString:what] : [NSString stringWithFormat:@"FAIL  %@: %@", what, detail ?: @""]];
}

#pragma mark Menu checks

/// The DESIGN.md rules a whole menu can be checked against, from MMMenuProblems.
static void CheckMenu(NSMenu *menu, NSString *name) {
    NSArray *p = MMMenuProblems(menu);
    Check(p.count == 0, [name stringByAppendingString:@": the menu follows DESIGN.md rules 3 and 4"], [p componentsJoinedByString:@"; "]);
}

/// The x of the first value in a card's fact grid, so the render can check the column lines up across cards.
static CGFloat ValueColumn(NSMenuItem *cardItem) {
    NSMutableArray *todo = [NSMutableArray arrayWithObject:cardItem.view];
    while (todo.count) {
        NSView *v = todo.lastObject; [todo removeLastObject];
        if ([v isKindOfClass:NSGridView.class]) {
            NSGridView *g = (NSGridView *)v;
            NSView *x = [g cellAtColumnIndex:1 rowIndex:0].contentView;
            return [x convertPoint:NSZeroPoint toView:cardItem.view].x;
        }
        [todo addObjectsFromArray:v.subviews];
    }
    return -1;
}

#pragma mark Fixtures

/// A subject: its menu and its cards by name, each with the row it hangs under.
@interface Subject : NSObject
@property (copy) NSString *name;
@property (strong) NSMenu *menu;
@property (strong) NSMutableDictionary<NSString *, MMCard *> *cards;
@property (strong) NSMutableArray<NSString *> *order;
@property (strong) NSMutableDictionary<NSString *, NSMenu *> *cardMenus;   // a menu item lives in one menu, so each card's menu is built once
@end
@implementation Subject @end

/// The menus a cross-link opens, from the LocoHost and WorkForest subjects.
static NSMenu *gLocoHostLinked, *gWorkForestLinked;

static NSMenuItem *Act(NSString *title) { return MMActionItem(title, nil, @selector(copy:), nil); }

static MMCard *Card(NSString *title, MMMark mark, NSString *word, NSString *text) {
    MMCard *c = [MMCard new];
    c.title = title; c.mark = mark; c.statusWord = word; c.statusText = text;
    return c;
}

/// Adds a row that opens a card.
static NSMenuItem *Row(Subject *s, NSString *key, NSString *name, NSString *tag, NSArray *facts, MMMark mark, MMCard *card) {
    NSMenuItem *r = MMRowItem(name, tag, facts, mark);
    if (card) { r.submenu = [card menu]; s.cards[key] = card; s.cardMenus[key] = r.submenu; [s.order addObject:key]; }
    return r;
}

/// One fixture server for the LocoHost subject.
static MMLHHost *Server(NSString *key, NSString *folder, NSInteger port, NSString *framework, uint64_t mb, MMLHState state, NSTimeInterval up) {
    MMLHHost *h = [MMLHHost new];
    h.findingID = [@"locohost:server:" stringByAppendingString:key]; h.stableKey = key; h.key = [NSString stringWithFormat:@"%ld:1", (long)port];
    h.pid = (pid_t)(40000 + port); h.name = @"node"; h.kind = @"dev"; h.framework = framework;
    h.cwd = [@"/Users/dev/code" stringByAppendingPathComponent:folder]; h.ports = @[@(port)]; h.bind = @"127.0.0.1";
    h.memory = mb << 20; h.state = state; h.started = [NSDate dateWithTimeIntervalSinceNow:-up]; h.firstSeen = h.started;
    h.args = @[@"node", @"vite"]; h.launcher = @"pnpm dev · cmux";
    return h;
}

/// LocoHost's own menu and cards, built by Sources/Experts/LocoHost from fixture servers, and drawn by the kit
/// through Sources/UI/MMSpecMenu. The same code draws the app's menu from the graph.
static Subject *LocoHostLike(void) {
    Subject *s = [Subject new]; s.name = @"locohost"; s.cards = [NSMutableDictionary new]; s.cardMenus = [NSMutableDictionary new]; s.order = [NSMutableArray new];
    MMLHHost *checkout = Server(@"~/code/acme-web.worktrees/checkout-flow#dev", @"acme-web.worktrees/checkout-flow", 3000, @"Vite", 905, MMLHActive, 3 * 3600 + 12 * 60);
    checkout.repo = @"acme-web"; checkout.worktree = @"checkout-flow"; checkout.branch = @"feat/checkout-flow"; checkout.repoRoot = checkout.cwd;
    checkout.merged = @"not merged";
    checkout.clients = @[@"Safari"]; checkout.connections = 2; checkout.newConnections = 1; checkout.cpuPercent = 4;
    checkout.placeLabel = @"cmux, checkout"; checkout.placeTab = @"checkout"; checkout.placeApp = @"cmux";
    MMLHHost *orbit = Server(@"~/code/orbit-api#dev", @"orbit-api", 4000, @"Next.js", 640, MMLHRecent, 2 * 3600);
    orbit.repo = @"orbit-api"; orbit.lastActive = [NSDate dateWithTimeIntervalSinceNow:-4 * 60]; orbit.cpuPercent = 1; orbit.launcher = @"npm run dev · Terminal";
    orbit.placeLabel = @"Terminal, orbit-api"; orbit.placeTab = @"orbit-api"; orbit.placeApp = @"Terminal";
    orbit.session = @{@"agent": @"Claude Code", @"title": @"Retry webhooks", @"lastActiveAt": @(NSDate.date.timeIntervalSince1970 - 20 * 60)};
    MMLHHost *storybook = Server(@"~/code/acme-web#storybook", @"acme-web", 6006, @"Storybook", 310, MMLHActive, 3600);
    storybook.repo = @"acme-web";
    MMLHHost *search = Server(@"~/code/acme-web.worktrees/search#dev", @"acme-web.worktrees/acme-web-really-long-feature-branch-name-for-search", 5173, @"Vite", 410, MMLHActive, 40 * 60);
    search.repo = @"acme-web"; search.worktree = @"acme-web-really-long-feature-branch-name-for-search";
    MMLHHost *docs = Server(@"~/code/acme-web/docs#docs", @"acme-web/docs", 3001, @"Vite", 512, MMLHIdle, 26 * 3600);
    docs.repo = @"acme-web"; docs.subdir = @"docs"; docs.branch = @"main"; docs.repoRoot = @"/Users/dev/code/acme-web"; docs.lastActive = [NSDate dateWithTimeIntervalSinceNow:-3 * 3600];
    docs.launcher = @"pnpm docs · cmux"; docs.placeLabel = @"cmux, acme-web"; docs.placeApp = @"cmux";
    MMLHHost *admin = Server(@"~/code/acme-admin#dev", @"acme-admin", 3002, @"Vite", 700, MMLHIdle, 5 * 3600);
    admin.repo = @"acme-admin"; admin.lastActive = [NSDate dateWithTimeIntervalSinceNow:-3 * 3600];
    MMLHHost *pg = Server(@"postgres:5432", @"/", 5432, @"Postgres", 96, MMLHIdle, 5 * 86400 + 2 * 3600);
    pg.kind = @"service"; pg.name = @"postgres"; pg.cwd = @"/opt/homebrew/var/postgresql@16"; pg.launcher = @"Homebrew";
    pg.placeLabel = @"Homebrew service";

    MMLHView *v = [MMLHView new];
    v.hosts = @[checkout, docs, admin, orbit, search, pg, storybook];
    v.mode = @"eager"; v.model = @"Haiku"; v.reviewAt = [NSDate dateWithTimeIntervalSinceNow:-9 * 60];
    v.summaryWords = @"The docs server goes at the next review, after a quiet afternoon. The admin server has not been used since lunch. "
                     @"Postgres is a shared service, so no mode stops it. Nothing else needs a look.";
    v.verdicts = @{
        checkout.findingID: @{@"word": @"in_use", @"kind": @"keep", @"confidence": @0.95, @"about": @"Vite dev server for the acme-web checkout flow",
                              @"reason": @"In use.", @"decidedBy": @"model"},
        orbit.findingID: @{@"word": @"in_use", @"kind": @"keep", @"confidence": @0.9, @"about": @"Next.js server for orbit-api",
                           @"reason": @"The agent's webhook tests call this server, so stopping it would break their next run.", @"decidedBy": @"model"},
        docs.findingID: @{@"word": @"idle", @"kind": @"go", @"confidence": @0.9, @"about": @"Vite dev server for the acme-web docs",
                          @"reason": @"Nobody has opened the docs site since it started yesterday.", @"decidedBy": @"model"}};
    v.plan = @{checkout.findingID: @{@"stop": @NO, @"why": @"in use"},
               orbit.findingID: @{@"stop": @NO, @"why": @"used 4m ago"},
               docs.findingID: @{@"stop": @YES, @"why": @"quiet 3h, and no agent uses it"},
               admin.findingID: @{@"stop": @NO, @"why": @"the review is not sure"}};
    v.candidates = @[docs.findingID, admin.findingID];
    // The worktree each server runs in and whether it is merged, as MMLHWorktreeWords says it from the repo index.
    v.links = @{checkout.findingID: @{@"label": @"Worktree", @"value": MMLHWorktreeWords(checkout), @"expert": @"workforest",
                                      @"findingID": @"workforest:worktree:/Users/dev/code/acme-web.worktrees/acme-web-checkout-flow"},
                docs.findingID: @{@"label": @"Worktree", @"value": MMLHWorktreeWords(docs), @"expert": @"workforest",
                                  @"findingID": @"workforest:worktree:/Users/dev/code/acme-web"}};
    v.stopped = @[@{@"rid": @"r1", @"port": @3004, @"framework": @"Vite", @"at": @(NSDate.date.timeIntervalSince1970 - 2 * 3600), @"by": @"eager"}];
    v.idleSeconds = 30 * 60;
    // Issue #35: an Investigate run that still goes shows on its card.
    v.investigations = @{docs.findingID: @{@"subject": docs.findingID, @"model": @"haiku", @"running": @YES, @"at": @(NSDate.date.timeIntervalSince1970 - 20)}};
    v.act = ^(NSString *what, NSString *key, BOOL option) {};

    NSDictionary *cardKeys = @{checkout.findingID: @"checkout", orbit.findingID: @"orbit", docs.findingID: @"docs", pg.findingID: @"postgres"};
    NSMenu *m = MMMenuFromSpec(MMLHMenu(v), ^MMCardSpec *(NSString *findingID) {
        if (!cardKeys[findingID]) return nil;
        for (MMLHHost *h in v.hosts) if ([h.findingID isEqualToString:findingID]) return MMLHCard(h, v);
        return nil;
    }, nil, nil);
    // The rows the menu drew, so each card is checked and drawn from the same menu item the person opens.
    for (NSMenuItem *i in m.itemArray) {
        if (!i.submenu || i.view) continue;
        for (NSString *fid in cardKeys) {
            MMLHHost *h = nil;
            for (MMLHHost *x in v.hosts) if ([x.findingID isEqualToString:fid]) h = x;
            if (![i.title containsString:[NSString stringWithFormat:@":%ld", (long)h.port]]) continue;
            NSString *k = cardKeys[fid];
            s.cards[k] = MMCardFromSpec(MMLHCard(h, v));
            s.cardMenus[k] = i.submenu;
            [s.order addObject:k];
        }
    }
    s.menu = m;
    // The menu a link from WorkForest's checkout-flow card opens: the server's card first below the header.
    gLocoHostLinked = MMMenuFromSpecFocused(MMLHMenu(v), ^MMCardSpec *(NSString *findingID) {
        for (MMLHHost *h in v.hosts) if ([h.findingID isEqualToString:findingID]) return MMLHCard(h, v);
        return nil;
    }, nil, nil, checkout.findingID);
    return s;
}

/// One fixture worktree for the WorkForest subject. Its git facts are known and its disk is walked.
static MMWFTree *Tree(NSString *repo, NSString *folder, NSString *branch, uint64_t mb, uint64_t cacheMB, NSTimeInterval quiet) {
    MMWFTree *t = [MMWFTree new];
    t.repo = [@"/Users/dev/code" stringByAppendingPathComponent:repo];
    t.path = [[t.repo stringByAppendingString:@".worktrees"] stringByAppendingPathComponent:folder];
    t.findingID = [@"workforest:worktree:" stringByAppendingString:t.path];
    t.branch = branch; t.maker = @"person"; t.gitKnown = YES; t.head = @"4f1c2d9e8a7b";
    t.defaultBranch = @"origin/main"; t.upstream = [@"origin/" stringByAppendingString:branch ?: @""]; t.onRemote = YES;
    t.sized = YES; t.diskBytes = mb << 20; t.freedBytes = mb << 20; t.cacheBytes = cacheMB << 20; t.files = 1200;
    t.lastCommit = [NSDate dateWithTimeIntervalSinceNow:-quiet]; t.touched = t.lastCommit; t.created = [NSDate dateWithTimeIntervalSinceNow:-quiet - 86400];
    return t;
}

/// WorkForest's own menu and cards, built by Sources/Experts/WorkForest/MMWFTree.m from fixture worktrees, and drawn by
/// the kit through Sources/UI/MMSpecMenu. The same code draws the app's menu from the graph. The fixture is the Mac the
/// LocoHost subject shows: the checkout server runs in the checkout-flow worktree.
static Subject *WorkForestLike(void) {
    Subject *s = [Subject new]; s.name = @"workforest"; s.cards = [NSMutableDictionary new]; s.cardMenus = [NSMutableDictionary new]; s.order = [NSMutableArray new];
    MMWFTree *promo = Tree(@"acme-web", @"acme-web-promo-banner", @"feat/promo-banner", 4900, 3900, 6 * 86400 + 3 * 3600);
    promo.merged = @"squash"; promo.upstream = @"gone"; promo.notInDefault = 2;
    MMWFTree *docs = Tree(@"acme-web", @"acme-web-docs-refresh", @"docs/refresh", 540, 380, 13 * 86400);
    docs.merged = @"ancestor";
    promo.session = @{@"agent": @"Claude Code", @"title": @"Promo banner", @"lastActiveAt": @(NSDate.date.timeIntervalSince1970 - 6 * 86400 - 3 * 3600)};
    docs.session = @{@"agent": @"Claude Code", @"title": @"Refresh the docs", @"lastActiveAt": @(NSDate.date.timeIntervalSince1970 - 13 * 86400)};
    MMWFTree *checkout = Tree(@"acme-web", @"acme-web-checkout-flow", @"feat/checkout-flow", 905, 610, 3 * 3600);
    checkout.processes = @[@"node", @"zsh"]; checkout.notInDefault = 4;
    checkout.session = @{@"agent": @"Claude Code", @"title": @"Checkout flow", @"lastActiveAt": @(NSDate.date.timeIntervalSince1970 - 20 * 60), @"live": @YES};
    MMWFTree *search = Tree(@"acme-web", @"acme-web-search-facets", @"feat/search-facets", 820, 610, 2 * 3600);
    search.dirty = 3; search.notInDefault = 2;
    search.session = @{@"agent": @"Claude Code", @"title": @"Facet filters", @"lastActiveAt": @(NSDate.date.timeIntervalSince1970 - 2 * 3600)};
    MMWFTree *hooks = Tree(@"orbit-api", @"billing-webhooks", @"fix/billing-webhooks", 1300, 900, 36 * 3600);
    hooks.processes = @[@"node"]; hooks.notInDefault = 1;
    MMWFTree *limits = Tree(@"orbit-api", @"rate-limits", @"wip/rate-limits", 310, 120, 9 * 86400);
    limits.notInDefault = 5;
    NSMutableArray *trees = [@[promo, docs, checkout, search, hooks, limits] mutableCopy];
    NSArray *names = @[@"onboarding-copy", @"pricing-table", @"sso-okta", @"dark-mode", @"image-cdn", @"cart-refactor", @"i18n-nb"];
    for (NSUInteger k = 0; k < names.count; k++) {
        // dark-mode has been quiet for three weeks, so it is stale.
        MMWFTree *q = Tree(k % 2 ? @"orbit-api" : @"acme-web", k % 2 ? names[k] : [@"acme-web-" stringByAppendingString:names[k]],
                           [@"feat/" stringByAppendingString:names[k]], 120 + 40 * k, 60, (k == 3 ? 21 : 4 + k) * 86400);
        q.notInDefault = 1 + k % 3;
        [trees addObject:q];
    }
    for (NSString *repo in @[@"acme-web", @"orbit-api"]) {
        MMWFTree *m = Tree(repo, repo, @"main", 2400, 1800, 3600);
        m.path = m.repo; m.isMain = YES; m.findingID = [@"workforest:worktree:" stringByAppendingString:m.path];
        [trees addObject:m];
    }

    MMWFView *v = [MMWFView new];
    v.trees = trees;
    v.mode = @"eager"; v.model = @"Haiku"; v.reviewAt = [NSDate dateWithTimeIntervalSinceNow:-9 * 60];
    v.summaryWords = @"The promo banner branch is squash-merged and its remote branch is deleted. The docs refresh is merged and untouched "
                     @"for two weeks. Both go at the next review. The rate limits branch is parked on purpose, so it stays.";
    NSString *promoWhy = @"Squash-merged, and its remote branch is deleted";
    v.verdicts = @{
        promo.findingID: @{@"word": @"stale", @"kind": @"go", @"confidence": @0.92, @"about": @"Promo banner for acme-web, squash-merged",
                           @"reason": promoWhy, @"decidedBy": @"model"},   // repeats the status, so the card leaves it out
        docs.findingID: @{@"word": @"stale", @"kind": @"go", @"confidence": @0.9, @"about": @"Docs refresh for acme-web", @"reason": @"Merged and untouched for 13 days.", @"decidedBy": @"model"},
        checkout.findingID: @{@"word": @"active", @"kind": @"keep", @"confidence": @1, @"reason": @"node runs inside it.", @"decidedBy": @"workforest.holds-work"},
        hooks.findingID: @{@"word": @"active", @"kind": @"keep", @"confidence": @0.9, @"about": @"Webhook retries for orbit-api",
                           @"reason": @"The retry tests added in the last commit still fail, so the work is not done.", @"decidedBy": @"model"},
        limits.findingID: @{@"word": @"active", @"kind": @"keep", @"confidence": @0.85, @"judged": @YES, @"about": @"Rate limits per API key for orbit-api, parked on purpose",
                            @"reason": @"Most of the work is still ahead.",
                            @"keepEvidence": @"the branch name says the work is parked", @"decidedBy": @"judge"}};
    v.plan = @{promo.findingID: @{@"remove": @YES, @"why": promoWhy},
               docs.findingID: @{@"remove": @YES, @"why": @"Merged and untouched for 13 days."},
               checkout.findingID: @{@"remove": @NO, @"why": @"node running inside"},
               search.findingID: @{@"remove": @NO, @"why": @"3 changes not committed"},
               hooks.findingID: @{@"remove": @NO, @"why": @"node running inside"},
               limits.findingID: @{@"remove": @NO, @"why": @"evidence: the branch name says the work is parked"}};
    v.candidates = @[promo.findingID, docs.findingID];
    // The servers LocoHost finds inside each worktree, each a link row to its card. checkout-flow runs two.
    v.links = @{checkout.findingID: @[@{@"label": @"Server", @"value": @":3000 Vite, in use", @"expert": @"locohost", @"findingID": @"locohost:server:~/code/acme-web.worktrees/checkout-flow#dev"},
                                      @{@"label": @"Server", @"value": @":6007 Storybook, used recently", @"expert": @"locohost", @"findingID": @"locohost:server:~/code/acme-web.worktrees/checkout-flow#storybook"}],
                hooks.findingID: @[@{@"label": @"Server", @"value": @":4000 Next.js, idle", @"expert": @"locohost", @"findingID": @"locohost:server:~/code/orbit-api#dev"}],
                docs.findingID: @[@{@"label": @"Server", @"value": @":4100 Vite, quiet 13 days", @"expert": @"locohost", @"findingID": @"locohost:server:~/code/acme-web.worktrees/docs-refresh#dev"}]};
    v.removed = @[@{@"rid": @"r1", @"path": @"/Users/dev/code/acme-web.worktrees/acme-web-old-landing", @"branch": @"feat/old-landing",
                    @"at": @(NSDate.date.timeIntervalSince1970 - 3 * 86400), @"by": @"proactive", @"saved": @[@".env.local"]}];
    // Issue #35: the answer of an Investigate run is the card's note.
    v.investigations = @{search.findingID: @{@"subject": search.findingID, @"model": @"haiku", @"at": @(NSDate.date.timeIntervalSince1970 - 40 * 60),
                                             @"answer": @"The branch adds price and brand filters to search. The brand filter still has no API call, "
                                                        @"and its test in search.test.ts fails."}};
    // Wrap Up, issue #27: the promo banner and docs refresh branches are merged and their agent sessions ended.
    // The docs refresh worktree still runs its dev server, which Wrap Up stops first.
    v.wrapUps = @{promo.findingID: @{@"tail": MMBytes(promo.freedBytes), @"parts": @3},
                  docs.findingID: @{@"tail": [@"1 server, " stringByAppendingString:MMBytes(docs.freedBytes)], @"parts": @4}};
    v.act = ^(NSString *what, NSString *key, BOOL option) {};

    MMMenuSpec *spec = MMWFMenu(v);
    {
        NSArray *(^titles)(MMCardSpec *) = ^NSArray *(MMCardSpec *c) { return [c.actions valueForKey:@"title"]; };
        MMWFView *pv = [MMWFView new]; pv.trees = trees; pv.mode = @"eager"; pv.protectedPaths = [NSSet setWithObject:docs.findingID];
        MMWFTree *dev = Tree(@"acme-web", @"acme-web-develop", @"develop", 100, 0, 30 * 86400); dev.isProtected = YES;
        BOOL ok = [titles(MMWFCard(docs, pv)) containsObject:@"Unprotect"] && [titles(MMWFCard(promo, pv)) containsObject:@"Protect"] &&
                  ![titles(MMWFCard(dev, pv)) containsObject:@"Protect"] && ![titles(MMWFCard(dev, pv)) containsObject:@"Unprotect"];
        Check(ok, @"workforest: Protect follows the protect list, and a long-lived branch has none", [titles(MMWFCard(docs, pv)) componentsJoinedByString:@", "]);
        NSArray *first = [titles(MMWFCard(docs, v)) subarrayWithRange:NSMakeRange(0, 4)];
        BOOL wrap = [first containsObject:@"Wrap Up…"] && ![titles(MMWFCard(checkout, v)) containsObject:@"Wrap Up…"] &&
                    ![titles(MMWFCard(docs, pv)) containsObject:@"Wrap Up…"];
        Check(wrap, @"workforest: Wrap Up shows in the first four actions of a finished worktree's card only", [first componentsJoinedByString:@", "]);
    }
    Check([spec.headerUnit isEqualToString:@"in worktrees"] && spec.sections.count == 4,
          @"workforest: the menu is MMWFMenu's spec, with four sections", [NSString stringWithFormat:@"%lu sections", (unsigned long)spec.sections.count]);
    NSDictionary *cardKeys = @{promo.findingID: @"promo", docs.findingID: @"docs", checkout.findingID: @"checkout", search.findingID: @"search",
                               hooks.findingID: @"hooks", limits.findingID: @"limits"};
    MMWFTree *(^treeFor)(NSString *) = ^MMWFTree *(NSString *fid) {
        for (MMWFTree *t in trees) if ([t.findingID isEqualToString:fid]) return t;
        return nil;
    };
    NSMenu *m = MMMenuFromSpec(spec, ^MMCardSpec *(NSString *findingID) {
        return cardKeys[findingID] ? MMWFCard(treeFor(findingID), v) : nil;
    }, nil, nil);
    // The rows the menu drew, so each card is checked and drawn from the same menu item the person opens.
    NSMutableDictionary<NSString *, NSString *> *byName = [NSMutableDictionary new];
    for (MMSectionSpec *sec in spec.sections) for (MMRowSpec *r in sec.rows) if (cardKeys[r.findingID]) byName[r.name] = r.findingID;
    for (NSMenuItem *i in m.itemArray) {
        if (!i.submenu || i.view) continue;
        NSString *fid = nil;
        for (NSString *name in byName) if ([i.title hasSuffix:name] || [i.title containsString:[name stringByAppendingString:@"\n"]]) fid = byName[name];
        if (!fid || s.cards[cardKeys[fid]]) continue;
        NSString *k = cardKeys[fid];
        s.cards[k] = MMCardFromSpec(MMWFCard(treeFor(fid), v));
        s.cardMenus[k] = i.submenu;
        [s.order addObject:k];
    }
    s.menu = m;
    // The menu a link from LocoHost's checkout card opens: the worktree's card first below the header.
    gWorkForestLinked = MMMenuFromSpecFocused(spec, ^MMCardSpec *(NSString *findingID) {
        MMWFTree *t = treeFor(findingID);
        return t ? MMWFCard(t, v) : nil;
    }, nil, nil, checkout.findingID);
    return s;
}

/// The MinMacs expert's menu for the fixture in test/minmacs/tool.m. test/minmacs.sh renders the expert's own output
/// from the same fixture to build/render/minmacs, so the two can be compared line by line.
static Subject *MinMacsLike(void) {
    Subject *s = [Subject new]; s.name = @"minmacs"; s.cards = [NSMutableDictionary new]; s.cardMenus = [NSMutableDictionary new]; s.order = [NSMutableArray new];
    NSMenu *m = [NSMenu new];
    [m addItem:MMHeaderItem(MMBytes(9216ull << 20), @"in apps", nil, [NSString stringWithFormat:@"%@ · 40%% CPU · 1 agent working · Proactive", MMPlural(9, @"app")])];
    [m addItem:NSMenuItem.separatorItem];
    [m addItem:MMTextItem(@"Watching 9 apps. Quits nothing on its own. Memory pressure is high, so quitting apps helps now. "
                          @"Spotify and Slack lead the close list, and nothing uses them. Figma stays, because Claude Code started it and is working.", MMMaxSummaryLines)];
    [m addItem:NSMenuItem.separatorItem];
    [m addItem:MMActionItem(@"Quit Apps", [NSString stringWithFormat:@"%@, %@", MMPlural(3, @"app"), MMBytes(2540ull << 20)], @selector(copy:), nil)];
    [m addItem:MMActionItem(@"Trim Tabs", MMPlural(1, @"browser"), @selector(copy:), nil)];

    MMCard *spotify = Card(@"Spotify", MMMarkGoes, @"Goes on Quit Apps.", @"It is on the close list, and nothing uses it. Restore opens it again.");
    [spotify fact:@"Uses" value:[NSString stringWithFormat:@"%@ · 6%% CPU", MMBytes(1310ull << 20)]];
    [spotify fact:@"Energy" value:@"in the top three"];
    [spotify fact:@"Processes" value:@"9"];
    [spotify fact:@"List" value:@"close list"];
    [spotify action:Act(@"Quit")];
    [spotify action:Act(@"Always Keep")];
    [spotify action:Act(@"Leave Unsorted")];

    MMCard *slack = Card(@"Slack", MMMarkBlocked, @"Did not quit.", @"It may be asking to save. Force Quit closes it now, and unsaved changes are lost.");
    [slack fact:@"Uses" value:[NSString stringWithFormat:@"%@ · 2%% CPU", MMBytes(820ull << 20)]];
    [slack fact:@"Processes" value:@"7"];
    [slack fact:@"List" value:@"close list"];
    [slack action:Act(@"Force Quit")];
    [slack action:Act(@"Always Keep")];
    [slack action:Act(@"Leave Unsorted")];

    MMCard *chrome = Card(@"Google Chrome", MMMarkQuiet, @"Stays.", @"Browsers are trimmed, not quit. Trim Tabs closes noise tabs such as youtube.com.");
    [chrome fact:@"Uses" value:[NSString stringWithFormat:@"%@ · 18%% CPU", MMBytes(2450ull << 20)]];
    [chrome fact:@"Energy" value:@"uses the most energy"];
    [chrome fact:@"Processes" value:@"31"];
    [chrome fact:@"List" value:@"close list"];
    [chrome action:Act(@"Quit")];
    [chrome action:Act(@"Trim Tabs")];
    [chrome action:Act(@"Always Keep")];
    [chrome action:Act(@"Leave Unsorted")];

    MMCard *figma = Card(@"Figma", MMMarkWorking, @"Stays.", @"Claude Code started it and is working. MinMacs looks again once the agent is idle.");
    [figma fact:@"Uses" value:[NSString stringWithFormat:@"%@ · 9%% CPU", MMBytes(1130ull << 20)]];
    [figma fact:@"Energy" value:@"in the top three"];
    [figma fact:@"Processes" value:@"6"];
    [figma fact:@"List" value:@"close list"];
    [figma action:MMDimmedItem(@"Quit", @"in use")];
    [figma action:Act(@"Always Keep")];
    [figma action:Act(@"Leave Unsorted")];

    MMAddSection(m, @"Will quit", @[
        Row(s, @"spotify", @"Spotify", nil, @[MMBytes(1310ull << 20), @"6% CPU"], MMMarkGoes, spotify),
        Row(s, @"slack", @"Slack", nil, @[MMBytes(820ull << 20), @"2% CPU", @"did not quit"], MMMarkBlocked, slack),
        Row(s, @"photos", @"Photos", nil, @[MMBytes(410ull << 20), @"0% CPU"], MMMarkGoes, nil)]);
    MMAddSection(m, @"Browsers", @[Row(s, @"chrome", @"Google Chrome", nil, @[MMBytes(2450ull << 20), @"18% CPU", @"trims noise tabs"], MMMarkQuiet, chrome)]);
    MMAddSection(m, @"Spared", @[
        Row(s, @"figma", @"Figma", nil, @[MMBytes(1130ull << 20), @"9% CPU", @"Claude Code works"], MMMarkWorking, figma),
        Row(s, @"notion", @"Notion", nil, @[MMBytes(640ull << 20), @"1% CPU", @"serving :51789"], MMMarkWorking, nil)]);
    MMAddSection(m, @"Agents", @[
        Row(s, @"claude", @"Claude Code", nil, @[@"acme-web", MMBytes(720ull << 20), @"working"], MMMarkWorking, nil),
        Row(s, @"codex", @"Codex", nil, @[@"orbit-api", MMBytes(180ull << 20), @"idle"], MMMarkQuiet, nil)]);
    [m addItem:NSMenuItem.separatorItem];
    [m addItem:MMMoreItem(@[MMActionItem(@"Restore 1 Closed Item", @"now", @selector(copy:), nil), Act(@"Edit Rules…")])];
    MMAddFooter(m, nil);
    s.menu = m;
    return s;
}

/// One holder for the Insomnia subjects.
static MMINHolder *Holder(NSString *name, NSString *project, pid_t pid, BOOL working, NSTimeInterval idle, NSString *why) {
    MMINHolder *h = [MMINHolder new];
    h.kind = @"agent"; h.name = name; h.project = project; h.pid = pid; h.working = working; h.idleFor = idle; h.why = why; h.held = YES;
    h.findingID = [NSString stringWithFormat:@"insomnia:agent:%@:%@", name, project];
    h.keyString = [NSString stringWithFormat:@"%d:1761000000", pid];
    return h;
}

/// One remote host for the Server Mode subjects.
static MMINServer *Remote(NSString *hostID, NSString *name, pid_t pid, NSString *how, NSInteger attached, NSString *what) {
    MMINServer *v = [MMINServer new];
    v.hostID = hostID; v.name = name; v.pid = pid; v.how = how; v.attached = attached; v.sessionWhat = what; v.available = YES;
    v.findingID = [@"insomnia:serving:" stringByAppendingString:hostID];
    v.keyString = pid > 1 ? [NSString stringWithFormat:@"%d:1761000000", pid] : nil;
    return v;
}

/// Insomnia's own menu and cards, built by Sources/Experts/Insomnia/MMINMenu.m and MMINServing.m from a fixture state
/// and drawn by the shell's Sources/UI/MMSpecMenu, as the app draws them. kind: working, quiet, low, sleeps, and for
/// Server Mode server, attached, paused and nudge.
static Subject *InsomniaLike(NSString *kind) {
    Subject *s = [Subject new]; s.cards = [NSMutableDictionary new]; s.cardMenus = [NSMutableDictionary new]; s.order = [NSMutableArray new];
    s.name = [kind isEqualToString:@"working"] ? @"insomnia" : [@"insomnia-" stringByAppendingString:kind];
    MMINState *st = [MMINState new];
    st.prefs = [MMINPrefs defaults]; st.clocks = [MMINClocks new]; st.at = NSDate.date;
    st.onAC = YES; st.online = YES; st.batteryPercent = 80; st.laptop = YES; st.thermal = NSProcessInfoThermalStateNominal;
    st.prefs.lid = YES; st.watched = 3;
    if ([kind isEqualToString:@"working"]) {
        MMINHolder *claude = Holder(@"Claude Code", @"acme-web", 5100, YES, 0, @"status file busy");
        claude.linkExpert = @"minmacs"; claude.linkFindingID = @"minmacs:agent:claude-code:fixture-1"; claude.linkValue = @"Claude Code, working";
        st.holders = @[claude, Holder(@"Codex", @"orbit-api", 5200, NO, 4 * 60, @"newest turn completed")];
        st.holding = YES; st.lidLive = YES; st.lidWanted = YES; st.asserted = 2;
    } else if ([kind isEqualToString:@"quiet"]) {
        st.onAC = NO; st.batteryPercent = 63; st.online = NO; st.lidClosed = YES;
        st.clocks.unpluggedAt = [NSDate dateWithTimeIntervalSinceNow:-42 * 60 - 30]; st.clocks.offlineAt = [NSDate dateWithTimeIntervalSinceNow:-18 * 60 - 30];
        st.holders = @[Holder(@"Claude Code", @"acme-web", 5100, NO, 4 * 60, @"status file idle")];
        st.holding = YES; st.releaseIn = 6 * 60; st.asserted = 1;
        st.pauseReason = @"offline too long";
    } else if ([kind isEqualToString:@"low"]) {
        st.onAC = NO; st.batteryPercent = 15; st.lowBattery = YES;
        st.clocks.unpluggedAt = [NSDate dateWithTimeIntervalSinceNow:-3 * 3600];
        MMINHolder *claude = Holder(@"Claude Code", @"acme-web", 5100, YES, 0, @"status file busy");
        claude.held = NO;
        st.holders = @[claude];
        st.pauseReason = @"low battery";
    } else if ([kind isEqualToString:@"server"]) {
        // Server Mode on, on the charger with the lid rule in place: always awake, and the lid can close.
        st.prefs.lid = NO; st.prefs.server = YES; st.watched = 0; st.lidRule = YES;
        st.servers = @[Remote(@"rex", @"Rex Server", 81589, @"connected to its relay", 0, nil)];
        st.serverLive = YES; st.serverLid = YES; st.holding = YES; st.lidLive = YES; st.lidWanted = YES; st.asserted = 1;
    } else if ([kind isEqualToString:@"attached"]) {
        // Server Mode on with three Rex sessions open and Remote Login on, on battery, the lid closed.
        st.prefs.lid = NO; st.prefs.server = YES; st.watched = 0; st.onAC = NO; st.batteryPercent = 64; st.lidClosed = YES; st.lidRule = YES;
        st.clocks.unpluggedAt = [NSDate dateWithTimeIntervalSinceNow:-25 * 60];
        st.servers = @[Remote(@"rex", @"Rex Server", 81589, @"connected to its relay", 3, @"zsh"),
                       Remote(@"remote-login", @"Remote Login", 0, @"Remote Login is on", 0, nil)];
        st.serverLive = YES; st.serverLid = YES; st.holding = YES; st.lidLive = YES; st.lidWanted = YES; st.asserted = 1;
    } else if ([kind isEqualToString:@"paused"]) {
        // Offline past the guard: Server Mode breaks, and resumes on its own once the network is back.
        st.prefs.lid = NO; st.prefs.server = YES; st.watched = 0; st.online = NO; st.lidRule = YES;
        st.clocks.offlineAt = [NSDate dateWithTimeIntervalSinceNow:-20 * 60];
        MMINServer *rex = Remote(@"rex", @"Rex Server", 81589, @"running, not reachable now", 0, nil);
        rex.available = NO;
        st.servers = @[rex];
        st.serverPause = @"offline for 15 min";
    } else if ([kind isEqualToString:@"nudge"]) {
        // Server Mode off while Rex Server could serve: one quiet suggestion, and the Mac sleeps as usual.
        st.prefs.lid = NO; st.watched = 0; st.lidRule = YES;
        st.servers = @[Remote(@"rex", @"Rex Server", 81589, @"connected to its relay", 1, @"zsh")];
    } else {
        st.prefs.lid = NO; st.watched = 1;
    }
    st.at = NSDate.date;   // after the clocks, so the fixture's minutes read as written
    MMINView *v = [MMINView new];
    v.state = st;
    v.act = ^(NSString *what, NSString *key) {};
    MMMenuSpec *spec = MMINMenu(v);
    NSMenu *m = MMMenuFromSpec(spec, ^MMCardSpec *(NSString *fid) { return MMINCard(v, fid); }, nil, nil);
    NSMutableArray *fids = [NSMutableArray new];
    for (MMINHolder *h in st.holders) [fids addObject:h.findingID];
    if (st.prefs.server) [fids addObject:MMINServerFindingID];
    for (MMINServer *x in st.servers) [fids addObject:x.findingID];
    if (st.prefs.lid) [fids addObject:MMINLidFindingID];
    for (NSMenuItem *i in m.itemArray) {
        if (!i.submenu || i.view) continue;
        for (NSString *fid in fids) {
            MMCardSpec *c = MMINCard(v, fid);
            NSString *rowName = [fid isEqualToString:MMINLidFindingID] ? @"Lid override" : [c.title componentsSeparatedByString:@" in "].firstObject;
            if (![i.title containsString:rowName] || s.cardMenus[fid]) continue;
            NSString *k = [fid isEqualToString:MMINLidFindingID] ? @"lid" : [[rowName stringByReplacingOccurrencesOfString:@" " withString:@"-"] lowercaseString];
            s.cards[k] = MMCardFromSpec(c);
            s.cardMenus[k] = i.submenu;
            [s.order addObject:k];
            break;
        }
    }
    s.menu = m;
    return s;
}

#pragma mark Settings

/// The Settings window's fixture: the five experts of one Mac, saying what the two menus above say.
static MMSettings *SettingsLike(void) {
    MMSettings *s = [MMSettings new];
    MMSettingsExpert *mm = [MMSettingsExpert expert:@"minmacs" name:@"MinMacs" symbol:@"gauge.with.dots.needle.33percent"];
    mm.headline = @"9.8 GB of memory in use · 3 agents working"; mm.mode = @"proactive";
    MMSettingsExpert *lh = [MMSettingsExpert expert:@"locohost" name:@"LocoHost" symbol:@"server.rack"];
    lh.headline = [NSString stringWithFormat:@"%@ in servers · %@ · 2 quiet", MMBytes(3573ull << 20), MMPlural(7, @"localhost")]; lh.mode = @"eager";
    lh.summary = @"The docs refresh server goes at 18:00, after a quiet afternoon.";
    MMSettingsExpert *wf = [MMSettingsExpert expert:@"workforest" name:@"WorkForest" symbol:@"tree"];
    wf.headline = [NSString stringWithFormat:@"%@ in %@ · %@ to remove", MMPlural(13, @"worktree"), MMPlural(2, @"repo"), MMBytes(5440ull << 20)]; wf.mode = @"proactive";
    MMSettingsExpert *nn = [MMSettingsExpert expert:@"noonoo" name:@"Noo-Noo" symbol:@"sparkles"];
    nn.headline = [NSString stringWithFormat:@"%@ of caches and build output", MMBytes(21ull << 30)]; nn.mode = @"idle"; nn.iconVisible = NO;
    MMSettingsExpert *in = [MMSettingsExpert expert:@"insomnia" name:@"Insomnia" symbol:@"cup.and.saucer"];
    in.headline = @"Keeps the Mac awake for 2 working agents";
    // Insomnia's own pane. A battery guard the CLI set to a number the list lacks shows as that number.
    MMINPrefs *inPrefs = [MMINPrefs defaults];
    inPrefs.minBattery = 35;
    in.prefs = MMINPrefSpecs(inPrefs);
    s.experts = @[mm, lh, wf, nn, in];
    s.model = @"auto"; s.oneIcon = NO; s.openAtLogin = YES;
    s.onIcon = ^(NSString *e, BOOL v) {}; s.onMode = ^(NSString *e, NSString *m) {}; s.onModel = ^(NSString *m) {};
    s.onOneIcon = ^(BOOL on) {}; s.onOpenAtLogin = ^(BOOL on) {}; s.onOpenMenu = ^(NSString *e, NSView *v) {};
    s.onPref = ^(NSString *e, NSString *k, NSNumber *v) {};
    return s;
}

/// Single-line labels whose text is wider than their frame, so the render can say nothing is cut off.
static NSArray<NSString *> *CutLabels(NSView *root) {
    NSMutableArray *cut = [NSMutableArray new];
    NSMutableArray *todo = [NSMutableArray arrayWithObject:root];
    while (todo.count) {
        NSView *v = todo.lastObject; [todo removeLastObject];
        if ([v isKindOfClass:NSTextField.class]) {
            NSTextField *t = (NSTextField *)v;
            BOOL wraps = t.cell.wraps || t.maximumNumberOfLines != 1;
            if (!t.stringValue.length) continue;
            if (!wraps && t.attributedStringValue.size.width > t.frame.size.width + 1) [cut addObject:t.stringValue];
            // A wrapping label needs the height of all its lines at its width.
            CGFloat need = ceil([t.attributedStringValue boundingRectWithSize:NSMakeSize(t.frame.size.width - 4, 10000)
                                                                     options:NSStringDrawingUsesLineFragmentOrigin].size.height);
            if (wraps && need > t.frame.size.height + 1) [cut addObject:t.stringValue];
        }
        [todo addObjectsFromArray:v.subviews];
    }
    return cut;
}

#pragma mark Status items

/// Each expert's icon at the one point size, its badge beside it as the menu bar shows it, then its accessibility label.
static NSView *StatusStrip(NSArray<NSArray *> *experts) {
    NSView *c = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, MMMenuWidth, 12 + 26 * experts.count)];
    CGFloat y = c.frame.size.height - 6 - 22;
    for (NSArray *e in experts) {
        NSString *label = MMStatusLabel(e[0], e[2]);
        NSImageView *iv = [NSImageView imageViewWithImage:MMStatusImage(e[1], label)];
        iv.contentTintColor = NSColor.labelColor;
        iv.frame = NSMakeRect(14, y, 22, 22); [c addSubview:iv];
        NSString *badge = MMStatusBadge(e[3]);
        if (badge) {
            NSTextField *b = [NSTextField labelWithString:badge];
            b.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular];
            b.frame = NSMakeRect(38, y + 3, 30, 16); [c addSubview:b];
        }
        NSTextField *t = [NSTextField labelWithString:label];
        t.font = [NSFont systemFontOfSize:12]; t.textColor = NSColor.secondaryLabelColor; t.lineBreakMode = NSLineBreakByTruncatingTail;
        t.frame = NSMakeRect(76, y + 3, MMMenuWidth - 90, 16); [c addSubview:t];
        y -= 26;
    }
    return c;
}

/// One fixture clutter row for the Noo-Noo subject.
static MMNNRow *Clutter(NSString *fid, NSString *name, NSString *owner, NSString *state, MMNNSection section, uint64_t freedMB, uint64_t onDiskMB, NSTimeInterval idle) {
    MMNNRow *r = [MMNNRow new];
    r.findingID = [@"noonoo:clutter:" stringByAppendingString:fid]; r.kindID = fid; r.name = name; r.owner = owner; r.ownerState = state;
    r.section = section; r.freed = freedMB << 20; r.allocated = onDiskMB << 20; r.members = 1;
    r.lastUsed = [NSDate dateWithTimeIntervalSinceNow:-idle];
    r.actionTitle = @"Move to Trash"; r.undoWords = @"It goes to the Trash, and Undo moves it back.";
    return r;
}

/// Noo-Noo's own menu and cards, built by Sources/Experts/NooNoo/MMNNMenu from fixture rows, and drawn by the kit.
/// The Mac is the one the LocoHost subject shows: the search worktree of acme-web is squash-merged.
static NSString *const kChromeCloneNote = @"12 Chrome clones on disk. Cached count was 47.";

static Subject *NooNooLike(NSMenu **chromeCloneMenu) {
    Subject *s = [Subject new]; s.name = @"noonoo"; s.cards = [NSMutableDictionary new]; s.cardMenus = [NSMutableDictionary new]; s.order = [NSMutableArray new];
    MMNNRow *next = Clutter(@"search-next", @".next", @"search", @"squash-merged", MMNNFinished, 3170, 3170, 6 * 86400);
    next.folder = YES;
    next.ownerLinkExpert = @"workforest"; next.ownerLinkID = @"workforest:worktree:search"; next.rebuild = @"next build, minutes"; next.goesOnItsOwn = YES;
    MMNNRow *nm = Clutter(@"search-nm", @"node_modules", @"search", @"squash-merged", MMNNFinished, 3, 1536, 6 * 86400);
    nm.folder = YES;
    nm.ownerLinkExpert = @"workforest"; nm.ownerLinkID = @"workforest:worktree:search"; nm.rebuild = @"pnpm install from the store, seconds with a warm store"; nm.goesOnItsOwn = YES;
    MMNNRow *onb = Clutter(@"onboarding-nm", @"node_modules", @"old-onboarding", @"remote branch deleted", MMNNFinished, 420, 900, 21 * 86400);
    onb.goesOnItsOwn = YES; onb.folder = YES;
    MMNNRow *scratch = Clutter(@"scratch", @"Claude Code scratch", @"session c55990c5", nil, MMNNLeftovers, 3410, 3410, 2 * 86400);
    scratch.why = @"nothing has used it for 2 days"; scratch.rebuild = @"nothing is lost; a session makes its scratch again"; scratch.goesOnItsOwn = YES;
    MMNNRow *fam = Clutter(@"family", @"server-budget-* folders", nil, nil, MMNNLeftovers, 12, 12, 3 * 86400);
    fam.members = 745; fam.why = @"nothing has used it for 3 days"; fam.goesOnItsOwn = YES;
    MMNNRow *gob = Clutter(@"go-build", @"Go build cache", nil, nil, MMNNCaches, 2980, 2980, 3600);
    gob.rebuild = @"slower next builds";
    MMNNRow *pnpm = Clutter(@"pnpm-store", @"pnpm store", nil, nil, MMNNCaches, 5610, 5610, 2 * 3600);
    pnpm.actionTitle = @"Clean with pnpm"; pnpm.undoWords = @"A recovery copy is made first, and Undo copies back what the tool removed.";
    pnpm.rebuild = @"downloads on the next install";
    MMNNRow *pw = Clutter(@"playwright", @"Playwright browsers", @"chromium-1187", nil, MMNNCaches, 2540, 2540, 9 * 86400);
    MMNNRow *live = Clutter(@"checkout-nm", @"node_modules", @"checkout-flow", nil, MMNNKept, 4, 1610, 60);
    live.live = YES; live.folder = YES; live.why = @"an agent works in checkout-flow";
    MMNNRow *tx = Clutter(@"transcripts", @"Claude Code transcripts", @"acme-web", nil, MMNNKept, 2040, 2040, 600);
    tx.kept = YES; tx.ownerSetting = @"Claude Code keeps transcripts for 30 days, set by cleanupPeriodDays"; tx.actionTitle = nil;

    MMNNView *v = [MMNNView new];
    v.rows = @[next, nm, onb, scratch, fam, gob, pnpm, pw, live, tx];
    v.growthLine = MMNNGrowthLine(@"pnpm store", YES, 9.0 * 1073741824 / 14, 14, 0.6 * 1073741824, 9.6 * 1073741824, 1.9, 1073741824);
    v.trashBytes = 2150ull << 20; v.modeName = @"Proactive";
    v.restorable = 1; v.lastClean = [NSDate dateWithTimeIntervalSinceNow:-26 * 60]; v.lastScan = [NSDate dateWithTimeIntervalSinceNow:-12 * 60];
    MMNNHandlers *h = [MMNNHandlers new];
    NSDictionary *cardKeys = @{next.findingID: @"next", scratch.findingID: @"scratch", pnpm.findingID: @"pnpm", live.findingID: @"live", tx.findingID: @"transcripts"};
    // The kit asks for cards in row order, so the rows that got one are matched to the menu's card items in that order.
    NSMutableArray<MMNNRow *> *asked = [NSMutableArray new];
    NSMenu *m = MMMenuFromSpec(MMNNMenuFor(v, h), ^MMCardSpec *(NSString *findingID) {
        if (!cardKeys[findingID]) return nil;
        for (MMNNRow *r in v.rows) if ([r.findingID isEqualToString:findingID]) { [asked addObject:r]; return MMNNCardFor(r, v, h); }
        return nil;
    }, nil, nil);
    NSUInteger n = 0;
    for (NSMenuItem *i in m.itemArray) {
        if (!i.submenu || i.view || !i.submenu.itemArray.firstObject.view || n >= asked.count) continue;
        MMNNRow *r = asked[n++];
        NSString *k = cardKeys[r.findingID];
        s.cards[k] = MMCardFromSpec(MMNNCardFor(r, v, h));
        s.cardMenus[k] = i.submenu;
        [s.order addObject:k];
    }
    s.menu = m;
    v.chromeCloneLine = kChromeCloneNote;
    *chromeCloneMenu = MMMenuFromSpec(MMNNMenuFor(v, h), nil, nil, nil);
    Check(s.order.count == cardKeys.count, @"noonoo: every fixture card hangs under its row", [NSString stringWithFormat:@"%lu of %lu", (unsigned long)s.order.count, (unsigned long)cardKeys.count]);
    Check([v.growthLine isEqualToString:@"The pnpm store grew 9.0 GB in 14 days."], @"noonoo: the growth line reads as measured", v.growthLine);
    return s;
}

#pragma mark Shell

// The app shell draws every expert's menu from the specs of Core/MMExpert.h through Sources/UI/MMSpecMenu.
// These subjects are specs, as an expert hands them over, so the render checks what the menu bar shows.

static MMRowSpec *SRow(NSString *name, NSArray *facts, MMRowMark mark, NSString *fid) {
    MMRowSpec *r = [MMRowSpec new]; r.name = name; r.facts = facts; r.mark = mark; r.findingID = fid; return r;
}
static MMSectionSpec *SSection(NSString *title, NSArray *rows) { MMSectionSpec *s = [MMSectionSpec new]; s.title = title; s.rows = rows; return s; }
static MMActionSpec *SAct(NSString *title, NSString *tail) { return [MMActionSpec title:title tail:tail run:^(BOOL option) {}]; }

static MMMenuSpec *LocoHostSpec(void) {
    MMMenuSpec *m = [MMMenuSpec new];
    m.headerBig = MMBytes(2117ull << 20); m.headerUnit = @"in servers";
    m.headerLine = [NSString stringWithFormat:@"%@ · 2 in use · 1 quiet · Proactive", MMPlural(3, @"localhost")];
    m.summary = @"The docs server has been quiet since lunch and goes at the next review. The checkout server is in use from Safari.";
    MMActionSpec *close = SAct(@"Close Idle", [NSString stringWithFormat:@"%@, %@", MMPlural(1, @"server"), MMBytes(512ull << 20)]);
    close.optionTitle = @"Force Close Idle";
    m.actions = @[close, SAct(@"Review Now", MMAgo([NSDate dateWithTimeIntervalSinceNow:-9 * 60]))];
    m.sections = @[SSection(@"In use", @[SRow(@"checkout-flow", @[@"Vite", MMBytes(905ull << 20), @"in Safari"], MMRowMarkWorking, @"checkout"),
                                         SRow(@"orbit-api", @[@"Next.js", MMBytes(700ull << 20), @"used 4m ago"], MMRowMarkRecent, nil)]),
                   SSection(@"Quiet", @[SRow(@"docs", @[@"Vite", MMBytes(512ull << 20), @"goes at the next review"], MMRowMarkGoes, @"docs")])];
    m.more = @[SAct(@"Recently Stopped", nil)];
    return m;
}

static MMMenuSpec *MinMacsSpec(void) {
    MMMenuSpec *m = [MMMenuSpec new];
    m.headerBig = MMBytes(9800ull << 20); m.headerUnit = @"of memory in use";
    m.headerLine = @"3 agents working · 2 apps to quit · Proactive";
    m.summary = @"Two apps have been in the background all day. Claude Code works in two sessions.";
    MMActionSpec *quit = SAct(@"Quit Idle Apps", [NSString stringWithFormat:@"%@, %@", MMPlural(2, @"app"), MMBytes(1400ull << 20)]);
    MMActionSpec *trim = SAct(@"Trim Browser Tabs", nil); trim.disabledReason = @"no noise tabs";
    m.actions = @[quit, trim];
    m.sections = @[SSection(@"Agents", @[SRow(@"Claude Code", @[@"checkout-flow", MMBytes(610ull << 20), @"working"], MMRowMarkWorking, nil),
                                         SRow(@"Codex", @[@"orbit-api", MMBytes(220ull << 20), @"waits on you"], MMRowMarkBlocked, nil)]),
                   SSection(@"Apps to quit", @[SRow(@"Keynote", @[@"Apple", MMBytes(900ull << 20), @"idle 6h"], MMRowMarkGoes, @"keynote"),
                                               SRow(@"Photoshop", @[@"Adobe", MMBytes(500ull << 20), @"idle 3h"], MMRowMarkGoes, nil)])];
    return m;
}

static MMCardSpec *SCard(NSString *fid) {
    MMCardSpec *c = [MMCardSpec new];
    if ([fid isEqualToString:@"checkout"]) {
        c.title = @"Vite dev server for the acme-web checkout flow"; c.statusWord = @"Stays."; c.mark = MMRowMarkWorking;
        c.statusText = @"Safari has it open. Proactive looks again after 30 minutes of quiet.";
        MMCardFact *wt = [MMCardFact label:@"Worktree" value:@"checkout-flow, in use"]; wt.linkExpert = @"WorkForest"; wt.linkFindingID = @"workforest:worktree:checkout-flow";
        c.facts = @[[MMCardFact label:@"Where" value:@"cmux, tab “checkout”"], [MMCardFact label:@"Up" value:@"3h 12m, started by pnpm dev"],
                    [MMCardFact label:@"Uses" value:[NSString stringWithFormat:@"%@ · 4%% CPU", MMBytes(905ull << 20)]], wt];
        MMActionSpec *stop = SAct(@"Stop", nil); stop.optionTitle = @"Force Stop";
        c.actions = @[SAct(@"Go to “checkout”", nil), SAct(@"Open localhost:3000", nil), SAct(@"Keep for 4 Hours", nil), stop, SAct(@"Copy URL", nil)];
    } else if ([fid isEqualToString:@"docs"]) {
        c.title = @"Vite dev server for the acme-web docs"; c.statusWord = @"Goes at the next review."; c.mark = MMRowMarkGoes;
        c.statusText = @"Quiet for 3 hours, and no agent uses it. Restore starts it again.";
        c.facts = @[[MMCardFact label:@"Where" value:@"Terminal, tab “docs”"], [MMCardFact label:@"Up" value:@"1d 2h, started by pnpm docs"],
                    [MMCardFact label:@"Git" value:@""]];
        c.noteBy = @"Haiku says idle"; c.note = @"Nobody has opened the docs site since it started yesterday.";
        MMActionSpec *go = SAct(@"Go to Tab", nil); go.disabledReason = @"the tab has closed";
        c.actions = @[go, SAct(@"Keep for 4 Hours", nil), SAct(@"Stop", nil)];
    } else {
        c.title = @"Keynote"; c.statusWord = @"Goes at 18:00."; c.mark = MMRowMarkGoes;
        c.statusText = @"In the background for 6 hours with no window in use.";
        c.facts = @[[MMCardFact label:@"Uses" value:[NSString stringWithFormat:@"%@ · 0%% CPU", MMBytes(900ull << 20)]],
                    [MMCardFact label:@"Energy" value:@"uses little energy"]];
        c.actions = @[SAct(@"Quit", nil), SAct(@"Keep Today", nil)];
    }
    return c;
}

// What the first look at the real window found, as checks. In a file of its own, so this one does not grow.
#include "render-window-look.m"
#include "render-window-open.m"
#include "render-window-shown.m"
#include "render-window-polish.m"
#include "render-window-projects.m"
#include "render-window-log.m"
#include "render-window-caches.m"
#include "render-window-rest.m"
#include "render-window-agents.m"
#include "render-window-self.m"
#include "render-window-press.m"
#include "render-window-pulls.m"
#include "render-window-week.m"
#include "render-window-ask.m"
#include "render-window-menu.m"
#include "render-window-insides.m"
#include "render-window-perms.m"

/// The window that opens from the icon, issue #62, in its own folder: it is wider than a menu, and dark glass in every
/// appearance, so it is drawn in dark and in dark with Increase Contrast. Each PNG is <fixture>-<state>-<appearance>.
static void RenderWindow(NSString *out, NSDictionary<NSString *, NSAppearance *> *appearances, NSMutableArray *unwritten) {
    NSString *dir = [out stringByAppendingPathComponent:@"window"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    // fixture, state, the row the pointer rests on
    NSArray<NSArray *> *shots = @[@[@"busy", @"main", @""], @[@"busy", @"server", @"server:6006"], @[@"busy", @"worktree", @"worktree:fix-auth-redirect"],
                                  @[@"busy", @"settings", @""], @[@"removal", @"settings", @""], @[@"quiet", @"main", @""], @[@"quiet", @"server", @"server:3001"],
                                  @[@"peak", @"main", @""], @[@"peak", @"worktree", @"worktree:notes-export"],
                                  @[@"running", @"main", @""], @[@"done", @"main", @""], @[@"empty", @"main", @""],
                                  // Fixes that give back one side only: the dock shows that side alone, never a zero beside it.
                                  @[@"memory-only", @"main", @""], @[@"disk-only", @"main", @""],
                                  // From the first look at the real window: one minute in with an empty disk side and nobody asking,
                                  // twelve minutes in with nothing to fix and a look-back, and names longer than their column.
                                  @[@"young", @"main", @""], @[@"calm", @"main", @""], @[@"long", @"main", @""], @[@"long", @"agent", @"agent:long"],
                                  // The first launch: the welcome alone, with the switch on and off.
                                  @[@"welcome", @"main", @""], @[@"welcome-off", @"main", @""],
                                  // The welcome a person meets who used MinMacs for more than a day before it.
                                  @[@"welcome-watched", @"main", @""],
                                  // DESIGN rule 16: 169 temp-folder families and four sessions' scratch, each kin one row, and its story.
                                  @[@"caches", @"main", @""], @[@"caches", @"families", @"kin:noonoo:tmpdir-families"], @[@"caches", @"scratch", @"kin:noonoo:claude-code-scratch"],
                                  @[@"caches", @"chrome-clones", @""],
                                  // An agent's story: one with every fact, with Go to and its links, and one with almost none.
                                  @[@"agents", @"agent-full", @"agent:3"], @[@"agents", @"agent-sparse", @"agent:2"],
                                  // And one whose session MinMacs could not read: the story says why, issue #183.
                                  @[@"agents", @"agent-unread", @"agent:5"],
                                  // The disk's pace: filling, and how long until full, with freed apart from in the Trash.
                                  @[@"pace", @"main", @""], @[@"pace-urgent", @"main", @""], @[@"pace-urgent", @"settings", @""]];
    shots = [shots arrayByAddingObjectsFromArray:WindowPolishShots()];
    shots = [shots arrayByAddingObjectsFromArray:WindowLogShots()];
    shots = [shots arrayByAddingObjectsFromArray:WindowPressShots()];
    shots = [shots arrayByAddingObjectsFromArray:WindowWeekShots()];
    shots = [shots arrayByAddingObjectsFromArray:WindowAskShots()];
    shots = [shots arrayByAddingObjectsFromArray:WindowSelfShots()];
    shots = [shots arrayByAddingObjectsFromArray:WindowRestShots()];
    for (NSString *mode in @[@"dark", @"contrast-dark"]) {
        NSAppearance *ap = appearances[mode];
        if (!ap) continue;
        MMWindowForceContrast([mode hasPrefix:@"contrast"]);
        for (NSArray *shot in shots) {
            MMWindowView *v = [[MMWindowView alloc] initWithFrame:NSMakeRect(0, 0, MMWindowSize.width, MMWindowSize.height)];
            v.drawsBacking = YES;
            MMWindowModel *model = PolishFixture(shot[0]);
            if ([shot[1] isEqualToString:@"chrome-clones"])
                model.diskGroups.lastObject.note = kChromeCloneNote;
            v.model = model;
            if ([shot[2] length]) v.pointedRow = shot[2];
            v.showsSettings = [shot[1] isEqualToString:@"settings"];
            v.pointsAtFix = [shot[1] isEqualToString:@"fix"];
            LogShotState(v, shot[1]);
            PressShotState(v, shot[1]);
            WeekShotState(v, shot[1]);
            AskShotState(v, shot[1]);
            NSString *path = [dir stringByAppendingFormat:@"/%@-%@-%@.png", shot[0], shot[1], mode];
            if (!MMRenderView(v, path, ap)) [unwritten addObject:path.lastPathComponent];
        }
        // Start pressed before the first snapshot came: the window says it is looking until the first numbers arrive.
        MMWindowView *v = [[MMWindowView alloc] initWithFrame:NSMakeRect(0, 0, MMWindowSize.width, MMWindowSize.height)];
        v.drawsBacking = YES;
        MMWindowModel *bare = [MMWindowModel new];
        bare.welcome = MMWindowFixture(@"welcome").welcome;
        v.model = bare;
        [v.welcomeView pressStart];
        NSString *path = [dir stringByAppendingFormat:@"/welcome-started-%@.png", mode];
        if (!MMRenderView(v, path, ap)) [unwritten addObject:path.lastPathComponent];
        // The busy day's disk side with too little room for one line a project: the rows that wait are told once, at
        // the foot. The side ends where the list was cut, so the window shows the list a little above its dock.
        for (NSNumber *height in @[@330, @410]) {
            MMWindowView *tight = [[MMWindowView alloc] initWithFrame:NSMakeRect(0, 0, MMWindowSize.width, MMWindowSize.height)];
            tight.drawsBacking = YES;
            tight.model = MMWindowFixture(@"busy");
            MMWindowListView *disk = WindowLists(tight).lastObject;
            disk.frame = NSMakeRect(disk.frame.origin.x, disk.frame.origin.y, disk.frame.size.width, height.doubleValue);
            NSString *tightPath = [dir stringByAppendingFormat:@"/busy-projects-%@-%@.png", height, mode];
            if (!MMRenderView(tight, tightPath, ap)) [unwritten addObject:tightPath.lastPathComponent];
        }
        MMWindowForceContrast(NO);
    }
    // A worktree's story with its pull request: open with checks passing, merged, none and still looking.
    RenderWindowPulls(dir, appearances, unwritten);
    // An app row's insides: cmux closed and open, its story, a tab pointed at and picked, looking and unreachable.
    RenderWindowInsides(dir, appearances, unwritten);
    RenderWindowRestOpen(dir, appearances, unwritten);
    // The words: no old app name, nothing that claims a result, nothing that says a delete cannot be taken back, no asides.
    NSArray<NSString *> *banned = @[@"LocoHost", @"WorkForest", @"Noo-Noo", @"NooNoo", @"Insomnia", @"for good", @"forever", @"permanently",
                                    @"is clean", @"all clean", @"All clear", @"optimized", @"(", @")"];
    for (NSString *name in @[@"quiet", @"busy", @"peak", @"running", @"done", @"empty", @"young", @"calm", @"long", @"removal", @"welcome", @"welcome-watched", @"measuring", @"caches", @"agents", @"rest", @"rest-calm", @"rest-growing", @"log-empty", @"log-new", @"log-busy", @"log-undo", @"week", @"week-young", @"week-gap", @"self", @"self-cpu", @"self-memory", @"self-wakeups", @"pace", @"pace-urgent"]) {
        MMWindowModel *m = MMWindowFixture(name);
        NSMutableArray *bad = [NSMutableArray new];
        for (NSString *s in [MMWindowView shownStrings:m])
            for (NSString *b in banned) if ([s rangeOfString:b options:NSCaseInsensitiveSearch].location != NSNotFound) [bad addObject:s];
        Check(bad.count == 0, [NSString stringWithFormat:@"window %@: no shown string holds a banned phrase or an old app name", name], [bad componentsJoinedByString:@" | "]);
        // Memory and disk are two numbers: no fix title and no gain adds them into one.
        Check(m.ring.memoryTotal > 0 && m.ring.diskTotal > 0 && [m row:@"no such row"] == nil, [NSString stringWithFormat:@"window %@: the fixture has a ring and finds no row for an unknown key", name], @"");
    }
    MMWindowModel *busy = MMWindowFixture(@"busy");
    NSInteger rows = 0;
    for (NSArray<MMWindowGroup *> *side in @[busy.memoryGroups, busy.diskGroups]) for (MMWindowGroup *g in side) rows += g.rows.count;
    Check(rows == 72 && busy.fixCount == 5, @"window busy: 20 servers, 16 agents, 15 apps and helpers, 16 worktrees, 5 caches and 5 fixes",
          [NSString stringWithFormat:@"%ld rows, %ld fixes", (long)rows, (long)busy.fixCount]);
    Check(MMWindowFixture(@"empty").fixCount == 0 && MMWindowFixture(@"running").run.running && !MMWindowFixture(@"done").run.running && MMWindowFixture(@"done").run.endTitle.length,
          @"window: the empty day has no fix, the running day runs, the done day ended", @"");
    WindowLookChecks();
    WindowPolishChecks();
    WindowProjectsChecks();
    WindowWelcomeChecks();
    WindowWelcomeGuardChecks();
    WindowShownChecks();
    WindowLogChecks();
    WindowCachesChecks();
    WindowRestChecks();
    WindowRestTreeChecks();
    WindowAgentChecks();
    WindowSelfChecks();
    WindowPressChecks();
    WindowPullsChecks();
    WindowInsidesChecks();
    WindowWeekChecks();
    WindowAskChecks();
    WindowMenuChecks();
    WindowOpenTiming(dir, appearances[@"dark"]);
    InsidesOpenTiming(appearances[@"dark"]);
}

/// The shell's PNGs go in their own folder: each expert's menu and card as the shell builds them, One Icon, the icons.
static void RenderShell(NSString *out, NSDictionary<NSString *, NSAppearance *> *appearances, NSMutableArray *unwritten) {
    NSString *dir = [out stringByAppendingPathComponent:@"shell"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    MMCardProvider cards = ^MMCardSpec *(NSString *fid) { return SCard(fid); };
    MMOneIconPart *mm = [MMOneIconPart new]; mm.name = @"MinMacs"; mm.spec = MinMacsSpec(); mm.cards = cards;
    MMOneIconPart *lh = [MMOneIconPart new]; lh.name = @"LocoHost"; lh.spec = LocoHostSpec(); lh.cards = cards;
    // Five visible experts in One Icon: four sections, and the fifth under More.
    NSMutableArray *five = [NSMutableArray arrayWithObjects:mm, lh, nil];
    for (NSArray *x in @[@[@"WorkForest", @"10.2 GB", @"in worktrees", @"13 worktrees in 2 repos · Proactive", @"promo", @"Squash-merged"],
                         @[@"Noo-Noo", @"4.1 GB", @"of clutter", @"6 caches · 2 build folders · Proactive", @"derived", @"Xcode"],
                         @[@"Insomnia", @"Awake", @"for 1 agent", @"Claude Code works · Proactive", @"claude", @"working"]]) {
        MMMenuSpec *sp = [MMMenuSpec new]; sp.headerBig = x[1]; sp.headerUnit = x[2]; sp.headerLine = x[3];
        sp.sections = @[SSection(@"Rows", @[SRow(x[4], @[x[5]], MMRowMarkQuiet, nil)])];
        MMOneIconPart *p = [MMOneIconPart new]; p.name = x[0]; p.spec = sp; p.cards = cards;
        [five addObject:p];
    }
    NSDictionary<NSString *, NSMenu *> *menus = @{
        @"shell-locohost-menu": MMMenuFromSpec(LocoHostSpec(), cards, nil, nil),
        @"shell-minmacs-menu": MMMenuFromSpec(MinMacsSpec(), cards, @"MinMacs opens at login. Settings can turn that off.", nil),
        @"shell-one-icon": MMOneIconMenu(@[mm, lh], nil, nil),
        @"shell-one-icon-five": MMOneIconMenu(five, nil, nil),
        @"shell-locohost-hover": MMMenuFromSpecOnHover(LocoHostSpec(), ^BOOL(NSString *fid) { return [@[@"checkout", @"docs", @"keynote"] containsObject:fid]; },
                                                       cards, nil, nil),
    };
    // The app's menus build each card on hover, issue #53. Before the hover a row holds its arrow and a card that waits.
    // Drawing it hovers every row, and then it holds what the menu with every card built holds.
    MMCardCheck hasCard = ^BOOL(NSString *fid) { return [@[@"checkout", @"docs", @"keynote"] containsObject:fid]; };
    NSMenu *hover = MMMenuFromSpecOnHover(LocoHostSpec(), hasCard, cards, nil, nil);
    NSInteger waits = 0, arrows = 0;
    for (NSMenuItem *i in hover.itemArray) { arrows += i.submenu && ![i.title hasSuffix:@"More"]; waits += MMCardWaits(i.submenu); }
    NSUInteger builtBefore = MMCardsBuiltOnHover();
    NSInteger eagerArrows = 0;
    for (NSMenuItem *i in menus[@"shell-locohost-menu"].itemArray) eagerArrows += i.submenu && ![i.title hasSuffix:@"More"];
    Check(waits == arrows && arrows == eagerArrows && MMCardsBuiltOnHover() == builtBefore,
          @"shell hover menu: each row with a card has its arrow, and no card is built before a hover",
          [NSString stringWithFormat:@"%ld waiting of %ld arrows, %ld with every card built", (long)waits, (long)arrows, (long)eagerArrows]);
    // A finding that went away between the menu's build and the hover gets one readable line.
    NSMenu *goneMenu = MMMenuFromSpecOnHover(LocoHostSpec(), ^BOOL(NSString *fid) { return [fid isEqualToString:@"checkout"]; },
                                             ^MMCardSpec *(NSString *fid) { return nil; }, nil, nil);
    NSMenu *gone = nil;
    for (NSMenuItem *i in goneMenu.itemArray) if (MMCardWaits(i.submenu)) gone = i.submenu;
    MMLoadCards(goneMenu);
    Check(gone.numberOfItems == 1 && gone.itemArray.firstObject.view != nil && !MMCardWaits(gone),
          @"shell hover menu: a card whose finding went away says so in one line", [NSString stringWithFormat:@"%ld items", (long)gone.numberOfItems]);
    NSDictionary<NSString *, NSMenu *> *cardMenus = @{
        @"shell-card-gone": gone ?: [NSMenu new],
        @"shell-card-checkout": [MMCardFromSpec(SCard(@"checkout")) menu],
        @"shell-card-docs": [MMCardFromSpec(SCard(@"docs")) menu],
        @"shell-card-keynote": [MMCardFromSpec(SCard(@"keynote")) menu],
        @"shell-one-icon-five-more": [menus[@"shell-one-icon-five"] itemWithTitle:@"More"].submenu ?: [NSMenu new],
    };
    for (NSString *k in menus) CheckMenu(menus[k], k);
    for (NSString *k in @[@"checkout", @"docs", @"keynote"]) {
        NSArray *p = [MMCardFromSpec(SCard(k)) layoutProblems];
        Check(p.count == 0, [NSString stringWithFormat:@"shell card %@: follows the card rules", k], [p componentsJoinedByString:@"; "]);
    }
    // A card is one level deep in One Icon too: no row's submenu holds another row with a submenu.
    NSInteger deep = 0;
    for (NSMenuItem *i in menus[@"shell-one-icon"].itemArray) for (NSMenuItem *j in i.submenu.itemArray) if (j.submenu && ![j.title isEqualToString:@"More"]) deep++;
    Check(deep == 0, @"shell one icon: experts never nest, a card is one level deep", [NSString stringWithFormat:@"%ld nested", (long)deep]);
    NSInteger sections = 0;
    for (NSMenuItem *i in menus[@"shell-one-icon"].itemArray) sections += i.isSectionHeader;
    Check(sections == 2, @"shell one icon: one section per visible expert", [NSString stringWithFormat:@"%ld sections", (long)sections]);
    // Five experts: four sections, and the fifth's title, header line and rows under More, with no card there.
    NSInteger fiveSections = 0, moreCards = 0; NSMenuItem *moreItem = nil;
    for (NSMenuItem *i in menus[@"shell-one-icon-five"].itemArray) { fiveSections += i.isSectionHeader; if ([i.title isEqualToString:@"More"]) moreItem = i; }
    for (NSMenuItem *j in moreItem.submenu.itemArray) moreCards += j.submenu != nil;
    Check(fiveSections == 4 && [moreItem.submenu.itemArray.firstObject.title isEqualToString:@"Insomnia"] && moreCards == 0,
          @"shell one icon: past four experts the rest go under More, with no card there",
          [NSString stringWithFormat:@"%ld sections, More starts with %@, %ld cards under More", (long)fiveSections, moreItem.submenu.itemArray.firstObject.title, (long)moreCards]);
    NSArray *experts = @[@[@"MinMacs", @"gauge.with.dots.needle.33percent", @"2 apps to quit", @""], @[@"LocoHost", @"server.rack", @"1 idle server", @"1"]];
    for (NSArray *e in experts) Check(MMStatusImage(e[1], MMStatusLabel(e[0], e[2])) != nil, [NSString stringWithFormat:@"shell: the %@ symbol exists", e[0]], e[1]);
    BOOL first = YES;
    for (NSString *mode in @[@"light", @"dark", @"contrast-light", @"contrast-dark"]) {
        NSAppearance *ap = appearances[mode];
        if (!ap) continue;
        NSMutableDictionary *all = [menus mutableCopy]; [all addEntriesFromDictionary:cardMenus];
        for (NSString *k in all) {
            NSString *path = [dir stringByAppendingFormat:@"/%@-%@.png", k, mode];
            NSArray *cut = MMRenderMenu(all[k], path, ap);
            if (!cut) [unwritten addObject:path.lastPathComponent];
            if (first) Check(cut.count == 0, [k stringByAppendingString:@": no item is cut off"], [cut componentsJoinedByString:@", "]);
        }
        NSString *path = [dir stringByAppendingFormat:@"/shell-status-%@.png", mode];
        if (!MMRenderView(StatusStrip(experts), path, ap)) [unwritten addObject:path.lastPathComponent];
        first = NO;
    }
    // Drawn, the hover menu built every card, so it holds what the menu with every card built up front holds.
    MMLoadCards(hover);
    NSArray *(^cardHeights)(NSMenu *) = ^NSArray *(NSMenu *m) {
        NSMutableArray *h = [NSMutableArray new];
        for (NSMenuItem *i in m.itemArray) if (i.submenu.itemArray.firstObject.view) [h addObject:@(i.submenu.itemArray.firstObject.view.frame.size.height)];
        return h;
    };
    Check([cardHeights(hover) isEqualToArray:cardHeights(menus[@"shell-locohost-menu"])] && hover.numberOfItems == menus[@"shell-locohost-menu"].numberOfItems &&
          MMCardsBuiltOnHover() >= builtBefore + 3,
          @"shell hover menu: after each hover it holds the cards built up front",
          [NSString stringWithFormat:@"%@ against %@", cardHeights(hover), cardHeights(menus[@"shell-locohost-menu"])]);
}

/// The disk explained as -[MMDiskAccount observatorySections] says it, on made-up numbers, people and folders. The render
/// links no Core, so the words are copied; test/noonoo/disk.sh checks the real ones.
static NSArray<NSDictionary *> *ExplainedDisk(BOOL full) {
    NSString *shut = full ? @"Rettighetene stenger dem. Full disktilgang var på da disken ble målt, og åpner dem ikke."
                          : @"Rettighetene stenger dem. Full disktilgang endrer ikke det.";
    NSMutableArray *out = [@[
        @{@"title": @"Slik går tallene opp", @"lines": @[@"320 GiB målt", @"+ 140 GiB uten forklaring", @"= 460 GiB brukt på datavolumet",
            @"Utenom dette bruker macOS, vekselminne og andre volumer 14 GiB av samme disk."]},
        @{@"title": @"Øyeblikksbilder (APFS)", @"lines": @[@"Datavolumet: 2 · 1 fra macOS-oppdatering, 1 fra Time Machine",
            @"macOS-volumet: 1 · 1 fra macOS-oppdatering · utenfor tallet over", @"Størrelsen er ukjent."]},
        @{@"title": @"Hjemmemapper for andre brukere", @"lines": @[@"/Users/kari · eier kari · 12 GiB målt · med i tallet over",
            @"/Users/ola · eier ola · stengt av rettigheter · størrelsen er ukjent"]},
        @{@"title": @"Låste systemmapper", @"lines": @[@"4 mapper · størrelsen er ukjent", @"Eier: root 3, _example 1", shut]},
    ] mutableCopy];
    if (!full) [out addObject:@{@"title": @"Låste mapper i din egen hjemmemappe", @"lines": @[@"1 mappe · størrelsen er ukjent", @"Eier: me 1",
        @"1 mappe ble ikke lest, fordi MinMacs manglet full disktilgang."]}];
    [out addObject:@{@"title": @"Fortsatt ukjent", @"lines": @[@"Ca. 140 GiB",
        @"MinMacs vet ikke hva som tar plassen. Den har ikke målt størrelsen på øyeblikksbilder, låste mapper og slettede filer som fortsatt er åpne."]}];
    NSMutableArray *each = [@[@"/Users/ola · eier ola · stengt av rettigheter", @"/private/var/audit-example · eier root · stengt av rettigheter",
        @"/private/var/db/example-index/a-folder-with-a-long-name · eier _example · stengt av rettigheter",
        @"/private/var/db/example-store · eier root · stengt av rettigheter", @"/private/var/dirs_cleaner · eier root · stengt av rettigheter"] mutableCopy];
    if (!full) [each addObject:@"/Users/me/Documents · eier me · mangler full disktilgang"];
    [out addObject:@{@"title": [NSString stringWithFormat:@"Alle låste mapper (%lu)", (unsigned long)each.count], @"lines": each}];
    return out;
}

/// Observatory at a small size, with and without a current measurement and full disk access, and at its opening size with
/// the whole explanation of the disk: "explained" with Full Disk Access on, "blind" without. The panel
/// picks its glass by the system's appearance names, which the loaded appearances here do not have, so each picture gets
/// the same glass from the same table.
static void RenderObservatory(NSString *out, NSDictionary<NSString *, NSAppearance *> *appearances, NSMutableArray *unwritten) {
    NSDictionary *pulse = @{@"phase": @"normal", @"cpuPct": @12, @"disk": @{@"freeMiB": @20480, @"reclaimMiB": @2867, @"reclaimAgeSec": @120, @"reclaimDirty": @NO}};
    NSDictionary *modes = @{@"light": @(MMHUDLight), @"dark": @(MMHUDDark), @"contrast-light": @(MMHUDHighContrastLight), @"contrast-dark": @(MMHUDHighContrastDark)};
    NSMutableArray *wrong = [NSMutableArray new];
    for (NSString *mode in @[@"light", @"dark", @"contrast-light", @"contrast-dark"]) for (NSString *what in @[@"unseen", @"calm", @"missing", @"stale", @"explained", @"blind"]) {
        MMObservatoryWindow *host = [[MMObservatoryWindow alloc] initWithHost:@"air" review:^{}];
        MMObservatoryView *view = host.observatory;
        BOOL missing = [what isEqual:@"missing"], stale = [what isEqual:@"stale"];
        BOOL blind = [what isEqual:@"blind"], explained = blind || [what isEqual:@"explained"];
        BOOL denied = missing || blind || [what isEqual:@"unseen"];
        uint64_t age = missing ? UINT64_MAX : stale ? 75 : 3;
        [view showStatus:[[MMObservatoryHUDCard alloc] initWithPulse:missing ? nil : pulse state:nil age:age kept:@[]]
                   quiet:NO canToggle:age <= 15];
        [view showChoices:@[] returns:@[] notice:@""];
        [view showDisk:denied ? @"Ca. 140 GiB på denne disken kan ikke MinMacs se" : nil
                   why:denied ? @"MinMacs målte disken uten full disktilgang." : nil
             freeBytes:@(20ull << 30) needsFullDiskAccess:denied];
        [view showIndex:stale || blind ? @"Indeksen er gammel, sist oppdatert 2. januar kl. 10:00." : @"Indeksen ble sist oppdatert 10. januar kl. 09:30." updating:NO];
        if (explained) {
            if (!blind) [view showDisk:@"Ca. 140 GiB på denne disken kan ikke MinMacs se" why:@"5 mapper er låst. Størrelsen er ukjent."
                             freeBytes:@(20ull << 30) needsFullDiskAccess:NO];
            [view showExplanation:ExplainedDisk(!blind) command:@"made up"
                             note:@"Kopiert. Lim inn i Terminal og trykk Retur. Kommandoen leser bare, og prøver å måle 5 låste mapper."];
            view.onCopyCommand = ^BOOL(NSString *command) { return YES; };       // nothing reaches the clipboard
            if (!blind) [[view valueForKey:@"copyButton"] performClick:nil];
        }
        [host.window setContentSize:NSMakeSize(460, explained ? 1320 : 572)];
        NSView *panel = host.window.contentView;
        [panel layoutSubtreeIfNeeded];
        host.window.contentView = [NSView new];
        uint32_t rgb = MMHUDEvergreen[MMHUDGlass][[modes[mode] intValue]];
        CGFloat want[3] = {(rgb >> 16) / 255., ((rgb >> 8) & 255) / 255., (rgb & 255) / 255.};
        NSBox *glass = [[NSBox alloc] initWithFrame:panel.bounds];
        glass.boxType = NSBoxCustom; glass.borderWidth = 0;
        glass.fillColor = [NSColor colorWithSRGBRed:want[0] green:want[1] blue:want[2] alpha:1];
        [panel addSubview:glass positioned:NSWindowBelow relativeTo:nil];
        NSString *name = [NSString stringWithFormat:@"observatory-%@-%@.png", what, mode], *path = [out stringByAppendingPathComponent:name];
        if (!appearances[mode] || !MMRenderView(panel, path, appearances[mode])) { [unwritten addObject:name]; continue; }
        NSColor *corner = [[NSBitmapImageRep imageRepWithData:[NSData dataWithContentsOfFile:path]] colorAtX:4 y:4];
        CGFloat got[4] = {-1, -1, -1, -1};
        if (corner.numberOfComponents == 4) [corner getComponents:got];
        for (int i = 0; i < 3; i++) if (fabs(got[i] - want[i]) > 0.02) { [wrong addObject:name]; break; }
    }
    Check(wrong.count == 0, @"Observatory's glass is that of each appearance", [wrong componentsJoinedByString:@", "]);
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc < 2) { fprintf(stderr, "usage: render <output folder>\n"); return 2; }
    [NSApplication sharedApplication];
    // The render is no app bundle, so AppKit's own icon is a generic one. MinMacs's row draws the app's icon, so the
    // render gives it the icon build.sh puts in the bundle.
    NSImage *icon = [[NSImage alloc] initWithContentsOfFile:@"AppIcon.icns"];
    if (icon) NSApp.applicationIconImage = icon;
    NSString *out = @(argv[1]);
    [NSFileManager.defaultManager createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:nil];
    gChecks = [NSMutableArray new];

    NSMenu *chromeCloneMenu = nil;
    NSArray<Subject *> *subjects = @[LocoHostLike(), WorkForestLike(), MinMacsLike(), NooNooLike(&chromeCloneMenu),
                                     InsomniaLike(@"working"), InsomniaLike(@"quiet"), InsomniaLike(@"low"), InsomniaLike(@"sleeps"),
                                     InsomniaLike(@"server"), InsomniaLike(@"attached"), InsomniaLike(@"paused"), InsomniaLike(@"nudge")];
    NSArray *experts = @[@[@"LocoHost", @"server.rack", @"2 idle servers", @"2"], @[@"WorkForest", @"tree", @"2 worktrees to remove", @""],
                         @[@"MinMacs", @"gauge.with.dots.needle.33percent", @"3 apps to quit", @""],
                         @[@"Noo-Noo", @"trash.square", @"2 finished projects, 17.7 GB to free", @""],
                         @[@"Insomnia", @"cup.and.saucer", @"awake for 2 agents", @""]];
    for (NSArray *e in experts) {
        NSString *label = MMStatusLabel(e[0], e[2]);
        NSString *word = [NSString stringWithFormat:@"\\b%@\\b", [NSRegularExpression escapedPatternForString:e[1]]];
        Check([label rangeOfString:word options:NSRegularExpressionSearch].location == NSNotFound && [label hasPrefix:e[0]] &&
              [MMStatusImage(e[1], label).accessibilityDescription isEqualToString:label], [NSString stringWithFormat:@"%@: the status label names the expert, not the symbol", e[0]], label);
        Check(MMStatusImage(e[1], label) != nil, [NSString stringWithFormat:@"%@: the symbol %@ exists", e[0], e[1]], @"no such symbol");
        // Noo-Noo's hyphen is not part of its autosave name, which is its expert id, noonoo.
        Check([MMStatusAutosaveName(e[0]) isEqualToString:[@"minmacs." stringByAppendingString:[[e[0] lowercaseString] stringByReplacingOccurrencesOfString:@"-" withString:@""]]],
              [NSString stringWithFormat:@"%@: autosaveName is minmacs.<expert>", e[0]], MMStatusAutosaveName(e[0]));
    }

    // The card check itself: a card given six facts shows five and says so, so a check that passes is not empty.
    {
        MMCard *six = Card(@"Six facts", MMMarkQuiet, @"Stays.", @"A fixture that breaks the five-fact rule on purpose.");
        for (NSString *k in @[@"One", @"Two", @"Three", @"Four", @"Five", @"Six"]) [six fact:k value:@"a value"];
        NSArray *p = [six layoutProblems];
        Check([p isEqualToArray:@[@"6 facts given, five shown"]], @"the card check reports a sixth fact", [p componentsJoinedByString:@"; "]);
    }

    // A link opens the other expert's menu with the linked card as the first row below the header, TESTS.md question 5.
    NSArray *linked = @[@[@"locohost", gLocoHostLinked ?: NSNull.null, @"locohost:server:~/code/acme-web.worktrees/checkout-flow#dev"],
                        @[@"workforest", gWorkForestLinked ?: NSNull.null, @"workforest:worktree:/Users/dev/code/acme-web.worktrees/acme-web-checkout-flow"]];
    for (NSArray *l in linked) {
        NSMenu *m = l[1] == NSNull.null ? nil : l[1];
        NSMenuItem *row = MMFocusedRow(m);
        Check(row && [m indexOfItem:row] == 2 && row.submenu.itemArray.firstObject.view,
              [l[0] stringByAppendingString:@"-linked: the linked card is the first row below the header"], row ? row.title : @"no focused row");
        if (m) CheckMenu(m, [l[0] stringByAppendingString:@"-linked"]);
    }
    // Every link row in every card opens through MMOpenLink, with the expert and the finding it names.
    {
        __block NSString *opened = nil;
        MMSetLinkOpener(^(NSString *expert, NSString *key) { opened = [NSString stringWithFormat:@"%@ %@", expert, key]; });
        NSMenu *cm = subjects[1].cardMenus[@"checkout"];
        NSMutableArray *got = [NSMutableArray new];
        for (NSInteger i = 0; i < cm.numberOfItems; i++) if (MMLinkOfItem([cm itemAtIndex:i])) { opened = nil; [cm performActionForItemAtIndex:i]; [got addObject:opened ?: @"nothing"]; }
        Check(got.count == 2 && [got[0] hasPrefix:@"locohost locohost:server:"], @"workforest card checkout: each server row opens LocoHost's card", [got componentsJoinedByString:@", "]);
        MMSetLinkOpener(nil);
    }

    for (Subject *s in subjects) {
        CheckMenu(s.menu, s.name);
        CGFloat column = -1; NSMutableArray *off = [NSMutableArray new];
        for (NSString *k in s.order) {
            MMCard *c = s.cards[k];
            NSArray *p = [c layoutProblems];
            Check(p.count == 0, [NSString stringWithFormat:@"%@ card %@: follows the card rules", s.name, k], [p componentsJoinedByString:@"; "]);
            NSMenuItem *ci = [c cardItem];
            [ci.view layoutSubtreeIfNeeded];
            CGFloat x = ValueColumn(ci);
            if (column < 0) column = x; else if (fabs(x - column) > 0.5) [off addObject:[NSString stringWithFormat:@"%@ at %.1f", k, x]];
        }
        Check(off.count == 0, [s.name stringByAppendingString:@": the fact columns line up from card to card"], [off componentsJoinedByString:@", "]);
        [gChecks addObject:[NSString stringWithFormat:@"info  %@: value column at x = %.1f", s.name, column]];
    }
    // The two subjects with a model note. The MinMacs subject has none, since its rules decide every app.
    for (Subject *s in [subjects subarrayWithRange:NSMakeRange(0, 2)]) {
        MMCard *dropped = s.cards[[s.name isEqualToString:@"locohost"] ? @"checkout" : @"promo"];
        Check(![dropped noteAddsSomething], [s.name stringByAppendingString:@": a note that repeats the status is left out"], dropped.note);
    }
    Check([subjects[0].cards[@"docs"] noteAddsSomething], @"locohost: a note that adds to the status is shown", subjects[0].cards[@"docs"].note);

    NSDictionary<NSString *, NSAppearance *> *appearances = MMRenderAppearances();
    NSMutableArray *unwritten = [NSMutableArray new];
    BOOL first = YES;
    for (NSString *mode in @[@"light", @"dark", @"contrast-light", @"contrast-dark"]) {
        NSAppearance *ap = appearances[mode];
        Check(ap != nil, [@"the appearance loads: " stringByAppendingString:mode], @"none");
        if (!ap) continue;
        for (Subject *s in subjects) {
            NSString *path = [out stringByAppendingFormat:@"/%@-menu-%@.png", s.name, mode];
            NSArray *cut = MMRenderMenu(s.menu, path, ap);
            if (!cut) [unwritten addObject:path.lastPathComponent];
            // Cut-off text is the same in every appearance, so it is checked once.
            if (first) Check(cut.count == 0, [s.name stringByAppendingString:@" menu: no item is cut off"], [cut componentsJoinedByString:@", "]);
            for (NSString *k in s.order) {
                path = [out stringByAppendingFormat:@"/%@-card-%@-%@.png", s.name, k, mode];
                cut = MMRenderMenu(s.cardMenus[k], path, ap);
                if (!cut) [unwritten addObject:path.lastPathComponent];
                if (first) Check(cut.count == 0, [NSString stringWithFormat:@"%@ card %@: no item is cut off", s.name, k], [cut componentsJoinedByString:@", "]);
            }
        }
        for (NSArray *l in linked) {
            NSMenu *m = l[1] == NSNull.null ? nil : l[1];
            if (!m) continue;
            NSString *lp = [out stringByAppendingFormat:@"/%@-linked-menu-%@.png", l[0], mode];
            if (!MMRenderMenu(m, lp, ap)) [unwritten addObject:lp.lastPathComponent];
        }
        NSString *clonePath = [out stringByAppendingFormat:@"/noonoo-chrome-clones-%@.png", mode];
        NSArray *cloneCut = MMRenderMenu(chromeCloneMenu, clonePath, ap);
        if (!cloneCut) [unwritten addObject:clonePath.lastPathComponent];
        if (first) Check(cloneCut.count == 0, @"noonoo: the Chrome clone note fits", [cloneCut componentsJoinedByString:@", "]);
        NSString *path = [out stringByAppendingFormat:@"/status-%@.png", mode];
        if (!MMRenderView(StatusStrip(experts), path, ap)) [unwritten addObject:path.lastPathComponent];
        first = NO;
    }
    // The Settings window's three panes, in their own folder, since the window is wider than a menu.
    NSString *sout = [out stringByAppendingPathComponent:@"settings"];
    [NSFileManager.defaultManager createDirectoryAtPath:sout withIntermediateDirectories:YES attributes:nil error:nil];
    MMSettings *settings = SettingsLike();
    BOOL sfirst = YES;
    for (NSString *mode in @[@"light", @"dark", @"contrast-light", @"contrast-dark"]) {
        NSAppearance *ap = appearances[mode];
        if (!ap) continue;
        // The three fixed panes, then each expert's own pane, named by its id.
        NSMutableArray *panes = [NSMutableArray arrayWithObjects:@0, @1, @2, nil];
        for (MMSettingsExpert *e in settings.experts) if (e.prefs.count) [panes addObject:e.expert];
        for (id p in panes) {
            BOOL fixed = [p isKindOfClass:NSNumber.class];
            NSView *(^draw)(void) = ^NSView *{ return fixed ? [settings viewFor:(MMSettingsPane)[p integerValue]] : [settings viewForExpert:p]; };
            NSView *v = draw();
            NSString *name = fixed ? MMSettingsPaneTitle((MMSettingsPane)[p integerValue]).lowercaseString : p;
            if (sfirst) {
                // Laid out inside a window first, so the frames are the ones the PNG shows.
                NSWindow *w = [[NSWindow alloc] initWithContentRect:v.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
                w.releasedWhenClosed = NO; w.contentView = v; [w layoutIfNeeded];
                NSArray *cut = CutLabels(v);
                Check(cut.count == 0, [NSString stringWithFormat:@"settings %@: no label is cut off", name], [cut componentsJoinedByString:@", "]);
                Check(v.frame.size.width == MMSettingsWidth, [NSString stringWithFormat:@"settings %@: the pane has the window's width", name],
                      [NSString stringWithFormat:@"%.0f", v.frame.size.width]);
                w.contentView = nil;
                v = draw();
            }
            NSString *path = [sout stringByAppendingFormat:@"/settings-%@-%@.png", name, mode];
            if (!MMRenderView(v, path, ap)) [unwritten addObject:path.lastPathComponent];
        }
        sfirst = NO;
    }
    // The overview names every expert, a hidden one too.
    NSMutableArray *named = [NSMutableArray new];
    NSMutableArray *todo = [NSMutableArray arrayWithObject:[settings viewFor:MMSettingsOverview]];
    while (todo.count) {
        NSView *v = todo.lastObject; [todo removeLastObject];
        if ([v isKindOfClass:NSTextField.class]) [named addObject:((NSTextField *)v).stringValue];
        [todo addObjectsFromArray:v.subviews];
    }
    NSMutableArray *missing = [NSMutableArray new];
    for (MMSettingsExpert *e in settings.experts) if (![named containsObject:e.name]) [missing addObject:e.name];
    Check(missing.count == 0 && settings.experts.count == 5, @"settings overview: names all five experts", [missing componentsJoinedByString:@", "]);
    Check([named containsObject:@"21.0 GB of caches and build output · icon hidden"], @"settings overview: says when an icon is hidden", @"no line says icon hidden");
    // Insomnia's pane: in the toolbar between Experts and General, with its guards and the CLI's 35%.
    NSArray *titles = [settings paneTitles];
    Check([titles isEqualToArray:@[@"Overview", @"Experts", @"Insomnia", @"General"]], @"settings toolbar: Insomnia's pane sits between Experts and General",
          [titles componentsJoinedByString:@", "]);
    NSMutableArray *menus = [NSMutableArray new];
    NSMutableArray *look = [NSMutableArray arrayWithObject:[settings viewForExpert:@"insomnia"]];
    while (look.count) {
        NSView *v = look.lastObject; [look removeLastObject];
        if ([v isKindOfClass:NSPopUpButton.class]) [menus addObject:[NSString stringWithFormat:@"%@=%@", v.identifier, ((NSPopUpButton *)v).titleOfSelectedItem]];
        [look addObjectsFromArray:v.subviews];
    }
    [menus sortUsingSelector:@selector(compare:)];
    Check([[menus componentsJoinedByString:@" "] isEqualToString:@"insomnia:battery=35% insomnia:offline=15 minutes insomnia:quiet=10 minutes insomnia:unplugged=2 hours"],
          @"settings insomnia: each guard menu shows the value set", [menus componentsJoinedByString:@" "]);
    Check([settings viewForExpert:@"locohost"] == nil, @"settings: an expert with no prefs has no pane", @"LocoHost has a pane");
    RenderShell(out, appearances, unwritten);
    RenderWindow(out, appearances, unwritten);
    RenderPerms(out, appearances, unwritten);
    RenderObservatory(out, appearances, unwritten);
    Check(unwritten.count == 0, @"every PNG is written", [unwritten componentsJoinedByString:@", "]);
    // The menus still work after drawing: every card view went back to its item alone.
    NSInteger loose = 0;
    for (Subject *s in subjects) for (NSString *k in s.order) loose += s.cardMenus[k].itemArray.firstObject.view.superview != nil;
    Check(loose == 0, @"drawing hands every view back to its menu item", [NSString stringWithFormat:@"%ld still placed", (long)loose]);

    [[[gChecks componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] writeToFile:[out stringByAppendingPathComponent:@"checks.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSUInteger failed = [gChecks filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'FAIL'"]].count;
    NSUInteger checks = [gChecks filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT (SELF BEGINSWITH 'info')"]].count;
    printf("rendered to %s, %lu checks, %lu failed\n", out.UTF8String, (unsigned long)checks, (unsigned long)failed);
    return failed ? 1 : 0;
}}
