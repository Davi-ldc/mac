// Shell user actions & WANavigator conformance: chat selection, messaging, read receipts, avatar dedup, and logout.
#import "ui/shell.h"

#import <ImageIO/ImageIO.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#import "mc_image.h"
#import "ui/emoji_picker.h"
#import "ui/text.h"

static const NSUInteger kWAMaxRequestedAvatarJIDs = 512;

static int64_t WAShellNowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

typedef struct {
    const char *ext;
    const char *mime;
} WAMimeMapping;

// Static extension table avoids linking UniformTypeIdentifiers.framework for outbound attachments.
static NSString *WAInferMimeTypeForPath(NSString *filePath) {
    static const WAMimeMapping kTable[] = {
        { "jpg",  "image/jpeg" },
        { "jpeg", "image/jpeg" },
        { "png",  "image/png" },
        { "webp", "image/webp" },
        { "gif",  "image/gif" },
        { "heic", "image/heic" },
        { "heif", "image/heif" },
        { "bmp",  "image/bmp" },
        { "tif",  "image/tiff" },
        { "tiff", "image/tiff" },
        { "svg",  "image/svg+xml" },
        { "mp4",  "video/mp4" },
        { "m4v",  "video/mp4" },
        { "mov",  "video/quicktime" },
        { "mkv",  "video/x-matroska" },
        { "webm", "video/webm" },
        { "avi",  "video/x-msvideo" },
        { "3gp",  "video/3gpp" },
        { "ogg",  "audio/ogg" },
        { "oga",  "audio/ogg" },
        { "opus", "audio/ogg" },
        { "mp3",  "audio/mpeg" },
        { "m4a",  "audio/mp4" },
        { "aac",  "audio/aac" },
        { "wav",  "audio/wav" },
        { "flac", "audio/flac" },
        { "amr",  "audio/amr" },
        { "pdf",  "application/pdf" },
        { "txt",  "text/plain" },
        { "md",   "text/markdown" },
        { "csv",  "text/csv" },
        { "json", "application/json" },
        { "xml",  "application/xml" },
        { "html", "text/html" },
        { "rtf",  "application/rtf" },
        { "doc",  "application/msword" },
        { "docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document" },
        { "xls",  "application/vnd.ms-excel" },
        { "xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" },
        { "ppt",  "application/vnd.ms-powerpoint" },
        { "pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation" },
        { "zip",  "application/zip" },
        { "gz",   "application/gzip" },
        { "tar",  "application/x-tar" },
        { "7z",   "application/x-7z-compressed" },
        { "rar",  "application/vnd.rar" },
    };

    NSString *ext = filePath.pathExtension.lowercaseString;
    const char *cExt = ext.UTF8String;
    if (cExt && cExt[0] != '\0') {
        const size_t count = sizeof(kTable) / sizeof(kTable[0]);
        for (size_t i = 0; i < count; i++) {
            if (strcmp(cExt, kTable[i].ext) == 0) {
                return [NSString stringWithUTF8String:kTable[i].mime];
            }
        }
    }
    return @"application/octet-stream";
}

static WAMessageKind WAMessageKindForMime(NSString *mime) {
    NSString *lower = mime.lowercaseString;
    if ([lower hasPrefix:@"image/"]) return WAMessageKindImage;
    if ([lower hasPrefix:@"video/"]) return WAMessageKindVideo;
    if ([lower containsString:@"ogg"] || [lower containsString:@"opus"]) return WAMessageKindPTT;
    if ([lower hasPrefix:@"audio/"]) return WAMessageKindAudio;
    return WAMessageKindDocument;
}

static uint64_t WAFileSizeAtPath(NSString *filePath) {
    struct stat st;
    if (filePath.fileSystemRepresentation && stat(filePath.fileSystemRepresentation, &st) == 0 && st.st_size > 0) {
        return (uint64_t)st.st_size;
    }
    return 0;
}

static void WAReadImageDimensionsAtPath(NSString *filePath, int32_t *outWidth, int32_t *outHeight) {
    if (outWidth) *outWidth = 0;
    if (outHeight) *outHeight = 0;
    if (!filePath.length) return;
    NSDictionary *noCache = @{ (__bridge NSString *)kCGImageSourceShouldCache: @NO };
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:filePath],
                                                      (__bridge CFDictionaryRef)noCache);
    if (!src) return;
    if (CGImageSourceGetCount(src) > 0) {
        NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, (__bridge CFDictionaryRef)noCache));
        int32_t w = [props[(__bridge id)kCGImagePropertyPixelWidth] intValue];
        int32_t h = [props[(__bridge id)kCGImagePropertyPixelHeight] intValue];
        int orient = [props[(__bridge id)kCGImagePropertyOrientation] intValue];
        if (orient >= 5 && orient <= 8) {
            int32_t tmp = w;
            w = h;
            h = tmp;
        }
        if (outWidth) *outWidth = MAX(0, w);
        if (outHeight) *outHeight = MAX(0, h);
    }
    CFRelease(src);
}

@implementation WAShell (Actions)

- (NSString *)nextReqID {
    _reqSequence++;
    return [NSString stringWithFormat:@"req-%llu-%lld", (unsigned long long)_reqSequence, (long long)WAShellNowMs()];
}

#pragma mark - Navigation & Chat Switching

- (void)focusSearch {
    [self focusSidebarSearch];
}

