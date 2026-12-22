#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, TPNavDecision) {
    TPNavDecisionAllow = 0,
    TPNavDecisionAllowLockedReel,
    TPNavDecisionRedirectToSearch,
    TPNavDecisionReturnToOrigin,
    TPNavDecisionCancel,
    TPNavDecisionOpenExternal,
};

@interface TPNavigationPolicy : NSObject

@property (nonatomic, assign, getter=isPaused) BOOL paused;
@property (nonatomic, copy, nullable) NSString *selfUsername;
@property (nonatomic, copy, readonly, nullable) NSString *allowedReelID;
@property (nonatomic, copy, readonly, nullable) NSString *allowedStoryOwner;
@property (nonatomic, assign, readonly) BOOL allowProfileHighlights;
@property (nonatomic, copy, readonly, nullable) NSString *originPath;
@property (nonatomic, copy, readonly, nullable) NSString *lastAllowedPath;

+ (NSURL *)initialURL;
+ (nullable NSString *)normalizedUsername:(nullable NSString *)raw;
+ (BOOL)isInstagramHost:(nullable NSString *)host;
+ (BOOL)isAuthHost:(nullable NSString *)host;
+ (BOOL)isAuthPath:(NSString *)path;
+ (BOOL)isDirectPath:(NSString *)path;
+ (BOOL)isDirectThreadPath:(NSString *)path;
+ (nullable NSString *)profileUsernameFromPath:(NSString *)path;
+ (nullable NSString *)reelIDFromPath:(NSString *)path;
+ (BOOL)isHighlightsStoryPath:(NSString *)path;
+ (nullable NSString *)storyUsernameFromPath:(NSString *)path;

- (NSURL *)originReturnURL;
- (TPNavDecision)evaluateURL:(NSURL *)url fromURL:(nullable NSURL *)sourceURL;
- (TPNavDecision)noteSPARoutePath:(NSString *)path;
- (void)resetTransientAllowances;

@end

NS_ASSUME_NONNULL_END
