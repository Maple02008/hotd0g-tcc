#import "HDExtra.h"
#import "HDLog.h"

#import <dlfcn.h>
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

    [HDLog log:@"[grant] %@ r=%@ w=%@ (fid=%@ %@; photos=%@ %@)",
          path, readable ? @"1" : @"0", writable ? @"1" : @"0",
          fid[@"ok"] ?: @"?", fid[@"error"] ?: @"",
          photos[@"ok"] ?: @"?", photos[@"error"] ?: @""];
    if (!(readable || writable)) {
        [HDLog log:@"[grant] 仍被拒，沙箱判读 read=%d write=%d meta=%d",
              hd_sandbox_check(path, "file-read-data"),
              hd_sandbox_check(path, "file-write-data"),
              hd_sandbox_check(path, "file-read-metadata")];
    }
    return out;
}

#pragma mark - respring

static pid_t FindSpringBoard(int *outErrno) {
    if (outErrno) *outErrno = 0;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0) {
        if (outErrno) *outErrno = errno;
        return 0;
    }
    NSMutableData *buf = [NSMutableData dataWithLength:len + 4096];
    len = buf.length;
    if (sysctl(mib, 4, buf.mutableBytes, &len, NULL, 0) != 0) {
        if (outErrno) *outErrno = errno;
        return 0;
    }

    struct kinfo_proc *procs = (struct kinfo_proc *)buf.mutableBytes;
    size_t n = len / sizeof(struct kinfo_proc);
    for (size_t i = 0; i < n; i++) {
        if (strcmp(procs[i].kp_proc.p_comm, "SpringBoard") == 0) {
            return procs[i].kp_proc.p_pid;
        }
    }
    if (outErrno) *outErrno = ESRCH;
    return 0;
}

/// 直接给进程发 SIGKILL：SpringBoard 以 mobile(501) 身份运行，同 uid 且（拿到
/// platform-application 时）有 process-info 权限就能杀。
static NSDictionary *KillByPid(void) {
    int err = 0;
    pid_t sb = FindSpringBoard(&err);
    if (sb <= 0) return @{ @"ok": @NO, @"method": @"kill", @"error": @"找不到 SpringBoard",
                           @"sysctlErrno": @(err) };
    int k = kill(sb, SIGKILL);
    int kerr = k == 0 ? 0 : errno;
    [HDLog log:@"[respring] kill(SpringBoard %d) -> %d errno=%d", sb, k, kerr];
    if (k == 0) return @{ @"ok": @YES, @"method": @"kill", @"pid": @(sb) };
    return @{ @"ok": @NO, @"method": @"kill", @"pid": @(sb), @"errnoValue": @(kerr) };
}

/// 依次试 killall / kill 可执行文件；iOS 原生没有 /usr/bin/killall，所以每一条
/// 都要单独报 rc，别把“文件不存在”当成“没权限”。
static NSDictionary *SpawnKill(const char *path, const char *arg1, const char *arg2) {
    const char *argv[] = { path, arg1, arg2, NULL };
    pid_t pid = 0;
    int rc = posix_spawn(&pid, path, NULL, NULL, (char *const *)argv, environ);
    if (rc != 0) return @{ @"ok": @NO, @"method": @(path), @"rc": @(rc), @"error": @"posix_spawn 失败" };
    int status = 0;
    waitpid(pid, &status, 0);
    BOOL ok = WIFEXITED(status) && WEXITSTATUS(status) == 0;
    [HDLog log:@"[respring] %s %s %s -> status=%d", path, arg1 ?: "", arg2 ?: "", status];
    return @{ @"ok": @(ok), @"method": @(path), @"status": @(status) };
}

NSDictionary *hd_respring(void) {
    NSMutableArray *tried = [NSMutableArray array];

    NSDictionary *k = KillByPid();
    [tried addObject:k];
    if ([k[@"ok"] boolValue]) {
        return @{ @"ok": @YES, @"method": @"kill", @"pid": k[@"pid"] ?: @0, @"tried": tried };
    }

    const char *killalls[] = { "/usr/bin/killall", "/bin/killall", "/usr/sbin/killall", "/var/jb/usr/bin/killall" };
    for (int i = 0; i < 4; i++) {
        NSDictionary *r = SpawnKill(killalls[i], "-9", "SpringBoard");
        [tried addObject:r];
        if ([r[@"ok"] boolValue]) return @{ @"ok": @YES, @"method": r[@"method"], @"tried": tried };
    }

    int err = 0;
    pid_t sb = FindSpringBoard(&err);
    if (sb > 0) {
        NSString *pidStr = [NSString stringWithFormat:@"%d", sb];
        const char *kills[] = { "/bin/kill", "/usr/bin/kill" };
        for (int i = 0; i < 2; i++) {
            NSDictionary *r = SpawnKill(kills[i], "-9", pidStr.UTF8String);
            [tried addObject:r];
            if ([r[@"ok"] boolValue]) return @{ @"ok": @YES, @"method": r[@"method"], @"tried": tried };
        }
    }

    return @{ @"ok": @NO, @"method": @"none", @"tried": tried,
              @"error": @"没有一种 respring 手段成功（sysctl/kill 全被拒）" };
}

