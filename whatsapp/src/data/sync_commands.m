// Extended outbound WAProtocolClient NDJSON commands (PTT audio, edit, star, forward, favorite, group info, contacts, start chat).
#import "data/sync_internal.h"

static BOOL WAShouldIncludeSenderJID(WAMessage *message) {
    if (!message || message.fromMe) return NO;
    NSString *s = message.senderJID;
    if (!s.length || [s isEqualToString:kWASelfPlaceholderJID]) return NO;
    return YES;
}

static NSArray<NSNumber *> * _Nullable WAWaveformIntArrayFromData(NSData * _Nullable waveform) {
    if (!waveform.length) return nil;
    const uint8_t *bytes = (const uint8_t *)waveform.bytes;
    NSUInteger count = waveform.length;
    NSMutableArray<NSNumber *> *arr = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        [arr addObject:@(bytes[i])];
    }
    return arr;
}

@implementation WASyncBridge (Commands)

- (void)sendPTTAudioAtPath:(NSString *)filePath
               durationSec:(NSInteger)durationSec
                  waveform:(NSData *)waveform
                    toChat:(NSString *)chatJID
                     reqID:(NSString *)reqID {
    if (!chatJID.length || !filePath.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_media",
        @"req_id": reqID ?: @"",
        @"chat_jid": chatJID,
        @"file_path": filePath,
        @"file_name": filePath.lastPathComponent ?: @"voice.ogg",
        @"mime": @"audio/ogg; codecs=opus",
        @"ptt": @YES,
    }];
    if (durationSec > 0) {
        cmd[@"duration_sec"] = @(durationSec);
    }
    NSArray<NSNumber *> *waveArr = WAWaveformIntArrayFromData(waveform);
    if (waveArr.count) {
        cmd[@"waveform"] = waveArr;
    }
    [self sendCommand:cmd];
}

- (void)editMessage:(WAMessage *)message
            newText:(NSString *)newText
              reqID:(NSString *)reqID {
    if (!message.chatJID.length || !message.msgID.length || !newText.length) return;
    [self sendCommand:@{
        @"cmd": @"edit_message",
        @"req_id": reqID ?: @"",
        @"chat_jid": message.chatJID,
        @"msg_id": message.msgID,
        @"text": newText,
    }];
}

- (void)starMessage:(WAMessage *)message
            starred:(BOOL)starred
              reqID:(NSString *)reqID {
    if (!message.chatJID.length || !message.msgID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"star_message",
        @"req_id": reqID ?: @"",
        @"chat_jid": message.chatJID,
        @"msg_id": message.msgID,
        @"from_me": @(message.fromMe),
        @"starred": @(starred),
    }];
    if (WAShouldIncludeSenderJID(message)) {
        cmd[@"sender_jid"] = message.senderJID;
    }
    [self sendCommand:cmd];
}

