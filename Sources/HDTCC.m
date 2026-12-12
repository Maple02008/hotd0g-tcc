#import "HDTCC.h"
#import "HDExtra.h"
#import "HDLog.h"

#import <sqlite3.h>
#import <time.h>

static NSString *const kTCCDbPath = @"/private/var/mobile/Library/TCC/TCC.db";
static NSString *const kTCCDirPath = @"/private/var/mobile/Library/TCC";

#pragma mark - helpers

static NSString *TCQuote(NSString *s) {
    NSString *escaped = [(s ?: @"") stringByReplacingOccurrencesOfString:@"'" withString:@"''"];
    return [NSString stringWithFormat:@"'%@'", escaped];
}

static sqlite3 *TCOpen(int flags, int *outRC) {
    sqlite3 *h = NULL;
    int rc = sqlite3_open_v2(kTCCDbPath.fileSystemRepresentation, &h, flags, NULL);
    if (outRC) *outRC = rc;
    if (rc != SQLITE_OK) {
        if (h) { sqlite3_close(h); h = NULL; }
        return NULL;
    }
    sqlite3_busy_timeout(h, 3000);
    return h;
}

/// access 表的真实列定义：@[{name, notnull, hasDefault}, ...]
static NSArray<NSDictionary *> *TCAccessColumns(sqlite3 *h) {
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(h, "PRAGMA table_info(access)", -1, &st, NULL) != SQLITE_OK) return out;
    while (sqlite3_step(st) == SQLITE_ROW) {
        const unsigned char *name = sqlite3_column_text(st, 1);
        if (!name) continue;
        int notnull = sqlite3_column_int(st, 3);
        const unsigned char *dflt = sqlite3_column_text(st, 4);
        [out addObject:@{
            @"name": [NSString stringWithUTF8String:(const char *)name],
            @"notnull": @(notnull),
            @"hasDefault": @(dflt != NULL)
        }];
    }
    sqlite3_finalize(st);
    return out;
}

/// 每一列给一个字面量；返回 nil 表示“这一列我不认识”。
static NSString *TCValueForColumn(NSString *column, NSString *service,
                                  NSString *client, BOOL allowed) {
    NSString *c = column.lowercaseString;
    long long now = (long long)time(NULL);

    if ([c isEqualToString:@"service"]) return TCQuote(service);
    if ([c isEqualToString:@"client"]) return TCQuote(client);
    if ([c isEqualToString:@"client_type"]) return @"0";
    if ([c isEqualToString:@"auth_value"]) return allowed ? @"2" : @"0";
    if ([c isEqualToString:@"auth_reason"]) return @"2";      // user consent
    if ([c isEqualToString:@"auth_version"]) return @"1";
    if ([c isEqualToString:@"csreq"]) return @"NULL";
    if ([c isEqualToString:@"policy_id"]) return @"NULL";
    if ([c isEqualToString:@"indirect_object_identifier_type"]) return @"0";
    if ([c isEqualToString:@"indirect_object_identifier"]) return @"'UNUSED'";
    if ([c isEqualToString:@"indirect_object_code_identity"]) return @"NULL";
    if ([c isEqualToString:@"flags"]) return @"0";
    if ([c isEqualToString:@"last_modified"]) return [NSString stringWithFormat:@"%lld", now];
    if ([c isEqualToString:@"last_reminded"]) return @"0";
    if ([c isEqualToString:@"boot_uuid"]) return @"'UNUSED'";
    if ([c isEqualToString:@"pid"]) return @"NULL";
    if ([c isEqualToString:@"pid_version"]) return @"NULL";
    if ([c isEqualToString:@"parent_id"]) return @"NULL";
    return nil;
}

@implementation HDTCC

+ (NSString *)dbPath { return kTCCDbPath; }

+ (NSArray<NSArray<NSString *> *> *)serviceTable {
    return @[
        @[ @"kTCCServiceCamera",          @"相机" ],
        @[ @"kTCCServiceMicrophone",      @"麦克风" ],
        @[ @"kTCCServicePhotos",          @"相册(读)" ],
        @[ @"kTCCServicePhotosAdd",       @"相册(写)" ],
        @[ @"kTCCServiceLocation",        @"定位" ],
        @[ @"kTCCServiceAddressBook",     @"通讯录" ],
        @[ @"kTCCServiceCalendar",        @"日历" ],
        @[ @"kTCCServiceReminders",       @"提醒事项" ],
        @[ @"kTCCServiceMediaLibrary",    @"媒体库" ],
        @[ @"kTCCServiceBluetoothAlways", @"蓝牙" ],
        @[ @"kTCCServiceMotion",          @"运动与健身" ],
        @[ @"kTCCServiceUserTracking",    @"跨 App 跟踪" ],
        @[ @"kTCCServiceSiri",            @"Siri" ],
        @[ @"kTCCServiceFaceID",          @"Face ID" ],
        @[ @"kTCCServiceWillow",          @"家庭(HomeKit)" ]
    ];
}

