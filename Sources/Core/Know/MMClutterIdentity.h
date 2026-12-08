// A guarded cache and its original parent, held open from inspection through the Trash move.
#import <Foundation/Foundation.h>
#include <sys/stat.h>

int MMClutterOpenDirectory(NSString *path);
BOOL MMClutterSameObject(const struct stat *a, const struct stat *b);
BOOL MMClutterSameChange(const struct stat *a, const struct stat *b);
BOOL MMClutterDirectoryMatches(int fd, NSString *path);

@interface MMClutterIdentity : NSObject
@property (readonly, copy) NSString *path;
@property (readonly) int fd, parentFD;
+ (instancetype)hold:(NSString *)path;
- (BOOL)stillAtPath;
@end
