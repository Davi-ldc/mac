// Reusable CoreGraphics/CoreText message row view for MCVirtualListView with zero per-dequeue block churn.
#import <AppKit/AppKit.h>

#import "mc_list.h"
#import "data/model.h"
#import "ui/text.h"

NS_ASSUME_NONNULL_BEGIN

@class WAMessageRowView;

@protocol WAMessageRowDelegate <NSObject>
- (void)messageRow:(WAMessageRowView *)row didClickMediaForMessage:(WAMessage *)message;
- (void)messageRow:(WAMessageRowView *)row didToggleAudioForMessage:(WAMessage *)message;
- (void)messageRow:(WAMessageRowView *)row didSeekAudioForMessage:(WAMessage *)message fraction:(double)fraction;
- (void)messageRowDidCycleAudioRate:(WAMessageRowView *)row;
@optional
- (nullable NSMenu *)messageRow:(WAMessageRowView *)row contextMenuForMessage:(WAMessage *)message;
- (void)messageRow:(WAMessageRowView *)row didClickReactForMessage:(WAMessage *)message fromView:(NSView *)anchorView;
- (void)messageRow:(WAMessageRowView *)row didRequestContextMenuForMessage:(WAMessage *)message atPoint:(NSPoint)point;
- (void)messageRow:(WAMessageRowView *)row didClickReplyForMessage:(WAMessage *)message;
- (void)messageRow:(WAMessageRowView *)row didClickStartChatWithPhone:(NSString *)phone;
- (void)messageRow:(WAMessageRowView *)row didClickOpenLocationLatitude:(double)lat longitude:(double)lng label:(nullable NSString *)label;
- (void)messageRow:(WAMessageRowView *)row didClickOpenURLString:(NSString *)urlString;
@end

@interface WAMessageRowView : MCVirtualListRowView
@property (nonatomic, weak, nullable) id<WAMessageRowDelegate> delegate;
@property (nonatomic, strong, nullable) WATextMeasureEngine *textEngine;
@property (nonatomic, readonly, nullable) WAMessage *message;
@property (nonatomic) BOOL isAudioDownloading;

- (void)configureWithMessage:(WAMessage *)message
              showDateHeader:(BOOL)showDate
              showSenderName:(BOOL)showSender
               isAudioActive:(BOOL)isAudioActive
              isAudioPlaying:(BOOL)isAudioPlaying
            audioCurrentTime:(double)audioCurrentTime
               audioDuration:(double)audioDuration
           audioPlaybackRate:(float)audioPlaybackRate;

- (void)configureWithMessage:(WAMessage *)message
              showDateHeader:(BOOL)showDate
              showSenderName:(BOOL)showSender
              isFirstInGroup:(BOOL)isFirstInGroup
               isLastInGroup:(BOOL)isLastInGroup
                 isGroupChat:(BOOL)isGroupChat
            senderAvatarPath:(nullable NSString *)senderAvatarPath
               isAudioActive:(BOOL)isAudioActive
              isAudioPlaying:(BOOL)isAudioPlaying
            audioCurrentTime:(double)audioCurrentTime
               audioDuration:(double)audioDuration
           audioPlaybackRate:(float)audioPlaybackRate;
@end

NS_ASSUME_NONNULL_END
