#import <UIKit/UIKit.h>

@class TPUsageStore;

NS_ASSUME_NONNULL_BEGIN

@interface TPStatsViewController : UIViewController

- (instancetype)initWithUsageStore:(nullable TPUsageStore *)usageStore
                      selfUsername:(nullable NSString *)selfUsername
                  onUsernameChange:(NSString * _Nullable (^)(NSString * _Nullable username))onUsernameChange NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
