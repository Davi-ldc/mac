// Shell navigation & user action protocol decoupling feature panes from WAShell.
#import <Foundation/Foundation.h>

#import "data/model.h"

NS_ASSUME_NONNULL_BEGIN

@class NSView;

@protocol WANavigator <NSObject>
- (void)selectChatWithJID:(NSString *)chatJID;
- (void)openQuickSwitcher;
- (void)focusSidebarSearch;
- (void)sendText:(NSString *)text replyTo:(nullable WAMessage *)replyTo;
- (void)sendMediaAtPath:(NSString *)filePath caption:(nullable NSString *)caption;
- (void)sendReaction:(NSString *)emoji toMessage:(WAMessage *)message;
- (void)deleteMessage:(WAMessage *)message forEveryone:(BOOL)forEveryone;
- (void)beginReplyToMessage:(WAMessage *)message;
- (void)markActiveChatRead;
- (void)markChatRead:(NSString *)chatJID;
- (void)togglePinChat:(NSString *)chatJID;
- (void)toggleMuteChat:(NSString *)chatJID;
- (void)toggleArchiveChat:(NSString *)chatJID;
- (void)requestDownloadMediaForMessage:(WAMessage *)message;
- (void)requestAvatarForJID:(NSString *)jid;
- (void)requestPairPhone:(NSString *)phone;
- (void)retryConnection;
- (void)logoutAccount;

@optional
- (void)toggleFavoriteChat:(NSString *)chatJID;
- (void)sendPTTAudioAtPath:(NSString *)filePath durationSec:(uint32_t)durationSec waveform:(nullable NSData *)waveform;
- (void)beginEditMessage:(WAMessage *)message;
- (void)editLastSentTextMessage;
- (void)commitEditMessage:(WAMessage *)message newText:(NSString *)newText;
- (void)toggleStarMessage:(WAMessage *)message;
- (void)togglePinMessage:(WAMessage *)message;
- (void)openForwardSheetForMessage:(WAMessage *)message;
- (void)forwardMessage:(WAMessage *)message toChatJID:(NSString *)destChatJID;
- (void)openMediaLightboxForMessage:(WAMessage *)message;
- (void)openEmojiPickerForMessage:(WAMessage *)message fromView:(NSView *)anchorView;
- (void)openQuickReactionBarForMessage:(WAMessage *)message fromView:(NSView *)anchorView;
- (void)toggleInChatSearch;
- (void)toggleInspector;
- (void)openNewChatSheet;
- (void)startChatWithPhone:(NSString *)phone;
- (void)selectChatWithJID:(NSString *)chatJID jumpToMessageID:(nullable NSString *)msgID;
- (void)openSettingsMenuFromView:(NSView *)anchorView;
- (void)togglePrivacyBlur;
- (NSArray<WAStickerItem *> *)stickersForPicker;
- (void)sendSticker:(WAStickerItem *)sticker replyTo:(nullable WAMessage *)replyTo;
- (void)createStickerFromFilePath:(NSString *)filePath replyTo:(nullable WAMessage *)replyTo;
- (void)toggleFavoriteSticker:(WAStickerItem *)sticker;
- (void)removeStickers:(NSArray<WAStickerItem *> *)stickers;
- (void)toggleFavoriteStickerForMessage:(WAMessage *)message;
- (BOOL)isStickerMessageFavorited:(WAMessage *)message;
- (void)requestDownloadSticker:(WAStickerItem *)sticker;
- (void)syncStickersNow;
- (void)openURLString:(NSString *)urlString;
- (void)openLocationLatitude:(double)lat longitude:(double)lng label:(nullable NSString *)label;
@end

NS_ASSUME_NONNULL_END
