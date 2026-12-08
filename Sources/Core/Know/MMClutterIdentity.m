#import "Core/Know/MMClutterIdentity.h"
#include <fcntl.h>
#include <unistd.h>

int MMClutterOpenDirectory(NSString *path) {
    if (!path.isAbsolutePath || [path.pathComponents containsObject:@"."] ||
        [path.pathComponents containsObject:@".."]) { errno = EINVAL; return -1; }
    return open(path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC);
}

BOOL MMClutterSameObject(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino && (a->st_mode & S_IFMT) == (b->st_mode & S_IFMT);
}

BOOL MMClutterSameChange(const struct stat *a, const struct stat *b) {
    return a->st_ctimespec.tv_sec == b->st_ctimespec.tv_sec && a->st_ctimespec.tv_nsec == b->st_ctimespec.tv_nsec &&
           a->st_mtimespec.tv_sec == b->st_mtimespec.tv_sec && a->st_mtimespec.tv_nsec == b->st_mtimespec.tv_nsec;
}

BOOL MMClutterDirectoryMatches(int fd, NSString *path) {
    int current = MMClutterOpenDirectory(path);
    if (current < 0) return NO;
    struct stat a, b;
    BOOL same = fstat(fd, &a) == 0 && fstat(current, &b) == 0 && MMClutterSameObject(&a, &b);
    close(current);
    return same;
}

@implementation MMClutterIdentity {
    struct stat _original;
}

- (instancetype)init {
    if ((self = [super init])) { _fd = -1; _parentFD = -1; }
    return self;
}

+ (instancetype)hold:(NSString *)path {
    MMClutterIdentity *item = [self new];
    item->_path = [path copy];
    item->_parentFD = MMClutterOpenDirectory(path.stringByDeletingLastPathComponent);
    if (item.parentFD < 0) return nil;
    const char *name = path.lastPathComponent.fileSystemRepresentation;
    // An event-only descriptor pins the vnode without reading it or opening a device for I/O.
    item->_fd = openat(item.parentFD, name, O_EVTONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (item.fd < 0 || fstat(item.fd, &item->_original) != 0 ||
        !(S_ISDIR(item->_original.st_mode) || S_ISREG(item->_original.st_mode))) return nil;
    return [item stillAtPath] ? item : nil;
}

- (BOOL)stillAtPath {
    struct stat entry;
    return MMClutterDirectoryMatches(_parentFD, _path.stringByDeletingLastPathComponent) &&
           fstatat(_parentFD, _path.lastPathComponent.fileSystemRepresentation, &entry, AT_SYMLINK_NOFOLLOW) == 0 &&
           MMClutterSameObject(&_original, &entry) && MMClutterSameChange(&_original, &entry);
}

- (void)dealloc {
    if (_fd >= 0) close(_fd);
    if (_parentFD >= 0) close(_parentFD);
}
@end