- (void)focusSidebarSearch {
    if (self.inPairingMode) return;
    if (_activeRailTab != WARailTabChats && _activeRailTab != WARailTabArchived) {
        [self selectRailTab:WARailTabChats];
    } else if (self.sidebarCollapsed) {
        [self toggleSidebar];
    }
    [self.chatListView focusSearch];
}

- (void)openQuickSwitcher {
    [self presentQuickSwitcherOverlay];
}

- (void)selectPreviousChat {
    [self selectRelativeChat:-1];
}

- (void)selectNextChat {
    [self selectRelativeChat:1];
}

- (void)selectRelativeChat:(NSInteger)delta {
    NSArray<WAChat *> *chats = self.chatListView.displayedChats.count ? self.chatListView.displayedChats : self.store.chats;
    if (!chats.count) return;

    NSInteger currentIdx = -1;
    NSString *activeJID = self.store.activeChatJID;
    if (activeJID.length) {
        for (NSUInteger i = 0; i < chats.count; i++) {
            if ([chats[i].jid isEqualToString:activeJID]) {
                currentIdx = (NSInteger)i;
                break;
            }
        }
    }

    NSInteger nextIdx;
    if (currentIdx < 0) {
        nextIdx = (delta >= 0) ? 0 : (NSInteger)chats.count - 1;
    } else {
        nextIdx = currentIdx + delta;
        if (nextIdx < 0) nextIdx = 0;
        if (nextIdx >= (NSInteger)chats.count) nextIdx = (NSInteger)chats.count - 1;
    }

    [self selectChatWithJID:chats[(NSUInteger)nextIdx].jid];
}

- (void)selectDisplayedChatAtIndex:(NSUInteger)index {
    [self jumpToChatAtIndex:index];
}

- (void)jumpToChatAtIndex:(NSUInteger)index {
    NSArray<WAChat *> *chats = self.chatListView.displayedChats.count ? self.chatListView.displayedChats : self.store.chats;
    if (index >= chats.count) return;
    [self selectChatWithJID:chats[index].jid];
}

- (void)openSearchHit:(WASearchHit *)hit {
    if (!hit.chatJID.length) return;
    [self selectChatWithJID:hit.chatJID targetMessageID:hit.msgID];
}

- (void)selectChatWithJID:(NSString *)chatJID {
    [self selectChatWithJID:chatJID targetMessageID:nil];
}

- (void)selectChatWithJID:(NSString *)chatJID jumpToMessageID:(nullable NSString *)msgID {
    [self selectChatWithJID:chatJID targetMessageID:msgID];
}

- (void)selectChatWithJID:(NSString *)chatJID targetMessageID:(nullable NSString *)targetMsgID {
    if (!chatJID.length) return;

    NSString *previousJID = self.store.activeChatJID;
    WAComposerView *composer = self.composerView;
    if (composer) {
        [composer flushDraftNow];
    }
    if (previousJID.length && composer) {
        NSString *currentDraft = composer.text;
        NSString *normalized = currentDraft.length ? currentDraft : nil;
        NSString *existing = [self.store chatWithJID:previousJID].draftText;
        if (!((normalized == existing) || (normalized && existing && [normalized isEqualToString:existing]))) {
            [self.store setChat:previousJID draftText:normalized];
        }
    }

    BOOL chatChanged = !([previousJID isEqualToString:chatJID]);
    if (chatChanged) {
        composer.replyTarget = nil;
        [composer cancelEditing];
    }
    if (chatChanged || self.store.activeMessages.count == 0) {
        [self.store selectChatWithJID:chatJID];
    }

    if (targetMsgID.length) {
        [self.store loadMessagesUntilMessageID:targetMsgID inChat:chatJID];
    }

    WAChat *active = self.store.activeChat;
    self.chatListView.selectedChatJID = active.jid;
    if (chatChanged) {
        [composer setDraftText:active.draftText forChatJID:active.jid];
        _composerChatJID = [active.jid copy];
    }
    [self syncPairingVisibility];
    [self syncHeaderFromStore];

    if (targetMsgID.length) {
        [self.timelineView reloadActiveChatTargetingMessageID:targetMsgID];
    } else {
        self.timelineView.pendingScrollToMessageID = nil;
        [self.timelineView reloadActiveChatScrollingToBottom:YES];
    }

    if (!WAIsGroupJID(chatJID) && (!active || !active.isGroup)) {
        [self.protocolClient subscribePresenceForJID:chatJID];
    } else {
        [self requestGroupInfoIfNeededForChat:active];
    }
    [self syncInspectorFromStore];

    if (active.unreadCount > 0 &&
        self.store.connectionState == WAConnectionConnected &&
        self.window.isKeyWindow) {
        [self markChatRead:active.jid];
    }
}

#pragma mark - Composer Draft & Presence

- (void)handleTypingStateChange:(BOOL)typing {
    NSString *chatJID = self.store.activeChatJID;
    if (!chatJID.length || self.store.connectionState != WAConnectionConnected) return;
    [self.protocolClient sendPresence:(typing ? @"composing" : @"paused") forChat:chatJID];
}

- (void)handleDraftChange:(NSString *)text {
    NSString *chatJID = _composerChatJID.length ? _composerChatJID : self.store.activeChatJID;
    if (!chatJID.length) return;
    NSString *normalized = text.length ? text : nil;
    NSString *existing = [self.store chatWithJID:chatJID].draftText;
    if ((normalized == existing) || (normalized && existing && [normalized isEqualToString:existing])) {
        return;
    }
    [self.store setChat:chatJID draftText:normalized];
}

#pragma mark - Messaging & Reactions

