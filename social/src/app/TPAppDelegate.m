#import "TPAppDelegate.h"

#import "TPSceneDelegate.h"

@implementation TPAppDelegate

- (BOOL)application:(UIApplication *)application
didFinishLaunchingWithOptions:(NSDictionary<UIApplicationLaunchOptionsKey, id> *)launchOptions {
    return YES;
}

- (UISceneConfiguration *)application:(UIApplication *)application
configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession
                              options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *cfg = [[UISceneConfiguration alloc] initWithName:nil
                                                              sessionRole:connectingSceneSession.role];
    cfg.delegateClass = [TPSceneDelegate class];
    return cfg;
}

@end