+ (NSArray<NSString *> *)services {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSArray<NSString *> *pair in [self serviceTable]) [out addObject:pair.firstObject];
    return out;
}

+ (NSDictionary *)prepare {
    static NSDictionary *cached = nil;
    @synchronized([HDTCC class]) {
        if (cached && [cached[@"ok"] boolValue]) return cached;   // 成功就复用，失败允许重试

        [HDLog log:@"[tcc] 准备：用 hotd0g 拿 %@ 的读写扩展 …", kTCCDirPath];
        NSMutableDictionary *r = [NSMutableDictionary dictionary];
        r[@"dir"] = hd_grant_rw(kTCCDirPath);
        r[@"db"]  = hd_grant_rw(kTCCDbPath);
        r[@"status"] = hd_status(kTCCDbPath) ?: @{};
        BOOL readable = [r[@"db"][@"readable"] boolValue];
        BOOL writable = [r[@"db"][@"writable"] boolValue];
        r[@"ok"] = @(readable || writable);
        [HDLog log:@"[tcc] TCC.db exists=%@ readable=%@ writable=%@ errno=%@",
              r[@"status"][@"exists"] ?: @"?",
              readable ? @"1" : @"0", writable ? @"1" : @"0",
              r[@"status"][@"errnoValue"] ?: @"?"];
        cached = r;
        return cached;
    }
}

+ (BOOL)writeAvailable {
    NSDictionary *p = [self prepare];
    return [p[@"db"][@"writable"] boolValue];
}

#pragma mark - 读

+ (NSDictionary *)decisionsForClient:(NSString *)client {
    [self prepare];
    int rc = 0;
    sqlite3 *h = TCOpen(SQLITE_OPEN_READONLY, &rc);
    if (!h) return @{ @"ok": @NO, @"rows": @[], @"error": [NSString stringWithFormat:@"open rc=%d", rc] };

    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    sqlite3_stmt *st = NULL;
    const char *q = "SELECT service, auth_value, auth_reason, last_modified "
                    "FROM access WHERE client = ?1 ORDER BY service";
    if (sqlite3_prepare_v2(h, q, -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, (client ?: @"").UTF8String, -1, SQLITE_TRANSIENT);
        while (sqlite3_step(st) == SQLITE_ROW) {
            const unsigned char *svc = sqlite3_column_text(st, 0);
            [rows addObject:@{
                @"service": svc ? [NSString stringWithUTF8String:(const char *)svc] : @"?",
                @"auth_value": @(sqlite3_column_int(st, 1)),
                @"auth_reason": @(sqlite3_column_int(st, 2)),
                @"last_modified": @(sqlite3_column_int64(st, 3))
            }];
        }
    }
    sqlite3_finalize(st);
    sqlite3_close(h);
    [HDLog log:@"[tcc] %@ 命中 %lu 条记录", client, (unsigned long)rows.count];
    return @{ @"ok": @YES, @"rows": rows };
}

+ (NSDictionary *)diagnostics {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"path"] = kTCCDbPath;
    out[@"entitlements"] = hd_self_entitlements() ?: @{};
    out[@"probeDir"] = hd_probe_path(kTCCDirPath);
    out[@"probeDb"] = hd_probe_path(kTCCDbPath);
    out[@"probeContainers"] = hd_probe_path(@"/private/var/mobile/Containers/Data/Application");
    out[@"probeMedia"] = hd_probe_path(@"/private/var/mobile/Media");

    NSDictionary *p = [self prepare];
    out[@"prepare"] = p ?: @{};
    out[@"status"] = hd_status(kTCCDbPath) ?: @{};

    int rc = 0;
    sqlite3 *h = TCOpen(SQLITE_OPEN_READONLY, &rc);
    if (!h) {
        out[@"ok"] = @NO;
        out[@"error"] = [NSString stringWithFormat:@"open rc=%d", rc];
        [HDLog log:@"[tcc] 诊断：打不开库 rc=%d；DB 探针=%@", rc, out[@"probeDb"]];
        return out;
    }
    out[@"ok"] = @YES;
    out[@"columns"] = TCAccessColumns(h);

    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(h, "SELECT count(*) FROM access", -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) out[@"accessRows"] = @(sqlite3_column_int64(st, 0));
    }
    sqlite3_finalize(st);
    st = NULL;
    if (sqlite3_prepare_v2(h, "SELECT count(DISTINCT client) FROM access", -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) out[@"clients"] = @(sqlite3_column_int64(st, 0));
    }
    sqlite3_finalize(st);
    sqlite3_close(h);
    [HDLog log:@"[tcc] 诊断：写权限=%@ 列=%lu 行=%@",
          [self writeAvailable] ? @"有" : @"无",
          (unsigned long)[out[@"columns"] count], out[@"accessRows"] ?: @"?"];
    return out;
}