- (void)sendText:(NSString *)text replyTo:(nullable WAMessage *)replyTo {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *chatJID = self.store.activeChatJID;
    if (!trimmed.length || !chatJID.length) return;

    NSString *reqID = [self nextReqID];
    int64_t nowMs = WAShellNowMs();
    NSString *replySender = nil;
    if (replyTo) {
        replySender = replyTo.fromMe ? @"You" : (replyTo.senderName ?: replyTo.senderJID);
    }

    WAMessage *optimistic = [[WAMessage alloc] initWithMsgID:[@"local-" stringByAppendingString:reqID]
                                                     chatJID:chatJID
                                                   senderJID:self.store.selfJID ?: kWASelfPlaceholderJID
                                                  senderName:self.store.pushName
                                                      fromMe:YES
                                                 timestampMs:nowMs
                                                        kind:WAMessageKindText
                                                      status:WAMessageStatusPending
                                                        text:text
                                                     caption:nil
                                                   replyToID:replyTo.msgID
                                             replySenderName:replySender
                                                replyPreview:replyTo.displayPreviewText
                                                       media:nil
                                                   reactions:nil
                                                      edited:NO
                                                  localReqID:reqID];

    [self.store setChat:chatJID draftText:nil];
    [self.store insertOptimisticMessage:optimistic];
    self.composerView.replyTarget = nil;
    [self.protocolClient sendText:text toChat:chatJID replyTo:replyTo reqID:reqID];
}

- (void)sendMediaAtPath:(NSString *)filePath caption:(nullable NSString *)caption {
    NSString *chatJID = self.store.activeChatJID;
    if (!filePath.length || !chatJID.length) return;

    NSString *mime = WAInferMimeTypeForPath(filePath);
    WAMessageKind kind = WAMessageKindForMime(mime);
    uint64_t fileLen = WAFileSizeAtPath(filePath);
    int32_t imgW = 0, imgH = 0;
    if (kind == WAMessageKindImage || kind == WAMessageKindSticker) {
        WAReadImageDimensionsAtPath(filePath, &imgW, &imgH);
    }
    NSString *reqID = [self nextReqID];
    int64_t nowMs = WAShellNowMs();

    WAMediaDescriptor *media = [[WAMediaDescriptor alloc] initWithMediaType:WAMessageKindToString(kind)
                                                                   mimeType:mime
                                                                 directPath:nil
                                                                mediaKeyB64:nil
                                                           fileEncSha256B64:nil
                                                              fileSha256B64:nil
                                                                 fileLength:fileLen
                                                                      width:imgW
                                                                     height:imgH
                                                                durationSec:0
                                                                   fileName:filePath.lastPathComponent
                                                                  localPath:filePath
                                                               waveformData:nil];

    WAMessage *optimistic = [[WAMessage alloc] initWithMsgID:[@"local-" stringByAppendingString:reqID]
                                                     chatJID:chatJID
                                                   senderJID:self.store.selfJID ?: kWASelfPlaceholderJID
                                                  senderName:self.store.pushName
                                                      fromMe:YES
                                                 timestampMs:nowMs
                                                        kind:kind
                                                      status:WAMessageStatusPending
                                                        text:nil
                                                     caption:caption.length ? caption : nil
                                                   replyToID:nil
                                             replySenderName:nil
                                                replyPreview:nil
                                                       media:media
                                                   reactions:nil
                                                      edited:NO
                                                  localReqID:reqID];

    if (caption.length > 0) {
        [self.store setChat:chatJID draftText:nil];
    }
    [self.store insertOptimisticMessage:optimistic];
    [self.protocolClient sendMediaAtPath:filePath mimeType:mime caption:caption toChat:chatJID reqID:reqID];
}

- (void)sendReaction:(NSString *)emoji toMessage:(WAMessage *)message {
    if (!message.chatJID.length || !message.msgID.length) return;
    NSString *requested = emoji ?: @"";
    NSString *selfJID = self.store.selfJID ?: kWASelfPlaceholderJID;
    NSString *effectiveEmoji = requested;
    NSString *effectiveSender = selfJID;

    if (requested.length > 0) {
        WAMessage *latest = message;
        NSArray<WAMessage *> *pool = [message.chatJID isEqualToString:self.store.activeChatJID]
            ? self.store.activeMessages
            : [self.store messagesForChatJID:message.chatJID];
        for (NSInteger i = (NSInteger)pool.count - 1; i >= 0; i--) {
            WAMessage *candidate = pool[(NSUInteger)i];
            if ([candidate.msgID isEqualToString:message.msgID]) {
                latest = candidate;
                break;
            }
        }
        for (WAReaction *existing in latest.reactions) {
            BOOL isSelf = [existing.senderJID isEqualToString:selfJID] ||
                          [existing.senderJID isEqualToString:kWASelfPlaceholderJID];
            if (isSelf && [existing.emoji isEqualToString:requested]) {
                effectiveEmoji = @"";
                effectiveSender = existing.senderJID;
                break;
            }
        }
    }

    WAReaction *rx = [[WAReaction alloc] initWithEmoji:effectiveEmoji
                                             senderJID:effectiveSender
                                           timestampMs:WAShellNowMs()];
    [self.store applyReaction:rx chatJID:message.chatJID targetMsgID:message.msgID];
    [self.protocolClient sendReaction:effectiveEmoji toMessage:message reqID:[self nextReqID]];
}