- (void)forwardMessage:(WAMessage *)message
                toChat:(NSString *)targetChatJID
                 reqID:(NSString *)reqID {
    if (!message || !targetChatJID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"forward_message",
        @"req_id": reqID ?: @"",
        @"to_chat_jid": targetChatJID,
    }];
    if (message.chatJID.length) cmd[@"from_chat_jid"] = message.chatJID;
    if (message.caption.length) cmd[@"caption"] = message.caption;

    WAMediaDescriptor *med = message.media;
    if (med.localPath.length && [NSFileManager.defaultManager isReadableFileAtPath:med.localPath]) {
        cmd[@"file_path"] = med.localPath;
        if (med.fileName.length) {
            cmd[@"file_name"] = med.fileName;
        } else {
            cmd[@"file_name"] = med.localPath.lastPathComponent ?: @"";
        }
        if (med.mimeType.length) cmd[@"mime"] = med.mimeType;
        if (message.kind == WAMessageKindPTT || [med.mediaType isEqualToString:@"ptt"]) {
            cmd[@"ptt"] = @YES;
        }
        if (med.durationSec > 0) cmd[@"duration_sec"] = @(med.durationSec);
        NSArray<NSNumber *> *waveArr = WAWaveformIntArrayFromData(med.waveformData);
        if (waveArr.count) cmd[@"waveform"] = waveArr;
    } else if (med && (med.directPath.length || med.mediaKeyB64.length)) {
        NSMutableDictionary<NSString *, id> *mediaDict = [NSMutableDictionary dictionaryWithCapacity:13];
        mediaDict[@"media_type"] = med.mediaType.length ? med.mediaType : WAMessageKindToString(message.kind);
        if (med.mimeType.length) mediaDict[@"mime"] = med.mimeType;
        if (med.fileName.length) mediaDict[@"file_name"] = med.fileName;
        if (med.fileLength > 0) mediaDict[@"file_len"] = @(med.fileLength);
        if (med.width > 0) mediaDict[@"width"] = @(med.width);
        if (med.height > 0) mediaDict[@"height"] = @(med.height);
        if (med.durationSec > 0) mediaDict[@"duration_sec"] = @(med.durationSec);
        if (message.kind == WAMessageKindPTT || [med.mediaType isEqualToString:@"ptt"]) {
            mediaDict[@"ptt"] = @YES;
        }
        NSArray<NSNumber *> *waveArr = WAWaveformIntArrayFromData(med.waveformData);
        if (waveArr.count) mediaDict[@"waveform"] = waveArr;
        if (med.directPath.length) mediaDict[@"direct_path"] = med.directPath;
        if (med.mediaKeyB64.length) mediaDict[@"media_key_b64"] = med.mediaKeyB64;
        if (med.fileEncSha256B64.length) mediaDict[@"file_enc_sha256_b64"] = med.fileEncSha256B64;
        if (med.fileSha256B64.length) mediaDict[@"file_sha256_b64"] = med.fileSha256B64;
        cmd[@"media"] = mediaDict;
    } else if (message.text.length) {
        cmd[@"text"] = message.text;
    } else if (message.caption.length) {
        cmd[@"text"] = message.caption;
    } else {
        return;
    }
    [self sendCommand:cmd];
}

- (void)favoriteChat:(NSString *)chatJID favorite:(BOOL)favorite {
    if (!chatJID.length) return;
    [self sendCommand:@{
        @"cmd": @"favorite_chat",
        @"chat_jid": chatJID,
        @"favorite": @(favorite),
    }];
}

- (void)requestGroupInfoForJID:(NSString *)chatJID {
    if (!chatJID.length) return;
    [self sendCommand:@{
        @"cmd": @"get_group_info",
        @"chat_jid": chatJID,
    }];
}

- (void)requestContactsListWithReqID:(NSString *)reqID {
    [self sendCommand:@{
        @"cmd": @"list_contacts",
        @"req_id": reqID ?: @"",
    }];
}

- (void)startChatWithPhone:(NSString *)phone reqID:(NSString *)reqID {
    if (!phone.length) return;
    NSString *effectiveReqID = reqID ?: @"";
    if (effectiveReqID.length) {
        NSString *copyID = [effectiveReqID copy];
        dispatch_async(_ioQueue, ^{
            [self->_pendingStartChatReqIDs addObject:copyID];
        });
    }
    [self sendCommand:@{
        @"cmd": @"start_chat",
        @"req_id": effectiveReqID,
        @"phone": phone,
    }];
}

