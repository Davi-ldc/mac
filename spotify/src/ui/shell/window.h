// Borderless native macOS window built on MCWindow with global Space / Cmd+K / Cmd+[ / Cmd+] routing.
#import "mc_view.h"

NS_ASSUME_NONNULL_BEGIN

/// Concentric with the floating Liquid Glass sidebar (inset 8pt, radius 18pt -> center 26pt)
/// and vertically centered in the 52pt header bar (19 + 14/2 = 26pt).
extern const CGFloat kSPTrafficLightsInset;

@interface SPWindow : MCWindow
@property (nonatomic, copy, nullable) void (^onSpaceTogglePlayPause)(void);
@property (nonatomic, copy, nullable) void (^onFocusSearch)(void);
@property (nonatomic, copy, nullable) void (^onNavigateHome)(void);
@property (nonatomic, copy, nullable) void (^onNavigateBack)(void);
@property (nonatomic, copy, nullable) void (^onNavigateForward)(void);
@end

NS_ASSUME_NONNULL_END
