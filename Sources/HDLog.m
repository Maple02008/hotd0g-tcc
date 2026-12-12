#import "HDLog.h"

NSString *const HDLogDidChangeNotification = @"HDLogDidChangeNotification";

static NSMutableArray<NSString *> *gLines;
static NSLock *gLock;
static NSUInteger const kHDLogLimit = 6000;

@implementation HDLog

+ (void)initialize {
    if (self != [HDLog class]) return;
    gLines = [NSMutableArray array];
    gLock = [NSLock new];
}

+ (void)log:(NSString *)fmt, ... {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    [self line:s];
}

+ (void)line:(NSString *)text {
    NSString *s = text ?: @"(null)";
    [gLock lock];
    [gLines addObject:s];
    if (gLines.count > kHDLogLimit) {
        [gLines removeObjectsInRange:NSMakeRange(0, gLines.count - kHDLogLimit)];
    }
    [gLock unlock];
    NSLog(@"[hotd0g-tcc] %@", s);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:HDLogDidChangeNotification
                                                            object:nil];
    });
}

+ (void)clear {
    [gLock lock];
    [gLines removeAllObjects];
    [gLock unlock];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:HDLogDidChangeNotification
                                                            object:nil];
    });
}

+ (NSString *)text {
    [gLock lock];
    NSString *s = [gLines componentsJoinedByString:@"\n"];
    [gLock unlock];
    return s;
}

+ (NSUInteger)count {
    [gLock lock];
    NSUInteger n = gLines.count;
    [gLock unlock];
    return n;
}

@end
