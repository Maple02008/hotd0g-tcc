#import "HDStatusBar.h"
#import "HDExtra.h"
#import "HDLog.h"

#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <string.h>

static NSString *const kCacheA = @"/private/var/mobile/Library/Caches/com.apple.UIStatusBar";
static NSString *const kCacheB = @"/private/var/mobile/Library/Caches/com.apple.springboard";

@implementation HDStatusBar

+ (NSArray<NSArray<NSString *> *> *)groups {
    return @[
        @[ @"wifi",           @"Wi-Fi" ],
        @[ @"cellular",       @"信号格" ],
        @[ @"signal",         @"信号格(旧)" ],
        @[ @"airplane",       @"飞行模式" ],
        @[ @"bluetooth",      @"蓝牙" ],
        @[ @"battery",        @"电池" ],
        @[ @"location",       @"定位箭头" ],
        @[ @"alarm",          @"闹钟" ],
        @[ @"orientationlock",@"方向锁定" ],
        @[ @"rotationlock",   @"旋转锁定" ]
    ];
}

+ (NSArray<NSString *> *)keywords {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSArray<NSString *> *pair in [self groups]) [out addObject:pair.firstObject];
    return out;
}

#pragma mark - 目录

+ (NSArray<NSString *> *)cacheDirs {
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    for (NSString *d in @[ kCacheA, kCacheB ]) {
        hd_grant_rw(d);
        if ([hd_status(d)[@"exists"] boolValue]) [dirs addObject:d];
        else [HDLog log:@"[statusbar] 目录不存在：%@", d];
    }
    return dirs;
}

/// 广度优先递归列出文件，返回 @[ {path, size} ]
+ (NSArray<NSDictionary *> *)walk:(NSString *)root maxDepth:(NSUInteger)maxDepth {
    NSMutableArray<NSDictionary *> *files = [NSMutableArray array];
    NSMutableArray<NSArray *> *queue = [NSMutableArray arrayWithObject:@[ root, @0 ]];
    NSUInteger guard = 0;

    while (queue.count) {
        if (++guard > 4096) break;
        NSArray *node = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSString *path = node[0];
        NSUInteger depth = [node[1] unsignedIntegerValue];

        NSDictionary *l = hd_list(path);
        if (![l[@"ok"] boolValue]) {
            [HDLog log:@"[statusbar] 列目录失败 %@ errno=%@", path, l[@"errnoValue"] ?: @"?"];
            continue;
        }
        for (NSDictionary *e in l[@"entries"]) {
            NSString *child = e[@"path"];
            if (![child isKindOfClass:[NSString class]]) continue;
            if ([e[@"isDir"] boolValue]) {
                if (depth < maxDepth) [queue addObject:@[ child, @(depth + 1) ]];
            } else {
                NSNumber *size = e[@"size"];
                if (![size isKindOfClass:[NSNumber class]]) size = @0;
                [files addObject:@{ @"path": child, @"size": size }];
            }
        }
    }
    return files;
}

+ (BOOL)isPNG:(NSString *)path {
    return [path.pathExtension.lowercaseString isEqualToString:@"png"];
}

+ (BOOL)path:(NSString *)path matchesAny:(NSArray<NSString *> *)keywords {
    NSString *name = path.lastPathComponent.lowercaseString;
    for (NSString *kw in keywords) {
        if ([name containsString:kw.lowercaseString]) return YES;
    }
    return NO;
}

#pragma mark - PNG 尺寸

