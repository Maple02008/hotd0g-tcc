//
//  HDLog.h — 全局日志（界面“日志”页与 shim 的 L() 共用一条通道）
//

#import <Foundation/Foundation.h>

extern NSString *const HDLogDidChangeNotification;

@interface HDLog : NSObject

// 格式属性下标不含 self / _cmd：fmt 是第 1 个参数，可变实参从第 2 个开始
+ (void)log:(NSString *)fmt, ... NS_FORMAT_FUNCTION(1, 2);
+ (void)line:(NSString *)text;
+ (void)clear;
+ (NSString *)text;
+ (NSUInteger)count;

@end
