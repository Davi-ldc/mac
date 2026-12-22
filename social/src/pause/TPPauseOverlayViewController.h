#import <UIKit/UIKit.h>

@class TPPauseController;

NS_ASSUME_NONNULL_BEGIN

@interface TPPauseOverlayViewController : UIViewController

- (instancetype)initWithPauseController:(TPPauseController *)pauseController
                             completion:(void (^)(BOOL pausedActivated))completion NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
