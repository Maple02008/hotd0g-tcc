#import "HDExtra.h"
#import "HDLog.h"

#import <errno.h>
#import <fcntl.h>
#import <signal.h>
#import <spawn.h>
#import <string.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/wait.h>
#import <time.h>
#import <unistd.h>

extern char **environ;
extern int64_t sandbox_extension_consume(const char *token);   // libSystem 私有符号

#pragma mark - 读写原语

NSDictionary *hd_readall(NSString *path) {
    const char *p = path.fileSystemRepresentation;
    if (!p) return @{ @"ok": @NO, @"errnoValue": @(EINVAL) };
    int fd = open(p, O_RDONLY);
    if (fd < 0) return @{ @"ok": @NO, @"errnoValue": @(errno), @"stage": @"open" };

    struct stat st;
    if (fstat(fd, &st) != 0) {
        int e = errno;
        close(fd);
        return @{ @"ok": @NO, @"errnoValue": @(e), @"stage": @"fstat" };
    }
    if (!S_ISREG(st.st_mode)) {
        close(fd);
        return @{ @"ok": @NO, @"errnoValue": @(EINVAL), @"stage": @"not-regular" };
    }

    NSUInteger size = (NSUInteger)st.st_size;
    NSMutableData *buf = [NSMutableData dataWithLength:size ?: 1];
    NSUInteger off = 0;
    while (off < size) {
        ssize_t n = read(fd, (uint8_t *)buf.mutableBytes + off, size - off);
        if (n < 0) {
            int e = errno;
            close(fd);
            return @{ @"ok": @NO, @"errnoValue": @(e), @"stage": @"read" };
        }
        if (n == 0) break;
        off += (NSUInteger)n;
    }
    close(fd);
    [buf setLength:off];
    return @{ @"ok": @YES, @"errnoValue": @0, @"size": @(off), @"data": buf };
}

NSDictionary *hd_write(NSString *path, NSData *data) {
    const char *p = path.fileSystemRepresentation;
    if (!p) return @{ @"ok": @NO, @"errnoValue": @(EINVAL), @"wrote": @0 };
    int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        int e = errno;
        return @{ @"ok": @NO, @"errnoValue": @(e), @"wrote": @0, @"stage": @"open" };
    }
    const uint8_t *bytes = data.bytes;
    NSUInteger total = data.length, off = 0;
    while (off < total) {
        ssize_t n = write(fd, bytes + off, total - off);
        if (n <= 0) {
            int e = errno;
            close(fd);
            return @{ @"ok": @NO, @"errnoValue": @(e ?: EIO), @"wrote": @(off), @"stage": @"write" };
        }
        off += (NSUInteger)n;
    }
    fsync(fd);
    close(fd);
    return @{ @"ok": @YES, @"errnoValue": @0, @"wrote": @(total) };
}

NSDictionary *hd_unlink(NSString *path) {
    const char *p = path.fileSystemRepresentation;
    if (!p) return @{ @"ok": @NO, @"errnoValue": @(EINVAL) };
    int rc = unlink(p);
    int e = rc == 0 ? 0 : errno;
    return @{ @"ok": @(rc == 0), @"errnoValue": @(e) };
}

#pragma mark - 授权

NSDictionary *hd_grant_rw(NSString *path) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"path"] = path ?: @"";

    if (!path.length) {
        out[@"ok"] = @NO;
        return out;
    }

    // 已经能读就先用着（例如上一轮已经 consume 过）
    BOOL readableBefore = access(path.fileSystemRepresentation, R_OK) == 0;
    BOOL writableBefore = access(path.fileSystemRepresentation, W_OK) == 0;

    NSDictionary *fid = hd_fid_grant(path);          // LocalStorage: fid=<inode>
    out[@"fid"] = fid ?: @{};

    NSDictionary *photos = hd_photos_grant(path);    // PhotosFileProvider: ../../ 穿越
    out[@"photos"] = photos ?: @{};

    BOOL readable = access(path.fileSystemRepresentation, R_OK) == 0;
    BOOL writable = access(path.fileSystemRepresentation, W_OK) == 0;

    out[@"readableBefore"] = @(readableBefore);
    out[@"writableBefore"] = @(writableBefore);
    out[@"readable"] = @(readable);
    out[@"writable"] = @(writable);
    out[@"ok"] = @(readable || writable);

    [HDLog log:@"[grant] %@ r=%@ w=%@ (fid=%@ photos=%@)",
          path, readable ? @"1" : @"0", writable ? @"1" : @"0",
          fid[@"ok"] ?: @"?", photos[@"ok"] ?: @"?"];
    return out;
}

#pragma mark - respring

