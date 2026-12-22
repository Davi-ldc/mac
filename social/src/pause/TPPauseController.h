#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT const NSInteger kTPPauseFrictionSeconds;
FOUNDATION_EXPORT const NSInteger kTPPauseDurationSeconds;

typedef uint64_t (^TPContinuousClockBlock)(void);

typedef NS_ENUM(NSInteger, TPPauseState) {
    TPPauseStateFocused = 0,
    TPPauseStateCountingDown,
    TPPauseStatePaused,
};

@class TPPauseController;

@protocol TPPauseControllerDelegate <NSObject>
- (void)pauseControllerDidChangeState:(TPPauseController *)controller;
@end

@interface TPPauseController : NSObject

@property (nonatomic, weak, nullable) id<TPPauseControllerDelegate> delegate;
@property (nonatomic, assign, readonly) TPPauseState state;
@property (nonatomic, assign, readonly, getter=isPaused) BOOL paused;

- (instancetype)init;
- (instancetype)initWithContinuousClock:(nullable TPContinuousClockBlock)clock NS_DESIGNATED_INITIALIZER;

- (void)startCountdown;
- (void)cancelCountdown;
- (void)handleAppDidResignActive;

/// Advances the 15s countdown based on monotonic elapsed time. Returns YES if pause activated.
- (BOOL)advanceCountdown;

/// Checks if the 5-minute pause expired (even across device sleep). Returns YES if it transitioned back to Focused.
- (BOOL)checkPauseExpiration;

- (void)resumeFocusNow;

- (NSInteger)remainingCountdownSeconds;
- (NSInteger)remainingPauseSeconds;

@end

NS_ASSUME_NONNULL_END