- (void)deleteMessage:(WAMessage *)message forEveryone:(BOOL)forEveryone {
    if (!message.chatJID.length || !message.msgID.length) return;
    if (forEveryone) {
        [self.store revokeMessageInChat:message.chatJID msgID:message.msgID];
    } else {
        [self.store deleteMessageLocallyInChat:message.chatJID msgID:message.msgID];
    }
    [self.protocolClient deleteMessage:message forEveryone:forEveryone reqID:[self nextReqID]];
}

- (void)beginReplyToMessage:(WAMessage *)message {
    [self.composerView cancelEditing];
    self.composerView.replyTarget = message;
    [self.composerView focusInput];
}

- (void)beginEditMessage:(WAMessage *)message {
    if (!message || !message.fromMe || message.kind != WAMessageKindText) return;
    [self.composerView beginEditingMessage:message];
}

- (void)editLastSentTextMessage {
    NSArray<WAMessage *> *msgs = self.store.activeMessages;
    for (NSInteger i = (NSInteger)msgs.count - 1; i >= 0; i--) {
        WAMessage *m = msgs[(NSUInteger)i];
        if (m.fromMe && m.kind == WAMessageKindText && m.text.length > 0) {
            [self beginEditMessage:m];
            return;
        }
    }
}

- (void)commitEditMessage:(WAMessage *)message newText:(NSString *)newText {
    NSString *trimmed = [newText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!message.chatJID.length || !message.msgID.length || !trimmed.length) return;
    [self.store applyEditText:trimmed forChat:message.chatJID msgID:message.msgID];
    if ([self.protocolClient respondsToSelector:@selector(editMessage:newText:reqID:)]) {
        [self.protocolClient editMessage:message newText:trimmed reqID:[self nextReqID]];
    }
}

- (void)sendPTTAudioAtPath:(NSString *)filePath
               durationSec:(uint32_t)durationSec
                  waveform:(nullable NSData *)waveform {
    NSString *chatJID = self.store.activeChatJID;
    if (!chatJID.length || !filePath.length) return;

    NSString *reqID = [self nextReqID];
    int64_t nowMs = WAShellNowMs();
    WAMediaDescriptor *media = [[WAMediaDescriptor alloc] initWithMediaType:@"ptt"
                                                                   mimeType:@"audio/ogg; codecs=opus"
                                                                 directPath:nil
                                                                mediaKeyB64:nil
                                                           fileEncSha256B64:nil
                                                              fileSha256B64:nil
                                                                 fileLength:WAFileSizeAtPath(filePath)
                                                                      width:0
                                                                     height:0
                                                                durationSec:(int32_t)durationSec
                                                                   fileName:filePath.lastPathComponent
                                                                  localPath:filePath
                                                               waveformData:waveform];

    WAMessage *optimistic = [[WAMessage alloc] initWithMsgID:reqID
                                                     chatJID:chatJID
                                                   senderJID:self.store.selfJID ?: kWASelfPlaceholderJID
                                                  senderName:self.store.pushName ?: @"You"
                                                      fromMe:YES
                                                 timestampMs:nowMs
                                                        kind:WAMessageKindPTT
                                                      status:WAMessageStatusPending
                                                        text:nil
                                                     caption:nil
                                                   replyToID:nil
                                             replySenderName:nil
                                                replyPreview:nil
                                                       media:media
                                                   reactions:@[]
                                                      edited:NO
                                                  localReqID:reqID];

    [self.store insertOptimisticMessage:optimistic];
    if ([self.protocolClient respondsToSelector:@selector(sendPTTAudioAtPath:durationSec:waveform:toChat:reqID:)]) {
        [self.protocolClient sendPTTAudioAtPath:filePath
                                    durationSec:(NSInteger)durationSec
                                       waveform:waveform
                                         toChat:chatJID
                                          reqID:reqID];
    } else {
        [self.protocolClient sendMediaAtPath:filePath
                                    mimeType:@"audio/ogg; codecs=opus"
                                     caption:nil
                                      toChat:chatJID
                                       reqID:reqID];
    }
}

- (void)toggleStarMessage:(WAMessage *)message {
    if (!message.chatJID.length || !message.msgID.length) return;
    BOOL next = !message.starred;
    [self.store setMessageStarred:next forChat:message.chatJID msgID:message.msgID];
    if ([self.protocolClient respondsToSelector:@selector(starMessage:starred:reqID:)]) {
        [self.protocolClient starMessage:message starred:next reqID:[self nextReqID]];
    }
}

- (void)togglePinMessage:(WAMessage *)message {
    if (!message.chatJID.length || !message.msgID.length) return;
    BOOL next = !message.pinnedInChat;
    [self.store setMessagePinned:next forChat:message.chatJID msgID:message.msgID];
}

- (void)forwardMessage:(WAMessage *)message toChatJID:(NSString *)destChatJID {
    if (!message || !destChatJID.length) return;
    NSString *reqID = [self nextReqID];
    int64_t nowMs = WAShellNowMs();
    WAMessage *optimistic = [[WAMessage alloc] initWithMsgID:reqID
                                                     chatJID:destChatJID
                                                   senderJID:self.store.selfJID ?: kWASelfPlaceholderJID
                                                  senderName:self.store.pushName ?: @"You"
                                                      fromMe:YES
                                                 timestampMs:nowMs
                                                        kind:message.kind
                                                      status:WAMessageStatusPending
                                                        text:message.text
                                                     caption:message.caption
                                                   replyToID:nil
                                             replySenderName:nil
                                                replyPreview:nil
                                                       media:message.media
                                                   reactions:@[]
                                                      edited:NO
                                                     starred:NO
                                                   forwarded:YES
                                                pinnedInChat:NO
                                                  localReqID:reqID];
    [self.store insertOptimisticMessage:optimistic];
    if ([self.protocolClient respondsToSelector:@selector(forwardMessage:toChat:reqID:)]) {
        [self.protocolClient forwardMessage:message toChat:destChatJID reqID:reqID];
    }
}