#pragma mark - 已安装 App

static NSDictionary *PlistFromPath(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d.length) {
        NSDictionary *r = hd_readall(path);
        if ([r[@"ok"] boolValue]) d = r[@"data"];
    }
    if (!d.length) return nil;
    id p = [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:NULL];
    return [p isKindOfClass:[NSDictionary class]] ? p : nil;
}

/// 数据容器根目录下的元数据给了 bundle id；退路是直接看 Bundle 容器里的 Info.plist。
static NSString *BundleIDForDataContainer(NSString *container) {
    NSDictionary *meta = PlistFromPath([container stringByAppendingPathComponent:
        @".com.apple.mobile_container_manager.metadata.plist"]);
    NSString *bid = meta[@"MCMMetadataIdentifier"];
    if ([bid isKindOfClass:[NSString class]] && bid.length) return bid;
    return nil;
}

static NSString *BundleIDForBundleContainer(NSString *container) {
    NSDictionary *l = hd_list(container);
    for (NSDictionary *e in l[@"entries"]) {
        if (![e[@"isDir"] boolValue]) continue;
        NSString *app = [e[@"path"] stringByAppendingPathComponent:
                         [e[@"name"] stringByAppendingPathExtension:@"app"]];
        NSString *appBundle = [[e[@"path"] lastPathComponent] hasSuffix:@".app"] ? e[@"path"] : app;
        NSDictionary *info = PlistFromPath([appBundle stringByAppendingPathComponent:@"Info.plist"]);
        NSString *bid = info[@"CFBundleIdentifier"];
        if ([bid isKindOfClass:[NSString class]] && bid.length) return bid;
    }
    return nil;
}

NSArray<NSDictionary *> *hd_installed_apps(void) {
    NSMutableOrderedSet<NSString *> *seen = [NSMutableOrderedSet orderedSet];
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];

    NSString *dataRoot = @"/private/var/mobile/Containers/Data/Application";
    hd_grant_rw(dataRoot);
    NSDictionary *list = hd_list(dataRoot);
    [HDLog log:@"[apps] %@ 条目=%lu ok=%@ errno=%@", dataRoot,
          (unsigned long)[list[@"entries"] count], list[@"ok"] ?: @"?", list[@"errnoValue"] ?: @"?"];
    for (NSDictionary *e in list[@"entries"]) {
        if (![e[@"isDir"] boolValue]) continue;
        NSString *path = e[@"path"];
        if (![path isKindOfClass:[NSString class]]) continue;
        NSString *bid = BundleIDForDataContainer(path);
        if (!bid.length) continue;
        if ([seen containsObject:bid]) continue;
        [seen addObject:bid];
        [out addObject:@{ @"bundleID": bid, @"container": path }];
    }

    if (out.count == 0) {
        NSString *bundleRoot = @"/private/var/mobile/Containers/Bundle/Application";
        hd_grant_rw(bundleRoot);
        NSDictionary *bl = hd_list(bundleRoot);
        [HDLog log:@"[apps] 退路 %@ 条目=%lu ok=%@ errno=%@", bundleRoot,
              (unsigned long)[bl[@"entries"] count], bl[@"ok"] ?: @"?", bl[@"errnoValue"] ?: @"?"];
        for (NSDictionary *e in bl[@"entries"]) {
            if (![e[@"isDir"] boolValue]) continue;
            NSString *bid = BundleIDForBundleContainer(e[@"path"]);
            if (!bid.length || [seen containsObject:bid]) continue;
            [seen addObject:bid];
            [out addObject:@{ @"bundleID": bid, @"container": e[@"path"] }];
        }
    }

    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"bundleID"] localizedStandardCompare:b[@"bundleID"]];
    }];
    [HDLog log:@"[apps] 扫到 %lu 个容器", (unsigned long)out.count];
    return out;
}

