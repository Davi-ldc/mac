#import "TPSceneDelegate.h"

#import "TPRootViewController.h"

@implementation TPSceneDelegate {
    TPRootViewController *_rootController;
}

- (void)scene:(UIScene *)scene
willConnectToSession:(UISceneSession *)session
             options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }
    UIWindowScene *windowScene = (UIWindowScene *)scene;
    UIWindow *window = [[UIWindow alloc] initWithWindowScene:windowScene];
    window.backgroundColor = UIColor.systemBackgroundColor;

    _rootController = [[TPRootViewController alloc] init];
    window.rootViewController = _rootController;
    self.window = window;
    [window makeKeyAndVisible];
}

- (void)sceneDidBecomeActive:(UIScene *)scene {
    [_rootController handleSceneDidBecomeActive];
}

- (void)sceneWillResignActive:(UIScene *)scene {
    [_rootController handleSceneWillResignActive];
}

- (void)sceneDidEnterBackground:(UIScene *)scene {
    [_rootController handleSceneDidEnterBackground];
}

@end