/// 读 PNG 头的 IHDR，返回 @{width,height}；失败返回 nil
+ (NSDictionary *)pngSize:(NSString *)path {
    NSDictionary *rd = hd_read(path, 0, 64);
    if (![rd[@"ok"] boolValue]) return nil;
    NSData *data = rd[@"data"];
    if (data.length < 33) return nil;

    const uint8_t *b = data.bytes;
    static const uint8_t sig[8] = { 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A };
    if (memcmp(b, sig, 8) != 0) return nil;
    if (memcmp(b + 12, "IHDR", 4) != 0) return nil;

    uint32_t w = ((uint32_t)b[16] << 24) | ((uint32_t)b[17] << 16) |
                 ((uint32_t)b[18] << 8)  |  (uint32_t)b[19];
    uint32_t h = ((uint32_t)b[20] << 24) | ((uint32_t)b[21] << 16) |
                 ((uint32_t)b[22] << 8)  |  (uint32_t)b[23];
    if (w == 0 || h == 0 || w > 4096 || h > 4096) return nil;
    return @{ @"width": @(w), @"height": @(h) };
}

/// 生成同尺寸全透明 PNG
+ (NSData *)transparentPNGWidth:(size_t)w height:(size_t)h {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs,
                                            (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextSetFillColorWithColor(ctx, [UIColor.clearColor CGColor]);
    CGContextFillRect(ctx, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h));

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!img) return nil;

    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)out, CFSTR("public.png"), 1, NULL);
    if (!dest) { CGImageRelease(img); return nil; }
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(img);
    return ok ? out : nil;
}

#pragma mark - 备份

+ (NSString *)backupDir {
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dir = [docs stringByAppendingPathComponent:@"StatusBarBackup"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                             withIntermediateDirectories:YES attributes:nil error:NULL];
    return dir;
}

+ (NSString *)manifestPath {
    return [[self backupDir] stringByAppendingPathComponent:@"map.plist"];
}

/// 原始路径 → 备份文件名（路径打平，避免权限问题）
+ (NSString *)backupNameForPath:(NSString *)path {
    NSString *flat = [path stringByReplacingOccurrencesOfString:@"/" withString:@"__"];
    return [flat stringByAppendingString:@".png"];
}

+ (NSArray<NSString *> *)lastManifest {
    NSDictionary *m = [NSDictionary dictionaryWithContentsOfFile:[self manifestPath]];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSString *k in [m.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [out addObject:k.lastPathComponent];
    }
    return out;
}

+ (NSUInteger)backupCount {
    NSDictionary *m = [NSDictionary dictionaryWithContentsOfFile:[self manifestPath]];
    return m.count;
}

+ (void)recordBackup:(NSString *)original backupFile:(NSString *)file {
    NSMutableDictionary *m = [[NSDictionary dictionaryWithContentsOfFile:[self manifestPath]] mutableCopy];
    if (!m) m = [NSMutableDictionary dictionary];
    m[original] = file;
    [m writeToFile:[self manifestPath] atomically:YES];
}

#pragma mark - 扫描 / 隐藏 / 还原

+ (NSDictionary *)scan {
    NSMutableArray<NSDictionary *> *hits = [NSMutableArray array];
    NSArray<NSString *> *kws = [self keywords];
    for (NSString *dir in [self cacheDirs]) {
        NSArray<NSDictionary *> *files = [self walk:dir maxDepth:4];
        for (NSDictionary *f in files) {
            NSString *path = f[@"path"];
            if (![self isPNG:path]) continue;
            if (![self path:path matchesAny:kws]) continue;
            NSDictionary *dim = [self pngSize:path];
            [hits addObject:@{
                @"path": path,
                @"size": f[@"size"] ?: @0,
                @"width": dim[@"width"] ?: @0,
                @"height": dim[@"height"] ?: @0
            }];
        }
    }
    [HDLog log:@"[statusbar] 扫描命中 %lu 个图标", (unsigned long)hits.count];
    return @{ @"ok": @YES, @"count": @(hits.count), @"files": hits };
}