- (void)startChatWithPhone:(NSString *)phone {
    NSString *trimmed = [phone stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return;
    if ([self.protocolClient respondsToSelector:@selector(startChatWithPhone:reqID:)]) {
        [self.protocolClient startChatWithPhone:trimmed reqID:[self nextReqID]];
    }
}

- (void)requestGroupInfoIfNeededForChat:(nullable WAChat *)chat {
    if (!chat || !chat.isGroup || !chat.jid.length) return;
    if (chat.participants.count > 0) return;
    if ([_requestedGroupInfoJIDs containsObject:chat.jid]) return;
    if (![self.protocolClient respondsToSelector:@selector(requestGroupInfoForJID:)]) return;
    [_requestedGroupInfoJIDs addObject:chat.jid];
    [self.protocolClient requestGroupInfoForJID:chat.jid];
}

#pragma mark - Read Receipts & Chat Metadata

- (void)markActiveChatRead {
    if (self.store.activeChatJID.length) {
        [self markChatRead:self.store.activeChatJID];
    }
}

- (void)markChatRead:(NSString *)chatJID {
    if (!chatJID.length) return;
    WAChat *chat = [self.store chatWithJID:chatJID];
    if (!chat) return;

    BOOL hadUnread = (chat.unreadCount > 0);
    if (self.store.connectionState != WAConnectionConnected) {
        // Offline: clear local unread count without poisoning _sentReadIDsByChat or _lastReadTsByChat.
        [self.store markChatRead:chatJID];
        return;
    }

    int64_t lastReadTs = _lastReadTsByChat[chatJID].longLongValue;
    NSMutableSet<NSString *> *sentIDs = _sentReadIDsByChat[chatJID];
    if (!sentIDs) {
        sentIDs = [NSMutableSet set];
        _sentReadIDsByChat[chatJID] = sentIDs;
    }

    NSMutableArray<NSString *> *senderOrder = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *idsBySender = [NSMutableDictionary new];
    __block NSUInteger collected = 0;
    __block int64_t maxNewTs = lastReadTs;

    void (^collectFromMessages)(NSArray<WAMessage *> *) = ^(NSArray<WAMessage *> *source) {
        for (NSInteger i = (NSInteger)source.count - 1; i >= 0 && collected < 40; i--) {
            WAMessage *m = source[(NSUInteger)i];
            if (m.fromMe || !m.msgID.length) continue;
            if (m.kind == WAMessageKindSystem || m.kind == WAMessageKindRevoked) continue;
            if (m.status == WAMessageStatusRead || m.status == WAMessageStatusPlayed) continue;
            if ([sentIDs containsObject:m.msgID]) continue;
            if (lastReadTs > 0 && m.timestampMs > 0 && m.timestampMs < lastReadTs) continue;

            // Group receipts require per-sender sender_jid; skip group messages without one so we don't send invalid receipts.
            NSString *senderKey = m.senderJID.length ? m.senderJID : (chat.isGroup ? @"" : chatJID);
            if (chat.isGroup && !senderKey.length) continue;

            NSMutableArray<NSString *> *bucket = idsBySender[senderKey];
            if (!bucket) {
                bucket = [NSMutableArray new];
                idsBySender[senderKey] = bucket;
                [senderOrder addObject:senderKey];
            }
            [bucket addObject:m.msgID];
            [sentIDs addObject:m.msgID];
            if (m.timestampMs > maxNewTs) maxNewTs = m.timestampMs;
            collected++;
        }
    };

    NSArray<WAMessage *> *inMemoryMsgs = [chatJID isEqualToString:self.store.activeChatJID]
        ? self.store.activeMessages
        : [self.store messagesForChatJID:chatJID];
    collectFromMessages(inMemoryMsgs);

    // If in-memory messages had no unread incoming messages (e.g. inactive or LRU-evicted chat, especially groups),
    // query SQLite directly so per-sender sender_jid is preserved for group receipts.
    if (collected == 0 && self.store.database) {
        NSArray<WAMessage *> *dbUnread = [self.store.database loadUnreadIncomingMessagesForChat:chatJID limit:40];
        if (dbUnread.count > 0) {
            collectFromMessages(dbUnread);
        }
    }

    // For 1:1 chats without loaded message rows yet, chatJID itself is the sender JID.
    if (collected == 0 && hadUnread && !chat.isGroup && chat.lastMessageID.length && !chat.lastMessageFromMe) {
        if (![sentIDs containsObject:chat.lastMessageID]) {
            idsBySender[chatJID] = [NSMutableArray arrayWithObject:chat.lastMessageID];
            [senderOrder addObject:chatJID];
            [sentIDs addObject:chat.lastMessageID];
            if (chat.lastMessageTimestampMs > maxNewTs) maxNewTs = chat.lastMessageTimestampMs;
            collected = 1;
        }
    }

    if (maxNewTs > lastReadTs) {
        _lastReadTsByChat[chatJID] = @(maxNewTs);
    }
    if (sentIDs.count > 128) {
        [sentIDs removeAllObjects];
    }

    [self.store markChatRead:chatJID];

    if (senderOrder.count > 0) {
        for (NSString *senderKey in senderOrder) {
            NSArray<NSString *> *ids = idsBySender[senderKey];
            if (ids.count == 0) continue;
            NSString *effectiveSender = senderKey.length ? senderKey : nil;
            [self.protocolClient markChatRead:chatJID messageIDs:ids senderJID:effectiveSender];
        }
    } else if (hadUnread) {
        // Always fall back to appstate BuildMarkChatAsRead when unreadCount > 0 and no specific IDs remain.
        [self.protocolClient markChatRead:chatJID messageIDs:@[] senderJID:nil];
    }
}

- (void)togglePinActiveChat {
    if (self.store.activeChatJID.length) {
        [self togglePinChat:self.store.activeChatJID];
    }
}

- (void)toggleMuteActiveChat {
    if (self.store.activeChatJID.length) {
        [self toggleMuteChat:self.store.activeChatJID];
    }
}

- (void)toggleArchiveActiveChat {
    if (self.store.activeChatJID.length) {
        [self toggleArchiveChat:self.store.activeChatJID];
    }
}

- (void)togglePinChat:(NSString *)chatJID {
    WAChat *chat = [self.store chatWithJID:chatJID];
    if (!chat) return;
    BOOL next = !chat.pinned;
    [self.store setChat:chatJID pinned:next];
    [self.protocolClient pinChat:chatJID pinned:next];
}

- (void)toggleMuteChat:(NSString *)chatJID {
    WAChat *chat = [self.store chatWithJID:chatJID];
    if (!chat) return;
    BOOL next = !chat.muted;
    [self.store setChat:chatJID muted:next];
    [self.protocolClient muteChat:chatJID muted:next];
}

- (void)toggleArchiveChat:(NSString *)chatJID {
    WAChat *chat = [self.store chatWithJID:chatJID];
    if (!chat) return;
    BOOL next = !chat.archived;
    [self.store setChat:chatJID archived:next];
    [self.protocolClient archiveChat:chatJID archived:next];
}

- (void)toggleFavoriteChat:(NSString *)chatJID {
    WAChat *chat = [self.store chatWithJID:chatJID];
    if (!chat) return;
    BOOL next = !chat.favorite;
    [self.store setChat:chatJID favorite:next];
    if ([self.protocolClient respondsToSelector:@selector(favoriteChat:favorite:)]) {
        [self.protocolClient favoriteChat:chatJID favorite:next];
    }
}

#pragma mark - Media, Avatars, Pairing & Logout

- (void)requestDownloadMediaForMessage:(WAMessage *)message {
    if (!message.media) return;
    [self.protocolClient downloadMediaForMessage:message];
}

- (BOOL)canHandlePasteFromPasteboard:(NSPasteboard *)pasteboard {
    if (!pasteboard || self.inPairingMode || [self isAnyModalOverlayOpen]) return NO;
    if (!self.store.activeChatJID.length || !self.composerView || self.composerView.hidden) return NO;
    if (self.composerView.isRecordingVoiceNote) return NO;
    if (_window.isEditingText && !self.composerView.isFocused) return NO;
    return [self.composerView canHandleAttachmentPasteFromPasteboard:pasteboard];
}

- (BOOL)handlePasteFromPasteboard:(NSPasteboard *)pasteboard {
    if (![self canHandlePasteFromPasteboard:pasteboard]) return NO;
    return [self.composerView handlePasteFromPasteboard:pasteboard];
}

- (void)requestAvatarForJID:(NSString *)jid {
    if (!jid.length) return;
    if ([_requestedAvatarJIDs containsObject:jid]) return;
    if (_requestedAvatarJIDs.count >= kWAMaxRequestedAvatarJIDs) {
        [_requestedAvatarJIDs removeAllObjects];
    }
    [_requestedAvatarJIDs addObject:jid];
    [self.protocolClient fetchAvatarForJID:jid];
}

- (void)removeRequestedAvatarJID:(NSString *)jid {
    if (jid.length) {
        [_requestedAvatarJIDs removeObject:jid];
    }
}

- (void)clearRequestedAvatarCache {
    [_requestedAvatarJIDs removeAllObjects];
}

- (void)requestPairPhone:(NSString *)phone {
    if (!phone.length) return;
    [self.protocolClient requestPairPhone:phone];
}

- (void)retryConnection {
    [self.protocolClient reconnect];
}

- (void)performLocalLogoutCleanup {
    [self stopAudioIfLoaded];
    [self.composerView cancelVoiceNoteRecording];
    [_requestedAvatarJIDs removeAllObjects];
    [_requestedGroupInfoJIDs removeAllObjects];
    [_lastReadTsByChat removeAllObjects];
    [_sentReadIDsByChat removeAllObjects];
    [self dismissAllModalOverlays];
    [self.chatListView resetForLogout];
    [self.composerView clearInput];
    _composerChatJID = nil;
    [[MCImageCache sharedCache] evictAll];
    [[WATextMeasureEngine sharedEngine] invalidateCache];
    [self syncRailBadgesFromStore];
    [self syncPairingVisibility];
    [self syncHeaderFromStore];
}

- (void)performLogout {
    [self logoutAccount];
}

- (void)logoutAccount {
    [self.protocolClient logout];
    [self.store clearAllDataForLogout];
    [self performLocalLogoutCleanup];
}

#pragma mark - Stickers, URLs & Locations

- (NSArray<WAStickerItem *> *)stickersForPicker {
    return self.store.stickers ?: @[];
}

- (void)sendSticker:(WAStickerItem *)sticker replyTo:(nullable WAMessage *)replyTo {
    NSString *chatJID = self.store.activeChatJID;
    if (!sticker || !chatJID.length) return;
    if (!sticker.localPath.length && !sticker.directPath.length) return;

    NSString *reqID = [self nextReqID];
    int64_t nowMs = WAShellNowMs();
    NSString *replySender = nil;
    if (replyTo) {
        replySender = replyTo.fromMe ? @"You" : (replyTo.senderName ?: replyTo.senderJID);
    }

    WAMediaDescriptor *media = [[WAMediaDescriptor alloc] initWithMediaType:@"sticker"
                                                                   mimeType:sticker.mimeType.length ? sticker.mimeType : @"image/webp"
                                                                 directPath:sticker.directPath
                                                                mediaKeyB64:sticker.mediaKeyB64
                                                           fileEncSha256B64:sticker.fileEncSha256B64
                                                              fileSha256B64:sticker.fileSha256B64
                                                                 fileLength:sticker.fileLength
                                                                      width:sticker.width > 0 ? sticker.width : 512
                                                                     height:sticker.height > 0 ? sticker.height : 512
                                                                durationSec:0
                                                                   fileName:@"sticker.webp"
                                                                  localPath:sticker.localPath
                                                               waveformData:nil
                                                                 isAnimated:sticker.isAnimated
                                                                  thumbPath:nil];
    WAMessage *optimistic = [[WAMessage alloc] initWithMsgID:[@"local-" stringByAppendingString:reqID]
                                                     chatJID:chatJID
                                                   senderJID:self.store.selfJID ?: kWASelfPlaceholderJID
                                                  senderName:self.store.pushName ?: @"You"
                                                      fromMe:YES
                                                 timestampMs:nowMs
                                                        kind:WAMessageKindSticker
                                                      status:WAMessageStatusPending
                                                        text:nil
                                                     caption:nil
                                                   replyToID:replyTo.msgID
                                             replySenderName:replySender
                                                replyPreview:replyTo.displayPreviewText
                                                       media:media
                                                   reactions:nil
                                                      edited:NO
                                                     starred:NO
                                                   forwarded:NO
                                                pinnedInChat:NO
                                                  localReqID:reqID
                                                   extraJSON:nil
                                                   thumbPath:nil];
    [self.store touchStickerUsed:sticker.stickerID timestampMs:nowMs];
    [self.store insertOptimisticMessage:optimistic];
    if ([self.protocolClient respondsToSelector:@selector(sendSticker:toChat:replyTo:reqID:)]) {
        [self.protocolClient sendSticker:sticker toChat:chatJID replyTo:replyTo reqID:reqID];
    }
}

- (void)toggleFavoriteSticker:(WAStickerItem *)sticker {
    if (!sticker.stickerID.length) return;
    BOOL wasFav = [self.store isStickerFavoritedWithID:sticker.stickerID] ||
                  (sticker.fileSha256B64.length > 0 && [self.store isStickerFavoritedWithID:sticker.fileSha256B64]);
    BOOL nextFav = !wasFav;
    WAStickerItem *updated = [sticker stickerByUpdatingFavorite:nextFav];
    [self.store upsertStickers:@[ updated ]];
    if ([self.protocolClient respondsToSelector:@selector(favoriteSticker:favorite:reqID:)]) {
        [self.protocolClient favoriteSticker:updated favorite:nextFav reqID:[self nextReqID]];
    }
    if ([WAEmojiPickerPopover sharedPicker].isShown) {
        [[WAEmojiPickerPopover sharedPicker] updateStickers:self.store.stickers];
    }
}

- (void)toggleFavoriteStickerForMessage:(WAMessage *)message {
    WAStickerItem *st = WAStickerItemFromMessage(message);
    if (!st) return;
    [self toggleFavoriteSticker:st];
}

- (BOOL)isStickerMessageFavorited:(WAMessage *)message {
    WAStickerItem *st = WAStickerItemFromMessage(message);
    if (!st) return NO;
    return (st.stickerID.length > 0 && [self.store isStickerFavoritedWithID:st.stickerID]) ||
           (st.fileSha256B64.length > 0 && [self.store isStickerFavoritedWithID:st.fileSha256B64]);
}

- (void)requestDownloadSticker:(WAStickerItem *)sticker {
    if (!sticker.stickerID.length || !sticker.directPath.length) return;
    if ([self.protocolClient respondsToSelector:@selector(downloadSticker:)]) {
        [self.protocolClient downloadSticker:sticker];
    }
}

static BOOL WAIsWebPFileAtPath(NSString *filePath) {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:filePath];
    if (!fh) return NO;
    NSData *hdr = [fh readDataOfLength:12];
    [fh closeFile];
    if (hdr.length < 12) return NO;
    const uint8_t *b = (const uint8_t *)hdr.bytes;
    return b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F' &&
           b[8] == 'W' && b[9] == 'E' && b[10] == 'B' && b[11] == 'P';
}

