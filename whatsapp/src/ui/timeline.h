// Virtualized WhatsApp message timeline with lazy initial layout, dot-lattice canvas, inline PTT playback, and zero-jump pagination.
#import <AppKit/AppKit.h>

#import "mc_list.h"
#import "data/model.h"
#import "data/store.h"
#import "media/audio_ptt.h"
#import "ui/message_row.h"
#import "ui/navigator.h"
#import "ui/text.h"

NS_ASSUME_NONNULL_BEGIN

@interface WATimelineView : NSView <WAChangeObserver, MCVirtualListDataSource, WAMessageRowDelegate>
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, readonly) MCVirtualListView *listView;
@property (nonatomic, readonly) WATextMeasureEngine *textEngine;
@property (nonatomic, readonly, nullable) WAAudioPTTPlayer *audioPlayer;
@property (nonatomic, readonly) NSArray<WAMessage *> *displayedMessages;
@property (nonatomic, readonly) NSUInteger visibleRowCount;
@property (nonatomic, readonly) NSUInteger pooledRowCount;
@property (nonatomic, readonly) BOOL showingScrollToBottomButton;
@property (nonatomic, copy, nullable) NSString *pendingScrollToMessageID;
@property (nonatomic) CGFloat composerBottomInset;

- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                  audioPlayer:(nullable WAAudioPTTPlayer *)audioPlayer
                    navigator:(nullable id<WANavigator>)navigator;

- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator
                  audioPlayer:(nullable WAAudioPTTPlayer *)audioPlayer;

- (void)reloadActiveChatScrollingToBottom:(BOOL)scrollBottom;
- (void)reloadActiveChatTargetingMessageID:(NSString *)msgID;
- (void)scrollToMessageID:(NSString *)msgID;
- (void)releaseRowResources;
- (void)releaseResources;
@end

NS_ASSUME_NONNULL_END