+ (NSDictionary *)hideKeywords:(NSArray<NSString *> *)keywords {
    NSArray<NSString *> *kws = keywords.count ? keywords : [self keywords];
    [HDLog log:@"[statusbar] 隐藏关键字：%@", [kws componentsJoinedByString:@","]];

    NSUInteger matched = 0, hidden = 0, failed = 0;
    NSMutableArray<NSString *> *details = [NSMutableArray array];

    for (NSString *dir in [self cacheDirs]) {
        NSArray<NSDictionary *> *files = [self walk:dir maxDepth:4];
        for (NSDictionary *f in files) {
            NSString *path = f[@"path"];
            if (![self isPNG:path]) continue;
            if (![self path:path matchesAny:kws]) continue;
            matched++;
            if (![path hasPrefix:dir]) continue;

            NSDictionary *dim = [self pngSize:path];
            if (!dim) {
                failed++;
                [details addObject:[NSString stringWithFormat:@"%@ : 尺寸未知", path.lastPathComponent]];
                continue;
            }

            // 首次修改前留底
            NSDictionary *cur = hd_readall(path);
            if (![cur[@"ok"] boolValue]) {
                failed++;
                [details addObject:[NSString stringWithFormat:@"%@ : 读失败 errno=%@",
                                    path.lastPathComponent, cur[@"errnoValue"] ?: @"?"]];
                continue;
            }
            NSString *bak = [self backupNameForPath:path];
            NSString *bakPath = [[self backupDir] stringByAppendingPathComponent:bak];
            if (![[NSFileManager defaultManager] fileExistsAtPath:bakPath]) {
                [(NSData *)cur[@"data"] writeToFile:bakPath atomically:YES];
                [self recordBackup:path backupFile:bak];
            }

            NSData *blank = [self transparentPNGWidth:[dim[@"width"] unsignedLongValue]
                                              height:[dim[@"height"] unsignedLongValue]];
            if (!blank) {
                failed++;
                [details addObject:[NSString stringWithFormat:@"%@ : 生成透明图失败", path.lastPathComponent]];
                continue;
            }

            NSDictionary *wr = hd_write(path, blank);
            if ([wr[@"ok"] boolValue]) {
                hidden++;
                [details addObject:[NSString stringWithFormat:@"%@ : %lux%lu → 透明 (%lu B)",
                                    path.lastPathComponent,
                                    [dim[@"width"] unsignedLongValue],
                                    [dim[@"height"] unsignedLongValue],
                                    (unsigned long)blank.length]];
            } else {
                failed++;
                [details addObject:[NSString stringWithFormat:@"%@ : 写失败 errno=%@",
                                    path.lastPathComponent, wr[@"errnoValue"] ?: @"?"]];
            }
        }
    }

    [HDLog log:@"[statusbar] 命中 %lu 隐藏 %lu 失败 %lu", (unsigned long)matched,
          (unsigned long)hidden, (unsigned long)failed];
    return @{ @"ok": @(hidden > 0), @"matched": @(matched),
              @"hidden": @(hidden), @"failed": @(failed), @"details": details };
}

+ (NSDictionary *)restoreAll {
    [self cacheDirs];   // 重新拿目录授权，保证能写回
    NSDictionary *m = [NSDictionary dictionaryWithContentsOfFile:[self manifestPath]];
    if (m.count == 0) return @{ @"ok": @NO, @"error": @"没有备份可还原", @"restored": @0 };

    NSUInteger restored = 0, failed = 0;
    for (NSString *original in m.allKeys) {
        NSString *bak = m[original];
        NSData *data = [NSData dataWithContentsOfFile:
                        [[self backupDir] stringByAppendingPathComponent:bak]];
        if (!data.length) { failed++; continue; }
        NSDictionary *wr = hd_write(original, data);
        if ([wr[@"ok"] boolValue]) restored++;
        else failed++;
    }
    [HDLog log:@"[statusbar] 还原 %lu 失败 %lu", (unsigned long)restored, (unsigned long)failed];
    return @{ @"ok": @(restored > 0), @"restored": @(restored), @"failed": @(failed) };
}

#pragma mark - respring

+ (NSDictionary *)respring {
    [HDLog log:@"[statusbar] 重启 SpringBoard …"];
    NSDictionary *r = hd_respring();
    [HDLog log:@"[statusbar] respring 结果：%@", r];
    return r ?: @{ @"ok": @NO };
}

@end
