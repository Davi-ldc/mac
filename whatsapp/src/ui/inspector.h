// Collapsible 310pt right-side Contact / Group Info inspector drawer with quick actions, media strip, starred count, and participants.
#import <AppKit/AppKit.h>

#import "data/model.h"
#import "data/store.h"
#import "ui/navigator.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAInspectorView : NSView
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, readonly, strong, nullable) WAChat *chat;
@property (nonatomic, copy, nullable) void (^onClose)(void);

- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator;
- (void)updateWithChat:(nullable WAChat *)chat;
- (void)releaseResources;
@end

NS_ASSUME_NONNULL_END