static pid_t FindSpringBoard(void) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0 || len == 0) return 0;
    NSMutableData *buf = [NSMutableData dataWithLength:len + 1024];
    len = buf.length;
    if (sysctl(mib, 4, buf.mutableBytes, &len, NULL, 0) != 0) return 0;

    struct kinfo_proc *procs = (struct kinfo_proc *)buf.mutableBytes;
    size_t n = len / sizeof(struct kinfo_proc);
    for (size_t i = 0; i < n; i++) {
        if (strcmp(procs[i].kp_proc.p_comm, "SpringBoard") == 0) {
            return procs[i].kp_proc.p_pid;
        }
    }
    return 0;
}

NSDictionary *hd_respring(void) {
    const char *argv[] = { "/usr/bin/killall", "-9", "SpringBoard", NULL };
    pid_t pid = 0;
    int rc = posix_spawn(&pid, argv[0], NULL, NULL, (char *const *)argv, environ);
    if (rc == 0) {
        int status = 0;
        waitpid(pid, &status, 0);
        [HDLog log:@"[respring] killall 退出 status=%d", status];
        if (WIFEXITED(status) && WEXITSTATUS(status) == 0) {
            return @{ @"ok": @YES, @"method": @"killall" };
        }
    } else {
        [HDLog log:@"[respring] posix_spawn 失败 rc=%d", rc];
    }

    pid_t sb = FindSpringBoard();
    if (sb > 0) {
        int k = kill(sb, SIGKILL);
        [HDLog log:@"[respring] kill(SpringBoard %d) -> %d errno=%d", sb, k, k == 0 ? 0 : errno];
        if (k == 0) return @{ @"ok": @YES, @"method": @"kill", @"pid": @(sb) };
        return @{ @"ok": @NO, @"method": @"kill", @"pid": @(sb), @"errnoValue": @(errno) };
    }
    return @{ @"ok": @NO, @"method": @"none", @"error": @"找不到 SpringBoard" };
}

#pragma mark - 已安装 App

NSArray<NSDictionary *> *hd_installed_apps(void) {
    NSString *root = @"/private/var/mobile/Containers/Data/Application";
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];

    hd_grant_rw(root);
    NSDictionary *list = hd_list(root);
    if (![list[@"ok"] boolValue]) {
        [HDLog log:@"[apps] 列不出 %@ errno=%@", root, list[@"errnoValue"] ?: @"?"];
        return out;
    }

    for (NSDictionary *e in list[@"entries"]) {
        if (![e[@"isDir"] boolValue]) continue;
        NSString *path = e[@"path"];
        if (![path isKindOfClass:[NSString class]]) continue;
        NSString *meta = [path stringByAppendingPathComponent:
                          @".com.apple.mobile_container_manager.metadata.plist"];
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:meta];
        NSString *bid = d[@"MCMMetadataIdentifier"];
        if (![bid isKindOfClass:[NSString class]] || bid.length == 0) continue;
        [out addObject:@{ @"bundleID": bid, @"container": path }];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"bundleID"] localizedStandardCompare:b[@"bundleID"]];
    }];
    [HDLog log:@"[apps] 扫到 %lu 个容器", (unsigned long)out.count];
    return out;
}

#pragma mark - 可写临时目录

/// 探针：真能 open(O_CREAT) 并写进去才算可用
static BOOL HDDirIsWritable(NSString *dir) {
    if (!dir.length) return NO;
    [NSFileManager.defaultManager createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:NULL];
    NSString *probe = [dir stringByAppendingPathComponent:@".hd_probe"];
    int fd = open(probe.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return NO;
    ssize_t n = write(fd, "ok", 2);
    close(fd);
    unlink(probe.fileSystemRepresentation);
    return n == 2;
}

NSString *hd_scribble_dir(void) {
    NSString *home = NSHomeDirectory();
    NSMutableArray<NSString *> *cands = [NSMutableArray array];
    NSString *tmp = NSTemporaryDirectory();
    if (tmp.length) [cands addObject:tmp];
    if (home.length) {
        [cands addObject:[home stringByAppendingPathComponent:@"Documents"]];
        [cands addObject:[home stringByAppendingPathComponent:@"tmp"]];
    }
    NSString *caches = @"/private/var/mobile/Library/Caches/hdtcc-scratch";
    [cands addObject:caches];

    for (NSString *c in cands) {
        if ([c hasPrefix:@"/private/var"]) hd_grant_rw(c);
        if (HDDirIsWritable(c)) {
            [HDLog log:@"[scratch] 用 %@", c];
            return c;
        }
    }
    [HDLog log:@"[scratch] 没有可写临时目录，候选=%lu", (unsigned long)cands.count];
    return nil;
}
