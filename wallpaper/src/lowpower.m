#import "livewall.h"

void LWHoldInLowPowerMode(LWClock *clock) {
    void (^follow)(NSNotification *) = ^(NSNotification *note) {
        [clock setHold:LWHoldLowPower active:NSProcessInfo.processInfo.lowPowerModeEnabled];
    };
    follow(nil);
    // Posted on any thread, and only the main one may change the clock.
    [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoPowerStateDidChangeNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:follow];
}
