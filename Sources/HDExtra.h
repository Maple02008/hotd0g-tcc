//
//  HDExtra.h — hotd0g 补齐：写原语、整文件读写、双路授权、respring
//
//  hotd0g 上游 PoC 只给了读（hd_read）。这里按同一套 extension 消费路径补齐
//  O_WRONLY / O_TRUNC 的写原语：sandbox_extension_consume 之后权限落在本进程，
//  所以普通 open()/write() 就能落到 /private/var/mobile/Library 下。
//

#import <Foundation/Foundation.h>
#import "Hotd0gShim.h"

NS_ASSUME_NONNULL_BEGIN

/// 整文件覆写（open O_WRONLY|O_CREAT|O_TRUNC）。返回 {ok, errnoValue, wrote, stage?}
NSDictionary *hd_write(NSString *path, NSData *data);

/// 整文件读取（不受 hd_read 单次上限影响）。返回 {ok, errnoValue, size, data?}
NSDictionary *hd_readall(NSString *path);

/// unlink(2)。返回 {ok, errnoValue}
NSDictionary *hd_unlink(NSString *path);

/// 双路授权：LocalStorage(fid=<inode>) + PhotosFileProvider 相对穿越。
/// 返回 {path, ok, readable, writable, fid:{}, photos:{}}
NSDictionary *hd_grant_rw(NSString *path);

/// 重启桌面。返回 {ok, method, rc?, pid?, tried?}
NSDictionary *hd_respring(void);

/// 本进程实际生效的 entitlement（SecTask 读自身代码签名）：
/// {platform-application, com.apple.private.security.no-container, get-task-allow, ...}
NSDictionary *hd_self_entitlements(void);

/// 直接问内核沙箱：0 = 允许，1 = 拒绝，其它 = 没问成。op 用 "file-read-data" / "file-write-data" /
/// "file-read-metadata" / "file-write-unlink"。
int hd_sandbox_check(NSString *path, const char *op);

/// 单路径全量探针：stat errno / access R,W / 沙箱四种操作判定 / 目录条目数。
NSDictionary *hd_probe_path(NSString *path);

/// 扫描 /private/var/mobile/Containers/Data/Application 得到已安装 App 的 bundle id。
NSArray<NSDictionary *> *hd_installed_apps(void);

/// 找一个真能写文件的临时目录（TrollStore 带 no-container 时 NSTemporaryDirectory 可能不可用）。
/// 依次试 NSTemporaryDirectory → Home/Documents → Home/tmp → Caches（先授权）。
NSString *_Nullable hd_scribble_dir(void);

NS_ASSUME_NONNULL_END
