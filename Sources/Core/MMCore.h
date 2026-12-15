// MinMacs Core: every Core header in one import. Sources/Core/README.md maps each pattern P1 to P66 to its header.
// P65, the one build, test and release script set, is build.sh, test.sh and .github/workflows/ci.yml.
// P66, test isolation, is MINMACS_HOME in MMSupportDir, the env homes in test.sh, and MMPowerSource under MM_TESTS.
#import "Core/Runtime/MMRuntime.h"
#import "Core/Runtime/MMWorker.h"
#import "Core/Runtime/MMCoreSocket.h"
#import "Core/Runtime/MMSelfCost.h"
#import "Core/Runtime/MMStall.h"
#import "Core/Senses/MMSenses.h"
#import "Core/Senses/MMFolders.h"
#import "Core/Senses/MMNet.h"
#import "Core/Senses/MMDisplay.h"
#import "Core/Senses/MMVolumes.h"
#import "Core/Know/MMRegistry.h"
#import "Core/Know/MMSessions.h"
#import "Core/Know/MMWhere.h"
#import "Core/Know/MMGit.h"
#import "Core/Know/MMFactCache.h"
#import "Core/Know/MMSizer.h"
#import "Core/Know/MMClutter.h"
#import "Core/Know/MMRemote.h"
#import "Core/Know/MMTreeDisk.h"
#import "Core/Know/MMPulls.h"
#import "Core/Graph/MMGraph.h"
#import "Core/Graph/MMHistory.h"
#import "Core/Graph/MMHistoryWeek.h"
#import "Core/Store/MMStore.h"
#import "Core/Store/MMLog.h"
#import "Core/Store/MMGains.h"
#import "Core/Review/MMReview.h"
#import "Core/Review/MMInvestigate.h"
#import "Core/Act/MMUndo.h"
#import "Core/Act/MMRemoval.h"
#import "Core/Act/MMAct.h"
#import "Core/Store/MMQuiet.h"
#import "Core/Act/MMWorktreeAct.h"
#import "Core/Act/MMClutterAct.h"
#import "Core/Act/MMNotice.h"
#import "Core/MMExpert.h"
#import "Core/MMPerformance.h"
#import "Core/MMPace.h"
#import "Core/Act/MMTrashPurge.h"

NS_ASSUME_NONNULL_BEGIN
/// Starts Core in order: Store, Senses, Know, the graph with its fact source, the review broker and the core socket.
/// Call once on the main thread, after the experts are registered. Safe to call twice.
void MMCoreStart(void);
/// Startup recovery after the log opens, on the store queue.
void MMCoreSettleStaging(void);
/// One notice, and one notification at most, for the folders MMRepairOwnFolders set back to 0700. Nothing for none.
/// MMCoreStart calls it with what the repair returned. Any queue.
void MMRepairedOwnFolders(NSArray<NSString *> *fixed);
/// Stops the timers, streams and socket that MMCoreStart started.
void MMCoreStop(void);
/// YES from MMCoreStart until MMCoreStop. Any queue.
BOOL MMCoreRunning(void);

/// P63. What the running app answers on core.sock. A request is a JSON object with a "verb" key, such as
/// {"verb": "ping"}, and the reply is a JSON object. A reply with an "error" key failed.
typedef NSDictionary *_Nullable (^MMCoreRequestHandler)(NSDictionary *request);
/// Adds the handler for one verb, or removes it when handler is nil. Core serves "ping" and "status" itself.
/// Handlers default to MMQueue(@"core", @"socket"), one request at a time. Sources/CLI adds the app's CLI verbs.
void MMCoreServe(NSString *verb, MMCoreRequestHandler _Nullable handler);
/// Registers a handler with a predicate for requests safe to run outside the serial socket queue.
void MMCoreServeConcurrent(NSString *verb, MMCoreRequestHandler _Nullable handler,
                           BOOL (^ _Nullable concurrentRequest)(NSDictionary *request));
/// Routes one request to its verb's handler. The socket calls this; a test may call it directly.
NSDictionary *MMCoreHandleRequest(NSDictionary *request);
NS_ASSUME_NONNULL_END
