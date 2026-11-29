// Chat list item model (chat, pre-resolved FTS hit, section header) and virtualized row view.
#import <AppKit/AppKit.h>

#import "data/model.h"
#import "mc_list.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WAChatListItemKind) {
    WAChatListItemKindChat = 0,
    WAChatListItemKindSearchHit,
    WAChatListItemKindSectionHeader,
    WAChatListItemKindArchivedBanner,
};

@interface WAChatListItem : NSObject
@property (nonatomic, readonly) WAChatListItemKind kind;
@property (nonatomic, readonly, nullable) WAChat *chat;
@property (nonatomic, readonly, nullable) WASearchHit *searchHit;
/// Pre-fetched display title (populated once on search so scrolling never queries SQLite).
@property (nonatomic, readonly, copy, nullable) NSString *chatTitle;
/// Pre-fetched avatar file path (populated once on search so scrolling never queries SQLite).
@property (nonatomic, readonly, copy, nullable) NSString *avatarPath;
@property (nonatomic, readonly, copy, nullable) NSString *sectionTitle;
@property (nonatomic, readonly) NSInteger badgeCount;
/// Chat rows use `chat.jid` directly so `MCVirtualListView.refreshKeys:` matches `changedChatJIDs`.
@property (nonatomic, readonly, copy) NSString *rowKey;
@property (nonatomic, readonly) CGFloat rowHeight;

+ (instancetype)itemWithChat:(WAChat *)chat;
+ (instancetype)itemWithSearchHit:(WASearchHit *)hit
                        chatTitle:(nullable NSString *)chatTitle
                       avatarPath:(nullable NSString *)avatarPath;
+ (instancetype)itemWithSectionTitle:(NSString *)title key:(NSString *)key;
+ (instancetype)itemWithArchivedCount:(NSInteger)count;
@end

@interface WAChatRowView : MCVirtualListRowView
@property (nonatomic) BOOL hostedInGlass;
@property (nonatomic, copy, nullable) NSMenu * _Nullable (^contextMenuProvider)(WAChat *chat);

- (void)configureWithItem:(WAChatListItem *)item hostedInGlass:(BOOL)hostedInGlass;
@end

NS_ASSUME_NONNULL_END