#pragma mark - 写

+ (NSString *)insertSQLForService:(NSString *)service
                           client:(NSString *)client
                          allowed:(BOOL)allowed {
    int rc = 0;
    sqlite3 *h = TCOpen(SQLITE_OPEN_READONLY, &rc);
    if (!h) return nil;
    NSArray<NSDictionary *> *cols = TCAccessColumns(h);
    sqlite3_close(h);
    if (cols.count == 0) return nil;

    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    for (NSDictionary *col in cols) {
        NSString *name = col[@"name"];
        NSString *value = TCValueForColumn(name, service, client, allowed);
        if (!value) {
            if ([col[@"notnull"] boolValue] && ![col[@"hasDefault"] boolValue]) {
                [HDLog log:@"[tcc] 遇到未知必填列 %@，放弃写入（schema 不兼容）", name];
                return nil;
            }
            value = @"NULL";
        }
        [names addObject:name];
        [values addObject:value];
    }
    return [NSString stringWithFormat:@"INSERT OR REPLACE INTO access (%@) VALUES (%@)",
            [names componentsJoinedByString:@","],
            [values componentsJoinedByString:@","]];
}

/// 没有写权限时：整文件读到 App 容器 → 在副本上改 → 整文件写回。
+ (NSDictionary *)offlineApply:(NSString *)sql {
    [HDLog log:@"[tcc] 走离线模式：拷贝 → 改 → 回写"];
    NSDictionary *rd = hd_readall(kTCCDbPath);
    if (![rd[@"ok"] boolValue]) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"读 TCC.db 失败 errno=%@", rd[@"errnoValue"]] };
    }
    NSString *tmpDir = hd_scribble_dir();
    if (!tmpDir.length) return @{ @"ok": @NO, @"error": @"找不到可写的临时目录" };
    NSString *tmp = [tmpDir stringByAppendingPathComponent:@"hd_tcc_copy.db"];
    NSData *data = rd[@"data"];
    if (![data writeToFile:tmp atomically:YES]) {
        return @{ @"ok": @NO, @"error": @"副本写不进 App 容器" };
    }
    // 主库是 WAL 模式时，已提交但未 checkpoint 的事务全在 -wal 里。只拷主库等于把
    // 这些决策丢掉，所以把 -wal 一起搬过去，让 sqlite 打开副本时自动重放。
    NSString *tmpWal = [tmp stringByAppendingString:@"-wal"];
    [NSFileManager.defaultManager removeItemAtPath:tmpWal error:NULL];
    NSDictionary *wr0 = hd_readall([kTCCDbPath stringByAppendingString:@"-wal"]);
    if ([wr0[@"ok"] boolValue] && [wr0[@"size"] unsignedLongLongValue] > 0) {
        NSData *wal = wr0[@"data"];
        BOOL wrote = [wal writeToFile:tmpWal atomically:YES];
        [HDLog log:@"[tcc] 带上 -wal %llu B → %@", [wr0[@"size"] unsignedLongLongValue],
              wrote ? @"已重放" : @"拷贝失败"];
    }

    sqlite3 *h = NULL;
    int rc = sqlite3_open_v2(tmp.fileSystemRepresentation, &h, SQLITE_OPEN_READWRITE, NULL);
    if (rc != SQLITE_OK) {
        if (h) sqlite3_close(h);
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"副本打不开 rc=%d", rc] };
    }
    char *err = NULL;
    int e1 = sqlite3_exec(h, sql.UTF8String, NULL, NULL, &err);
    NSString *errStr = err ? [NSString stringWithUTF8String:err] : @"";
    if (err) sqlite3_free(err);
    if (e1 != SQLITE_OK) { sqlite3_close(h); return @{ @"ok": @NO, @"error": errStr, @"rc": @(e1) }; }
    // 把副本里的 WAL 全部并回主文件，回写时就只需要一个文件
    sqlite3_exec(h, "PRAGMA wal_checkpoint(TRUNCATE)", NULL, NULL, NULL);
    sqlite3_close(h);

    NSData *out = [NSData dataWithContentsOfFile:tmp];
    if (!out.length) return @{ @"ok": @NO, @"error": @"副本读不回" };

    // WAL/SHM 会让“整文件替换”失效或直接损坏库，先摘掉
    hd_unlink([kTCCDbPath stringByAppendingString:@"-wal"]);
    hd_unlink([kTCCDbPath stringByAppendingString:@"-shm"]);
    NSDictionary *wr = hd_write(kTCCDbPath, out);
    [HDLog log:@"[tcc] 回写 %lu B → ok=%@ errno=%@", (unsigned long)out.length,
          wr[@"ok"], wr[@"errnoValue"]];
    return @{ @"ok": wr[@"ok"] ?: @NO, @"wrote": wr[@"wrote"] ?: @0,
              @"errnoValue": wr[@"errnoValue"] ?: @0, @"mode": @"offline" };
}

