// Floating macOS Tahoe Liquid Glass navigation sidebar (expanded icon+label rows, compact fallback, badges, profile & settings).
#import <AppKit/AppKit.h>

#import "mc_view.h"
#import "ui/navigator.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WARailTab) {
    WARailTabChats = 0,
    WARailTabCalls,
    WARailTabUpdates,
    WARailTabCommunities,
    WARailTabMedia,
    WARailTabArchived,
    WARailTabStarred,
};

@interface WARailView : NSView
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic) WARailTab selectedTab;
@property (nonatomic) NSInteger unreadChatCount;
@property (nonatomic) NSInteger archivedUnreadCount;
@property (nonatomic, copy, nullable) NSString *profileName;
@property (nonatomic, copy, nullable) NSString *profileJID;
@property (nonatomic, readonly) CGRect settingsButtonRect;
@property (nonatomic, copy, nullable) void (^onSelectTab)(WARailTab tab);
@property (nonatomic, copy, nullable) void (^onSettingsClick)(NSView *anchorView);
@end

NS_ASSUME_NONNULL_END