#pragma mark - 自身权限 / 沙箱判定

static void *HDSym(const char *lib, const char *sym) {
    void *h = dlopen(lib, RTLD_NOW);
    if (!h) {
        [HDLog log:@"[probe] dlopen %s 失败：%s", lib, dlerror()];
        return NULL;
    }
    void *s = dlsym(h, sym);
    if (!s) [HDLog log:@"[probe] dlsym %s 缺失", sym];
    return s;
}

NSDictionary *hd_self_entitlements(void) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    typedef void *(*CreateFromSelfFn)(void *);
    typedef void *(*CopyEntitlementFn)(void *, void *, void *);

    CreateFromSelfFn createFromSelf =
        (CreateFromSelfFn)HDSym("/System/Library/Frameworks/Security.framework/Security",
                                "SecTaskCreateFromSelf");
    CopyEntitlementFn copyEnt =
        (CopyEntitlementFn)HDSym("/System/Library/Frameworks/Security.framework/Security",
                                 "SecTaskCopyValueForEntitlement");
    if (!createFromSelf || !copyEnt) {
        out[@"error"] = @"SecTask 符号不可用";
        return out;
    }
    void *task = createFromSelf(NULL);
    if (!task) {
        out[@"error"] = @"SecTaskCreateFromSelf -> NULL（自查签名失败）";
        return out;
    }

    const char *keys[] = {
        "platform-application",
        "com.apple.private.security.no-container",
        "get-task-allow",
        "task_for_pid-allow",
        "com.apple.private.security.storage.AppDataContainers",
        "com.apple.private.tcc.allow",
        "application-identifier",
    };
    int n = (int)(sizeof(keys) / sizeof(keys[0]));
    for (int i = 0; i < n; i++) {
        CFStringRef k = CFStringCreateWithCString(kCFAllocatorDefault, keys[i], kCFStringEncodingUTF8);
        void *v = copyEnt(task, (void *)k, NULL);
        NSString *key = @(keys[i]);
        out[key] = v ? [(__bridge id)v description] : @"<缺>";
        if (v) CFRelease((CFTypeRef)v);
        CFRelease(k);
    }
    [HDLog log:@"[probe] 自身 entitlement：%@", out];
    return out;
}

int hd_sandbox_check(NSString *path, const char *op) {
    typedef int (*SandboxCheckFn)(int, const char *, int, ...);
    static SandboxCheckFn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (SandboxCheckFn)HDSym("/usr/lib/system/libsystem_sandbox.dylib", "sandbox_check");
    });
    if (!fn || !path.length || !op) return -999;
    // SANDBOX_FILTER_PATH = 1
    return fn(0, op, 1, path.fileSystemRepresentation);
}

NSDictionary *hd_probe_path(NSString *path) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"path"] = path ?: @"";

    struct stat st;
    int s = path.length ? stat(path.fileSystemRepresentation, &st) : -1;
    out[@"statOk"] = @(s == 0);
    out[@"statErrno"] = @(s == 0 ? 0 : errno);
    if (s == 0) {
        out[@"isDir"] = @(S_ISDIR(st.st_mode));
        out[@"mode"] = @([NSString stringWithFormat:@"%o", st.st_mode & 07777]);
        out[@"uid"] = @(st.st_uid);
        out[@"size"] = @((unsigned long long)st.st_size);
    }

    const char *p = path.fileSystemRepresentation;
    out[@"accessR"] = @(p && access(p, R_OK) == 0);
    out[@"accessW"] = @(p && access(p, W_OK) == 0);
    out[@"sandboxRead"] = @(hd_sandbox_check(path, "file-read-data"));
    out[@"sandboxWrite"] = @(hd_sandbox_check(path, "file-write-data"));
    out[@"sandboxMeta"] = @(hd_sandbox_check(path, "file-read-metadata"));
    out[@"sandboxUnlink"] = @(hd_sandbox_check(path, "file-write-unlink"));

    int fd = p ? open(p, O_RDONLY | O_DIRECTORY) : -1;
    if (fd >= 0) {
        NSDictionary *l = hd_list(path);
        out[@"entries"] = @([l[@"entries"] count]);
        out[@"listErrno"] = l[@"errnoValue"] ?: @0;
        close(fd);
    } else if (p) {
        out[@"listErrno"] = @(errno);
    }
    return out;
}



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
