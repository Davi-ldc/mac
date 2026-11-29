// Floating Liquid Glass Cmd+K Quick Switcher overlay for instant chat jumping & FTS5 message search.
#import <AppKit/AppKit.h>

#import "data/model.h"
#import "data/store.h"
#import "mc_list.h"
#import "ui/navigator.h"
#import "ui/search_field.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WASwitcherEntryKind) {
    WASwitcherEntryKindChat = 0,
    WASwitcherEntryKindSearchHit,
};

@interface WASwitcherEntry : NSObject
@property (nonatomic, readonly) WASwitcherEntryKind kind;
@property (nonatomic, readonly, nullable) WAChat *chat;
@property (nonatomic, readonly, nullable) WASearchHit *hit;
/// Pre-resolved display title (populated once on search so scrolling never queries SQLite).
@property (nonatomic, readonly, copy, nullable) NSString *chatTitle;
/// Pre-resolved avatar path (populated once on search so scrolling never queries SQLite).
@property (nonatomic, readonly, copy, nullable) NSString *avatarPath;
@property (nonatomic, readonly) BOOL isGroup;
@property (nonatomic, readonly, copy) NSString *rowKey;
@property (nonatomic, readonly) CGFloat rowHeight;

+ (instancetype)entryWithChat:(WAChat *)chat;
+ (instancetype)entryWithSearchHit:(WASearchHit *)hit
                         chatTitle:(nullable NSString *)chatTitle
                        avatarPath:(nullable NSString *)avatarPath
                           isGroup:(BOOL)isGroup;
@end

@interface WASwitcherRowView : MCVirtualListRowView
- (void)configureWithEntry:(WASwitcherEntry *)entry;
@end

@interface WAQuickSwitcherOverlay : NSView
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, readonly) WASearchField *searchField;
@property (nonatomic, readonly) MCVirtualListView *listView;
@property (nonatomic, readonly) BOOL isOpen;
/// Alias for `isOpen` kept for existing test compatibility.
@property (nonatomic, readonly) BOOL isPresented;
@property (nonatomic, readonly) NSArray<WAChat *> *filteredChats;
@property (nonatomic, readonly) NSInteger selectedIndex;
@property (nonatomic, copy, nullable) void (^onDismiss)(void);
@property (nonatomic, copy, nullable) void (^onSelectSearchHit)(WASearchHit *hit);

- (instancetype)initWithFrame:(NSRect)frame
                        store:(nullable WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator;

- (void)openWithStore:(WAStore *)store navigator:(nullable id<WANavigator>)navigator;
- (void)present;
- (void)dismiss;
- (BOOL)handleKeyEvent:(NSEvent *)event;
- (void)releaseRowResources;
@end

NS_ASSUME_NONNULL_END
