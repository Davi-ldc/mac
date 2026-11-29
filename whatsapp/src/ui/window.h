// Borderless WhatsApp window built on MCWindow with Shift+Cmd+H privacy blur and modal-safe shortcut routing.
#import "mc_view.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAWindow : MCWindow
@property (nonatomic, copy, nullable) BOOL (^isModalOverlayOpen)(void);
@property (nonatomic, copy, nullable) BOOL (^onModalKeyEvent)(NSEvent *event);
@property (nonatomic, copy, nullable) void (^onToggleSwitcher)(void);
@property (nonatomic, copy, nullable) void (^onTogglePrivacyBlur)(void);
@property (nonatomic, copy, nullable) void (^onFocusSearch)(void);
@property (nonatomic, copy, nullable) void (^onToggleInChatSearch)(void);
@property (nonatomic, copy, nullable) void (^onToggleInspector)(void);
@property (nonatomic, copy, nullable) void (^onNewChat)(void);
@property (nonatomic, copy, nullable) void (^onToggleSidebar)(void);
@property (nonatomic, copy, nullable) void (^onPrevChat)(void);
@property (nonatomic, copy, nullable) void (^onNextChat)(void);
@property (nonatomic, copy, nullable) void (^onSelectChatIndex)(NSUInteger index);
@property (nonatomic, copy, nullable) BOOL (^canHandlePaste)(NSPasteboard *pasteboard);
@property (nonatomic, copy, nullable) BOOL (^onPaste)(NSPasteboard *pasteboard);
@property (nonatomic, strong, nullable) NSPasteboard *pasteboardOverride;

- (instancetype)initWithContentRect:(NSRect)contentRect;
- (void)paste:(nullable id)sender;
@end

NS_ASSUME_NONNULL_END