- (void)sendSticker:(WAStickerItem *)sticker
             toChat:(NSString *)chatJID
            replyTo:(WAMessage *)replyTo
              reqID:(NSString *)reqID {
    if (!sticker || !chatJID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_media",
        @"req_id": reqID ?: @"",
        @"chat_jid": chatJID,
        @"media_type": @"sticker",
        @"mime": sticker.mimeType.length ? sticker.mimeType : @"image/webp",
        @"is_sticker": @YES,
        @"is_animated": @(sticker.isAnimated),
    }];
    if (sticker.width > 0) cmd[@"width"] = @(sticker.width);
    if (sticker.height > 0) cmd[@"height"] = @(sticker.height);

    if (sticker.localPath.length && [NSFileManager.defaultManager isReadableFileAtPath:sticker.localPath]) {
        cmd[@"file_path"] = sticker.localPath;
        cmd[@"file_name"] = sticker.localPath.lastPathComponent ?: @"sticker.webp";
    } else if (sticker.directPath.length && sticker.mediaKeyB64.length) {
        NSMutableDictionary<NSString *, id> *mediaDict = [NSMutableDictionary dictionaryWithCapacity:10];
        mediaDict[@"media_type"] = @"sticker";
        mediaDict[@"mime"] = sticker.mimeType.length ? sticker.mimeType : @"image/webp";
        mediaDict[@"direct_path"] = sticker.directPath;
        mediaDict[@"media_key_b64"] = sticker.mediaKeyB64;
        if (sticker.fileEncSha256B64.length) mediaDict[@"file_enc_sha256_b64"] = sticker.fileEncSha256B64;
        if (sticker.fileSha256B64.length) mediaDict[@"file_sha256_b64"] = sticker.fileSha256B64;
        if (sticker.fileLength > 0) mediaDict[@"file_len"] = @(sticker.fileLength);
        if (sticker.width > 0) mediaDict[@"width"] = @(sticker.width);
        if (sticker.height > 0) mediaDict[@"height"] = @(sticker.height);
        mediaDict[@"is_animated"] = @(sticker.isAnimated);
        cmd[@"media"] = mediaDict;
    } else {
        return;
    }
    if (replyTo.msgID.length) {
        cmd[@"reply_to_id"] = replyTo.msgID;
        if (WAShouldIncludeSenderJID(replyTo)) {
            cmd[@"reply_sender_jid"] = replyTo.senderJID;
        }
        NSString *preview = replyTo.displayPreviewText;
        if (preview.length) cmd[@"reply_text"] = preview;
    }
    [self sendCommand:cmd];
}

- (void)favoriteSticker:(WAStickerItem *)sticker
               favorite:(BOOL)favorite
                  reqID:(NSString *)reqID {
    if (!sticker.stickerID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"favorite_sticker",
        @"req_id": reqID ?: @"",
        @"sticker_id": sticker.stickerID,
        @"favorite": @(favorite),
        @"mime": sticker.mimeType.length ? sticker.mimeType : @"image/webp",
        @"is_animated": @(sticker.isAnimated),
    }];
    if (sticker.directPath.length) cmd[@"direct_path"] = sticker.directPath;
    if (sticker.mediaKeyB64.length) cmd[@"media_key_b64"] = sticker.mediaKeyB64;
    if (sticker.fileEncSha256B64.length) cmd[@"file_enc_sha256_b64"] = sticker.fileEncSha256B64;
    if (sticker.fileSha256B64.length) cmd[@"file_sha256_b64"] = sticker.fileSha256B64;
    if (sticker.fileLength > 0) cmd[@"file_len"] = @(sticker.fileLength);
    if (sticker.width > 0) cmd[@"width"] = @(sticker.width);
    if (sticker.height > 0) cmd[@"height"] = @(sticker.height);
    [self sendCommand:cmd];
}

- (void)removeRecentSticker:(WAStickerItem *)sticker reqID:(NSString *)reqID {
    if (!sticker.stickerID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"remove_recent_sticker",
        @"req_id": reqID ?: @"",
        @"sticker_id": sticker.stickerID,
    }];
    if (sticker.fileSha256B64.length) cmd[@"file_sha256_b64"] = sticker.fileSha256B64;
    [self sendCommand:cmd];
}

- (void)downloadSticker:(WAStickerItem *)sticker {
    if (!sticker.stickerID.length || !sticker.directPath.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"download_media",
        @"chat_jid": @"__sticker__",
        @"msg_id": sticker.stickerID,
        @"media_type": @"sticker",
        @"direct_path": sticker.directPath,
        @"mime": sticker.mimeType.length ? sticker.mimeType : @"image/webp",
    }];
    if (sticker.mediaKeyB64.length) cmd[@"media_key_b64"] = sticker.mediaKeyB64;
    if (sticker.fileEncSha256B64.length) cmd[@"file_enc_sha256_b64"] = sticker.fileEncSha256B64;
    if (sticker.fileSha256B64.length) cmd[@"file_sha256_b64"] = sticker.fileSha256B64;
    if (sticker.fileLength > 0) cmd[@"file_len"] = @(sticker.fileLength);
    [self sendCommand:cmd];
}

- (void)syncStickers {
    [self sendCommand:@{
        @"cmd": @"sync_stickers",
        @"req_id": @"__sync_stickers_v2__",
    }];
}

@end
