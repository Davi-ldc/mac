// 56pt draggable chat detail header with sidebar toggle, avatar, title/presence, status pill, and actions menu.
#import <AppKit/AppKit.h>

#import "data/model.h"
#import "mc_view.h"
#import "ui/controls.h"
#import "ui/navigator.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kWAChatHeaderHeight;

@interface WAChatHeaderView : MCDrawnView
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, strong, nullable) WAChat *chat;
@property (nonatomic) WAConnectionState connectionState;
@property (nonatomic, copy, nullable) NSString *statusMessage;
@property (nonatomic, copy, nullable) NSString *presenceText;
@property (nonatomic) BOOL sidebarCollapsed;
@property (nonatomic) BOOL privacyBlurEnabled;

@property (nonatomic, readonly) WAButton *sidebarButton;
@property (nonatomic, readonly) WAButton *privacyButton;
@property (nonatomic, readonly) WAButton *searchButton;
@property (nonatomic, readonly) WAButton *moreButton;
@property (nonatomic, readonly) CGFloat profileLeadingX;

@property (nonatomic, copy, nullable) void (^onToggleSidebar)(void);
@property (nonatomic, copy, nullable) void (^onOpenSearch)(void);
@property (nonatomic, copy, nullable) void (^onTogglePrivacyBlur)(void);

- (void)updateWithChat:(nullable WAChat *)chat
       connectionState:(WAConnectionState)state
         statusMessage:(nullable NSString *)statusMessage
          presenceText:(nullable NSString *)presenceText;
- (NSString *)resolvedSubtitleIsOnline:(BOOL * _Nullable)outIsOnline;
- (NSMenu *)buildMoreMenu;
- (void)releaseImages;
@end

NS_ASSUME_NONNULL_END
