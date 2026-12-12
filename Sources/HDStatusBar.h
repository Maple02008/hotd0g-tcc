//
//  HDStatusBar.h — 状态栏图标显隐
//
//  原理：SpringBoard 的状态栏图标是 prewarm 的 PNG 缓存，磁盘上两处：
//    /private/var/mobile/Library/Caches/com.apple.UIStatusBar/
//    /private/var/mobile/Library/Caches/com.apple.springboard/
//  把目标 PNG 换成“同尺寸全透明 PNG”，respring 后 SpringBoard 读到的就是空白图，
//  图标即隐藏；还原备份即恢复。
//

#import <Foundation/Foundation.h>

@interface HDStatusBar : NSObject

/// @[ @[关键字, 中文名], ... ]  关键字用于匹配文件名（小写包含判断）
+ (NSArray<NSArray<NSString *> *> *)groups;
+ (NSArray<NSString *> *)keywords;

/// 扫描：找出磁盘上与关键字匹配的图标文件
+ (NSDictionary *)scan;

/// 隐藏。返回 {ok, matched, hidden, failed, files}
+ (NSDictionary *)hideKeywords:(NSArray<NSString *> *)keywords;

/// 还原全部备份。返回 {ok, restored, failed}
+ (NSDictionary *)restoreAll;

/// 当前备份数量 / 最近一次操作记录
+ (NSUInteger)backupCount;
+ (NSArray<NSString *> *)lastManifest;

/// SpringBoard 重启
+ (NSDictionary *)respring;

@end