static BOOL WARenderNormalizedStickerPNG(NSString *srcPath, NSString *dstPath) {
    NSURL *srcURL = [NSURL fileURLWithPath:srcPath];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)srcURL, NULL);
    if (!src) return NO;
    NSDictionary *thumbOpts = @{
        (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @512,
        (__bridge id)kCGImageSourceShouldCacheImmediately: @YES,
    };
    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)thumbOpts);
    if (!cgImg) {
        cgImg = CGImageSourceCreateImageAtIndex(src, 0, NULL);
    }
    CFRelease(src);
    if (!cgImg) return NO;

    size_t srcW = CGImageGetWidth(cgImg);
    size_t srcH = CGImageGetHeight(cgImg);
    if (srcW == 0 || srcH == 0) {
        CGImageRelease(cgImg);
        return NO;
    }

    const size_t canvas = 512;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, canvas, canvas, 8, canvas * 4, cs,
                                             kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        CGImageRelease(cgImg);
        return NO;
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextClearRect(ctx, CGRectMake(0, 0, canvas, canvas));

    CGFloat scale = MIN((CGFloat)canvas / (CGFloat)srcW, (CGFloat)canvas / (CGFloat)srcH);
    CGFloat drawW = floor((CGFloat)srcW * scale);
    CGFloat drawH = floor((CGFloat)srcH * scale);
    if (drawW < 1.0) drawW = 1.0;
    if (drawH < 1.0) drawH = 1.0;
    CGRect drawRect = CGRectMake(floor(((CGFloat)canvas - drawW) * 0.5),
                                 floor(((CGFloat)canvas - drawH) * 0.5),
                                 drawW, drawH);
    CGContextDrawImage(ctx, drawRect, cgImg);
    CGImageRelease(cgImg);

    CGImageRef outImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!outImg) return NO;

    NSURL *dstURL = [NSURL fileURLWithPath:dstPath];
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)dstURL, CFSTR("public.png"), 1, NULL);
    if (!dst) {
        CGImageRelease(outImg);
        return NO;
    }
    CGImageDestinationAddImage(dst, outImg, NULL);
    BOOL ok = CGImageDestinationFinalize(dst);
    CFRelease(dst);
    CGImageRelease(outImg);
    return ok;
}

