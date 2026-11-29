// Focused sidebar panes for Calls, Updates, Communities, Media thumbnail grid, and Starred messages.
#import <AppKit/AppKit.h>

#import "data/model.h"
#import "data/store.h"
#import "ui/navigator.h"

NS_ASSUME_NONNULL_BEGIN

@interface WARailListView : NSView <WAChangeObserver>
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, readonly) NSInteger activeMode;
@property (nonatomic, readonly) NSUInteger itemCount;

- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator;

- (void)showMode:(NSInteger)railTab;
- (void)reloadData;
- (void)releaseResources;
@end

NS_ASSUME_NONNULL_END