+ (NSDictionary *)setService:(NSString *)service
                      client:(NSString *)client
                     allowed:(BOOL)allowed {
    if (service.length == 0 || client.length == 0) {
        return @{ @"ok": @NO, @"error": @"service / client 不能为空" };
    }
    [self prepare];

    NSString *sql = [self insertSQLForService:service client:client allowed:allowed];
    if (!sql) return @{ @"ok": @NO, @"error": @"无法构造 SQL（表结构读取失败）" };

    int rc = 0;
    sqlite3 *h = TCOpen(SQLITE_OPEN_READWRITE, &rc);
    if (!h) {
        [HDLog log:@"[tcc] 直接打开失败 rc=%d(%s) → 离线模式", rc, sqlite3_errstr(rc)];
        return [self offlineApply:sql];
    }

    char *err = NULL;
    int e1 = sqlite3_exec(h, sql.UTF8String, NULL, NULL, &err);
    NSString *errStr = err ? [NSString stringWithUTF8String:err] : @"";
    if (err) sqlite3_free(err);
    sqlite3_exec(h, "PRAGMA wal_checkpoint(TRUNCATE)", NULL, NULL, NULL);
    sqlite3_close(h);

    [HDLog log:@"[tcc] %@ → %@ : rc=%d %@", client, service, e1, errStr];
    return @{ @"ok": @(e1 == SQLITE_OK), @"rc": @(e1), @"error": errStr, @"mode": @"direct" };
}

#pragma mark - 备份 / 还原

+ (NSString *)backupDir {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dir = [docs stringByAppendingPathComponent:@"HDTCCBackups"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                             withIntermediateDirectories:YES attributes:nil error:NULL];
    return dir;
}

+ (NSDictionary *)backup {
    [self prepare];
    NSDictionary *rd = hd_readall(kTCCDbPath);
    if (![rd[@"ok"] boolValue]) {
        return @{ @"ok": @NO, @"error": [NSString stringWithFormat:@"读失败 errno=%@", rd[@"errnoValue"]] };
    }
    NSString *name = [NSString stringWithFormat:@"tcc-%lld.db", (long long)time(NULL)];
    NSString *path = [[self backupDir] stringByAppendingPathComponent:name];
    BOOL ok = [(NSData *)rd[@"data"] writeToFile:path atomically:YES];
    [HDLog log:@"[tcc] 备份 %@ → %@ (%lu B)", name, ok ? @"ok" : @"失败",
          (unsigned long)[rd[@"size"] unsignedLongValue]];
    return @{ @"ok": @(ok), @"path": path, @"size": rd[@"size"] ?: @0 };
}

+ (NSDictionary *)restore {
    NSString *dir = [self backupDir];
    NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL];
    NSArray<NSString *> *dbs = [files filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"self BEGINSWITH 'tcc-' AND self ENDSWITH '.db'"]];
    NSArray<NSString *> *sorted = [dbs sortedArrayUsingSelector:@selector(compare:)];
    NSString *latest = sorted.lastObject;
    if (!latest.length) return @{ @"ok": @NO, @"error": @"没有备份" };

    NSData *data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:latest]];
    if (!data.length) return @{ @"ok": @NO, @"error": @"备份文件读不出来" };

    hd_unlink([kTCCDbPath stringByAppendingString:@"-wal"]);
    hd_unlink([kTCCDbPath stringByAppendingString:@"-shm"]);
    NSDictionary *wr = hd_write(kTCCDbPath, data);
    [HDLog log:@"[tcc] 还原 %@ → ok=%@ errno=%@", latest, wr[@"ok"], wr[@"errnoValue"]];
    return @{ @"ok": wr[@"ok"] ?: @NO, @"file": latest, @"errnoValue": wr[@"errnoValue"] ?: @0 };
}

@end
