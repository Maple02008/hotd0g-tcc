#import "AppDelegate.h"
#import "HDLog.h"
#import "RootViewController.h"

#import "HDExtra.h"

#import <unistd.h>

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application
didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    // shim 的日志接进同一个日志页
    hd_set_logger(^(NSString *line) {
        if (line.length) [HDLog line:line];
    });

    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    RootViewController *root = [[RootViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:root];
    nav.navigationBar.prefersLargeTitles = NO;
    self.window.rootViewController = nav;
    [self.window makeKeyAndVisible];

    [HDLog log:@"[app] 启动完成，uid=%u", (unsigned)getuid()];
    return YES;
}

@end
