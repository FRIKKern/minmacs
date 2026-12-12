// A path's resolved form, as realpath(3) gives it, read again only when the path may have changed, issue #121.
// The repo index resolved every checkout on every walk, and a Wrap Up plan on a snapshot resolved each checkout, each
// session's folder and each finding's path again on every build after a walk. At 1,500 checkouts that was most of a
// Performance build. Here an answer is kept per path, with the device and inode both the path and its answer name.
#import <Foundation/Foundation.h>

/// path with every link resolved, or nil when realpath(3) cannot resolve it. A kept answer is used while stat(2) of
/// path and of the answer both give the device and inode they gave when it was read, lstat(2) finds no link in the
/// answer (a folder moved away with a link left at its old name), and for at most 10 minutes:
/// a folder renamed or moved, a link pointed elsewhere and a volume mounted on the way each change one of them, and
/// the path is read fresh. A path stat cannot reach is not resolved, as realpath cannot resolve it either.
/// Any queue. A check right before an action reads MMRealPathFresh instead.
NSString *MMRealPathKnown(NSString *path);
/// path with every link resolved, read now, or nil. Any queue.
NSString *MMRealPathFresh(NSString *path);
/// How many realpath(3) calls these two made since the process started: a test seam and the bench's count.
uint64_t MMRealPathCalls(void);
