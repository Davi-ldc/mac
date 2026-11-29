// Floating Liquid Glass message composer with lazy NSTextView, reply/edit banners, emoji picker, voice notes, paste & file drop.
#import <AppKit/AppKit.h>

#import "mc_view.h"
#import "data/model.h"
#import "ui/navigator.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAReplyBannerView : MCDrawnView
@property (nonatomic, strong, nullable) WAMessage *replyTarget;
@property (nonatomic, strong, nullable) WAMessage *editingTarget;
@property (nonatomic, copy, nullable) void (^onClose)(void);
@end

@interface WAComposerView : NSView
@property (nonatomic, weak, nullable) id<WANavigator> navigator;
@property (nonatomic, strong, nullable) WAMessage *replyTarget;
@property (nonatomic, strong, nullable) WAMessage *editingTarget;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, readonly, copy) NSString *composerText;
@property (nonatomic, readonly) BOOL isFocused;
@property (nonatomic, readonly) BOOL hasTextView;
@property (nonatomic, readonly) BOOL isRecordingVoiceNote;
@property (nonatomic, readonly) CGFloat preferredHeight;
@property (nonatomic, copy, nullable) NSString *recordingOutputDirectory;
@property (nonatomic, copy, nullable) NSString *mediaOutputDirectory;
@property (nonatomic, readonly, copy, nullable) NSString *pendingAttachmentPath;
@property (nonatomic, readonly) BOOL hasPendingAttachment;
@property (nonatomic, strong, nullable) NSPasteboard *pasteboardOverride;

@property (nonatomic, copy, nullable) void (^onPreferredHeightChange)(CGFloat newHeight);
@property (nonatomic, copy, nullable) void (^onHeightChange)(CGFloat newHeight);
@property (nonatomic, copy, nullable) void (^onSendText)(NSString *text, WAMessage * _Nullable replyTo);
@property (nonatomic, copy, nullable) void (^onAttachFile)(NSString *filePath);
@property (nonatomic, copy, nullable) void (^onTypingStateChange)(BOOL typing);
@property (nonatomic, copy, nullable) void (^onDraftChange)(NSString *text);

- (void)focusInput;
- (void)clearInput;
- (void)stopTypingPresence;
- (void)flushDraftNow;
- (void)setDraftText:(nullable NSString *)draft;
- (void)setChatJID:(nullable NSString *)chatJID draftText:(nullable NSString *)draft;
- (void)setDraftText:(nullable NSString *)draft forChatJID:(nullable NSString *)chatJID;
- (void)typeString:(NSString *)str;
- (BOOL)sendCurrentMessage;
- (BOOL)submitCurrentMessage;
- (void)attachFileAction:(nullable id)sender;

- (void)beginEditingMessage:(WAMessage *)message;
- (void)cancelEditing;
- (void)startVoiceNoteRecording;
- (void)cancelVoiceNoteRecording;
- (BOOL)canHandleAttachmentPasteFromPasteboard:(NSPasteboard *)pasteboard;
- (BOOL)handlePasteFromPasteboard:(NSPasteboard *)pasteboard;
- (void)setPendingAttachmentAtPath:(NSString *)filePath;
- (void)clearPendingAttachment;
@end

NS_ASSUME_NONNULL_END
