// Pure CoreGraphics UI controls built on MCDrawnView (KeyCap, Button, SegmentedControl).
#import <AppKit/AppKit.h>

#import "mc_view.h"
#import "ui/icons.h"

NS_ASSUME_NONNULL_BEGIN

/// Compact keyboard shortcut keycap pill (`⌘K` / `Esc`) rendered in pure CoreGraphics.
@interface WAKeyCapButton : MCDrawnView
@property (nonatomic, copy) NSString *labelText;
@property (nonatomic, copy, nullable) void (^onPress)(void);

- (instancetype)initWithFrame:(NSRect)frame label:(NSString *)label;
@end

typedef NS_ENUM(NSInteger, WAButtonStyle) {
    WAButtonStylePlain = 0,
    WAButtonStyleSecondary,
    WAButtonStyleAccent,
    WAButtonStyleIcon,
};

@interface WAButton : MCDrawnView
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic) BOOL hasIcon;
@property (nonatomic) WAIconName icon;
@property (nonatomic) WAButtonStyle style;
@property (nonatomic) BOOL enabled;
@property (nonatomic) BOOL selected;
@property (nonatomic, copy, nullable) NSString *accessibilityTitle;
@property (nonatomic, copy, nullable) void (^onPress)(void);

- (instancetype)initWithFrame:(NSRect)frame
                        title:(nullable NSString *)title
                         icon:(WAIconName)icon
                      hasIcon:(BOOL)hasIcon
                        style:(WAButtonStyle)style;
- (CGFloat)preferredWidth;
@end

@interface WASegmentedControl : MCDrawnView
@property (nonatomic, copy) NSArray<NSString *> *segments;
@property (nonatomic) NSInteger selectedSegment;
@property (nonatomic) BOOL hostedInGlass;
@property (nonatomic, copy, nullable) void (^onSelectSegment)(NSInteger index);

- (instancetype)initWithFrame:(NSRect)frame segments:(NSArray<NSString *> *)segments;
- (CGFloat)preferredWidth;
@end

NS_ASSUME_NONNULL_END
