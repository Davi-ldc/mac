// Collapsible 44pt in-chat search bar with FTS match cycling, prev/next chevrons, and keyboard navigation.
#import <AppKit/AppKit.h>

#import "data/store.h"
#import "mc_view.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kWAInChatSearchBarHeight;

@interface WAInChatSearchBar : MCDrawnView
@property (nonatomic, readonly, getter=isOpen) BOOL open;
@property (nonatomic, readonly, copy, nullable) NSString *chatJID;
@property (nonatomic, readonly) NSUInteger matchCount;
@property (nonatomic, readonly) NSInteger currentMatchIndex;
@property (nonatomic, copy, nullable) void (^onSelectMessageID)(NSString *msgID);
@property (nonatomic, copy, nullable) void (^onClose)(void);

- (instancetype)initWithFrame:(NSRect)frame store:(WAStore *)store;
- (void)openForChatJID:(NSString *)chatJID;
- (void)closeSearch;
- (void)selectNextMatch;
- (void)selectPreviousMatch;
@end

NS_ASSUME_NONNULL_END
