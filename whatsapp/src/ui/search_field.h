// Lazy CoreGraphics search field: creates NSTextField only on focus/input and tears it down when unfocused & empty.
#import <AppKit/AppKit.h>

#import "mc_view.h"

NS_ASSUME_NONNULL_BEGIN

@interface WASearchField : MCDrawnView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *placeholder;
@property (nonatomic, readonly) BOOL isFocused;
@property (nonatomic) BOOL hostedInGlass;
@property (nonatomic) BOOL showKeyCap;
@property (nonatomic, copy) NSString *keyCapLabel;

@property (nonatomic, copy, nullable) void (^onTextChange)(NSString *text);
@property (nonatomic, copy, nullable) void (^onSubmit)(NSString *text);
@property (nonatomic, copy, nullable) void (^onEscape)(void);
@property (nonatomic, copy, nullable) void (^onKeyCapPress)(void);

- (void)focusSelectingAll:(BOOL)selectAll;
- (void)resignFocus;
- (void)clearAndResign:(BOOL)resign;
- (void)typeString:(NSString *)str;
@end

NS_ASSUME_NONNULL_END
