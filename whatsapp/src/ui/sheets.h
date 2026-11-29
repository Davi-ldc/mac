// Floating Liquid Glass modal overlays for starting a new chat and forwarding messages.
#import <AppKit/AppKit.h>

#import "data/model.h"
#import "data/store.h"
#import "ui/navigator.h"

NS_ASSUME_NONNULL_BEGIN

@interface WANewChatOverlay : NSView
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, readonly, getter=isVisible) BOOL visible;
@property (nonatomic, copy, nullable) void (^onDismiss)(void);

- (void)showWithStore:(WAStore *)store;
- (void)reloadContacts;
- (void)dismiss;
- (BOOL)handleKeyEvent:(NSEvent *)event;
@end

@interface WAForwardOverlay : NSView
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, readonly, getter=isVisible) BOOL visible;
@property (nonatomic, readonly, strong, nullable) WAMessage *message;
@property (nonatomic, copy, nullable) void (^onDismiss)(void);

- (void)showForMessage:(WAMessage *)message store:(WAStore *)store;
- (void)dismiss;
- (BOOL)handleKeyEvent:(NSEvent *)event;
@end

NS_ASSUME_NONNULL_END