- (void)createStickerFromFilePath:(NSString *)filePath replyTo:(nullable WAMessage *)replyTo {
    NSString *chatJID = self.store.activeChatJID;
    if (!filePath.length || !chatJID.length) return;
    if (![NSFileManager.defaultManager isReadableFileAtPath:filePath]) return;

    NSString *baseDir = self.composerView.recordingOutputDirectory.length
        ? [self.composerView.recordingOutputDirectory.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"created-stickers"]
        : [NSTemporaryDirectory() stringByAppendingPathComponent:@"wa-created-stickers"];
    [NSFileManager.defaultManager createDirectoryAtPath:baseDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *uuid = [NSUUID UUID].UUIDString;
    BOOL isWebP = WAIsWebPFileAtPath(filePath);
    NSString *outPath = [baseDir stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"sticker-%@.%@", uuid, isWebP ? @"webp" : @"png"]];
    BOOL isAnimated = NO;
    if (isWebP) {
        NSError *cpErr = nil;
        if (![NSFileManager.defaultManager copyItemAtPath:filePath toPath:outPath error:&cpErr]) return;
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:outPath], NULL);
        if (src) {
            isAnimated = (CGImageSourceGetCount(src) > 1);
            CFRelease(src);
        }
    } else {
        if (!WARenderNormalizedStickerPNG(filePath, outPath)) return;
    }

    uint64_t fileLen = WAFileSizeAtPath(outPath);
    WAStickerItem *item = [[WAStickerItem alloc] initWithStickerID:[@"local-" stringByAppendingString:uuid]
                                                        directPath:nil
                                                       mediaKeyB64:nil
                                                  fileEncSha256B64:nil
                                                     fileSha256B64:nil
                                                        fileLength:fileLen
                                                          mimeType:isWebP ? @"image/webp" : @"image/png"
                                                             width:512
                                                            height:512
                                                        isAnimated:isAnimated
                                                          favorite:NO
                                                         localPath:outPath
                                                        lastUsedMs:WAShellNowMs()];
    [self sendSticker:item replyTo:replyTo];
}

