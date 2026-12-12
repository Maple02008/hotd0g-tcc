//
//  HDTCC.h — TCC.db 读写（权限管理）
//
//  路径： /private/var/mobile/Library/TCC/TCC.db
//  表：   access(service, client, client_type, auth_value, ...)
//         auth_value = 2 允许 / 0 拒绝
//

#import <Foundation/Foundation.h>

@interface HDTCC : NSObject

+ (NSString *)dbPath;

/// @[ @[service, 中文名], ... ]
+ (NSArray<NSArray<NSString *> *> *)serviceTable;
+ (NSArray<NSString *> *)services;

/// 授权 TCC 目录 / 数据库，只跑一次。返回 {ok, dir, db, status}
+ (NSDictionary *)prepare;

/// 数据库是否可写（决定走直接 SQL 还是 拷贝-修改-回写）
+ (BOOL)writeAvailable;

/// 读取某个 App 的现有决策。返回 {ok, rows:@[{service, auth_value, ...}]}
+ (NSDictionary *)decisionsForClient:(NSString *)client;

/// 写入一条决策。返回 {ok, rc, sql?, error?}
+ (NSDictionary *)setService:(NSString *)service
                      client:(NSString *)client
                     allowed:(BOOL)allowed;

/// 备份 / 还原 TCC.db 到 App 自己的 Documents 目录
+ (NSDictionary *)backup;
+ (NSDictionary *)restore;

/// 设备上与 TCC 相关的诊断信息（schema 列、行数、权限）
+ (NSDictionary *)diagnostics;

@end