- (void)removeStickers:(NSArray<WAStickerItem *> *)stickers {
    if (!stickers.count) return;
    NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithCapacity:stickers.count];
    for (WAStickerItem *st in stickers) {
        if (st.stickerID.length) [ids addObject:st.stickerID];
    }
    if (!ids.count) return;
    [self.store removeStickersWithIDs:ids];

    for (WAStickerItem *st in stickers) {
        if (st.favorite && [self.protocolClient respondsToSelector:@selector(favoriteSticker:favorite:reqID:)]) {
            [self.protocolClient favoriteSticker:st favorite:NO reqID:[self nextReqID]];
        }
        if ([self.protocolClient respondsToSelector:@selector(removeRecentSticker:reqID:)]) {
            [self.protocolClient removeRecentSticker:st reqID:[self nextReqID]];
        }
    }
    if ([WAEmojiPickerPopover sharedPicker].isShown) {
        [[WAEmojiPickerPopover sharedPicker] updateStickers:self.store.stickers];
    }
}

- (void)syncStickersNow {
    if ([self.protocolClient respondsToSelector:@selector(syncStickers)]) {
        [self.protocolClient syncStickers];
    }
}

- (void)openURLString:(NSString *)urlString {
    if (!urlString.length) return;
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) return;
    [[NSWorkspace sharedWorkspace] openURL:url];
}

- (void)openLocationLatitude:(double)lat longitude:(double)lng label:(nullable NSString *)label {
    NSString *query = label.length
        ? [label stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet]
        : @"Location";
    NSString *urlStr = [NSString stringWithFormat:@"https://maps.apple.com/?ll=%.6f,%.6f&q=%@",
                        lat, lng, query ?: @"Location"];
    [self openURLString:urlStr];
}

@end
