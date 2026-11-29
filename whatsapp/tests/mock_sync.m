// Mock WhatsApp protocol client, shared synthetic fixture builders, and MCRunSelfTests wrapper.
#ifndef MC_RELEASE

#import "mock_sync.h"

#import "mc_test.h"

#include <math.h>
#include <stdint.h>
#include <string.h>
#include <time.h>

static int64_t WAMockNowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

static BOOL WAMockShouldIncludeSenderJID(WAMessage *message) {
    if (!message || message.fromMe) return NO;
    NSString *s = message.senderJID;
    if (!s.length || [s isEqualToString:kWASelfPlaceholderJID]) return NO;
    return YES;
}

#pragma mark - WAMockProtocolClient

@implementation WAMockProtocolClient {
    __weak WAStore *_store;
    NSMutableArray<NSDictionary<NSString *, id> *> *_commands;
    NSString *_startedDataDirectory;
}

@synthesize onAvatarFetchFailed = _onAvatarFetchFailed;
@synthesize onExternalLogout = _onExternalLogout;
@synthesize onStartChatResolved = _onStartChatResolved;
@synthesize store = _store;
@synthesize startedDataDirectory = _startedDataDirectory;

- (instancetype)initWithStore:(WAStore *)store {
    if (!(self = [super init])) return nil;
    _store = store;
    _commands = [NSMutableArray new];
    _autoAck = NO;
    return self;
}

- (pid_t)corePID {
    return 0;
}

- (NSArray<NSDictionary<NSString *, id> *> *)recordedCommands {
    return [_commands copy];
}

- (void)resetCommands {
    [_commands removeAllObjects];
}

- (void)resetRecordedCommands {
    [self resetCommands];
}

- (void)record:(NSDictionary<NSString *, id> *)cmd {
    [_commands addObject:cmd];
}

- (void)startWithDataDirectory:(NSString *)dataDir {
    _startedDataDirectory = [dataDir copy];
    [self record:@{ @"cmd": @"start", @"data_dir": dataDir ?: @"" }];
    [_store setConnectionState:WAConnectionConnected
                        qrCode:nil
                      pairCode:nil
                       selfJID:@"me@s.whatsapp.net"
                      pushName:@"Mock"
                 statusMessage:nil];
}

- (void)reconnect {
    [self record:@{ @"cmd": @"reconnect" }];
    [_store setConnectionState:WAConnectionConnecting
                        qrCode:nil
                      pairCode:nil
                       selfJID:nil
                      pushName:nil
                 statusMessage:@"Connecting to WhatsApp…"];
}

- (void)stop {
    [self record:@{ @"cmd": @"stop" }];
}

- (void)stopAndWaitWithTimeout:(NSTimeInterval)timeout {
    (void)timeout;
    [self record:@{ @"cmd": @"stop" }];
}

- (void)trimMemory {
    [self record:@{ @"cmd": @"trim" }];
}

- (void)requestPairPhone:(NSString *)phone {
    if (!phone.length) return;
    [self record:@{ @"cmd": @"pair_phone", @"phone": phone }];
    [_store setConnectionState:_store.connectionState
                        qrCode:_store.qrCode
                      pairCode:@"ABCD-1234"
                       selfJID:_store.selfJID
                      pushName:_store.pushName
                 statusMessage:nil];
}

- (void)sendText:(NSString *)text
          toChat:(NSString *)chatJID
         replyTo:(nullable WAMessage *)replyTo
           reqID:(NSString *)reqID {
    if (!chatJID.length || !text.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_text",
        @"req_id": reqID ?: @"",
        @"chat_jid": chatJID,
        @"text": text,
    }];
    if (replyTo) {
        if (replyTo.msgID.length) cmd[@"reply_to_id"] = replyTo.msgID;
        if (replyTo.senderJID.length && ![replyTo.senderJID isEqualToString:kWASelfPlaceholderJID]) {
            cmd[@"reply_sender_jid"] = replyTo.senderJID;
        }
        NSString *preview = replyTo.displayPreviewText;
        if (preview.length) cmd[@"reply_text"] = preview;
    }
    [self record:cmd];

    if (_autoAck && reqID.length) {
        [_store reconcileOptimisticRequestID:reqID
                             withServerMsgID:[@"srv-" stringByAppendingString:reqID]
                                 timestampMs:WAMockNowMs()
                                      status:WAMessageStatusDelivered];
    }
}

- (void)sendReaction:(NSString *)emoji
           toMessage:(WAMessage *)message
               reqID:(NSString *)reqID {
    if (!message.chatJID.length || !message.msgID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_reaction",
        @"req_id": reqID ?: @"",
        @"chat_jid": message.chatJID,
        @"target_id": message.msgID,
        @"emoji": emoji ?: @"",
    }];
    if (WAMockShouldIncludeSenderJID(message)) {
        cmd[@"sender_jid"] = message.senderJID;
    }
    [self record:cmd];
}

- (void)sendMediaAtPath:(NSString *)filePath
               mimeType:(NSString *)mime
                caption:(nullable NSString *)caption
                 toChat:(NSString *)chatJID
                  reqID:(NSString *)reqID {
    if (!chatJID.length || !filePath.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_media",
        @"req_id": reqID ?: @"",
        @"chat_jid": chatJID,
        @"file_path": filePath,
        @"mime": mime ?: @"application/octet-stream",
    }];
    if (caption.length) cmd[@"caption"] = caption;
    [self record:cmd];

    if (_autoAck && reqID.length) {
        [_store reconcileOptimisticRequestID:reqID
                             withServerMsgID:[@"srv-" stringByAppendingString:reqID]
                                 timestampMs:WAMockNowMs()
                                      status:WAMessageStatusDelivered];
    }
}

- (void)markChatRead:(NSString *)chatJID
          messageIDs:(NSArray<NSString *> *)msgIDs
           senderJID:(nullable NSString *)senderJID {
    if (!chatJID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"mark_read",
        @"chat_jid": chatJID,
        @"msg_ids": msgIDs ?: @[],
    }];
    if (senderJID.length && ![senderJID isEqualToString:kWASelfPlaceholderJID]) {
        cmd[@"sender_jid"] = senderJID;
    }
    [self record:cmd];
}

- (void)sendPresence:(NSString *)state forChat:(nullable NSString *)chatJID {
    if (!state.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"set_presence",
        @"state": state,
    }];
    if (chatJID.length) cmd[@"chat_jid"] = chatJID;
    [self record:cmd];
}

- (void)fetchAvatarForJID:(NSString *)jid {
    if (!jid.length) return;
    [self record:@{ @"cmd": @"fetch_avatar", @"jid": jid }];
}

- (void)downloadMediaForMessage:(WAMessage *)message {
    if (!message.chatJID.length || !message.msgID.length) return;
    [self record:@{
        @"cmd": @"download_media",
        @"chat_jid": message.chatJID,
        @"msg_id": message.msgID,
    }];
}

- (void)deleteMessage:(WAMessage *)message
          forEveryone:(BOOL)forEveryone
                reqID:(NSString *)reqID {
    if (!message.chatJID.length || !message.msgID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"delete_message",
        @"req_id": reqID ?: @"",
        @"chat_jid": message.chatJID,
        @"target_id": message.msgID,
        @"for_everyone": @(forEveryone),
        @"from_me": @(message.fromMe),
        @"ts_ms": @(message.timestampMs),
    }];
    if (WAMockShouldIncludeSenderJID(message)) {
        cmd[@"sender_jid"] = message.senderJID;
    }
    [self record:cmd];
}

- (void)pinChat:(NSString *)chatJID pinned:(BOOL)pinned {
    if (!chatJID.length) return;
    [self record:@{ @"cmd": @"pin_chat", @"chat_jid": chatJID, @"pinned": @(pinned) }];
}

- (void)muteChat:(NSString *)chatJID muted:(BOOL)muted {
    if (!chatJID.length) return;
    [self record:@{ @"cmd": @"mute_chat", @"chat_jid": chatJID, @"muted": @(muted) }];
}

- (void)archiveChat:(NSString *)chatJID archived:(BOOL)archived {
    if (!chatJID.length) return;
    [self record:@{ @"cmd": @"archive_chat", @"chat_jid": chatJID, @"archived": @(archived) }];
}

- (void)subscribePresenceForJID:(NSString *)jid {
    if (!jid.length) return;
    [self record:@{ @"cmd": @"subscribe_presence", @"chat_jid": jid }];
}

- (void)logout {
    [self record:@{ @"cmd": @"logout" }];
}

- (void)sendPTTAudioAtPath:(NSString *)filePath
               durationSec:(NSInteger)durationSec
                  waveform:(nullable NSData *)waveform
                    toChat:(NSString *)chatJID
                     reqID:(NSString *)reqID {
    if (!chatJID.length || !filePath.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_media",
        @"req_id": reqID ?: @"",
        @"chat_jid": chatJID,
        @"file_path": filePath,
        @"mime": @"audio/ogg; codecs=opus",
        @"ptt": @YES,
        @"duration_sec": @(durationSec),
    }];
    if (waveform.length) cmd[@"waveform_len"] = @(waveform.length);
    [self record:cmd];
    if (_autoAck && reqID.length) {
        [_store reconcileOptimisticRequestID:reqID
                             withServerMsgID:[@"srv-" stringByAppendingString:reqID]
                                 timestampMs:WAMockNowMs()
                                      status:WAMessageStatusDelivered];
    }
}

- (void)editMessage:(WAMessage *)message
            newText:(NSString *)newText
              reqID:(NSString *)reqID {
    if (!message.chatJID.length || !message.msgID.length) return;
    [self record:@{
        @"cmd": @"edit_message",
        @"req_id": reqID ?: @"",
        @"chat_jid": message.chatJID,
        @"msg_id": message.msgID,
        @"text": newText ?: @"",
    }];
}

- (void)starMessage:(WAMessage *)message
            starred:(BOOL)starred
              reqID:(NSString *)reqID {
    if (!message.chatJID.length || !message.msgID.length) return;
    [self record:@{
        @"cmd": @"star_message",
        @"req_id": reqID ?: @"",
        @"chat_jid": message.chatJID,
        @"msg_id": message.msgID,
        @"starred": @(starred),
    }];
}

- (void)forwardMessage:(WAMessage *)message
                toChat:(NSString *)targetChatJID
                 reqID:(NSString *)reqID {
    if (!message || !targetChatJID.length) return;
    [self record:@{
        @"cmd": @"forward_message",
        @"req_id": reqID ?: @"",
        @"to_chat_jid": targetChatJID,
        @"msg_id": message.msgID ?: @"",
        @"text": message.text ?: @"",
    }];
}

- (void)favoriteChat:(NSString *)chatJID favorite:(BOOL)favorite {
    if (!chatJID.length) return;
    [self record:@{ @"cmd": @"favorite_chat", @"chat_jid": chatJID, @"favorite": @(favorite) }];
}

- (void)requestGroupInfoForJID:(NSString *)chatJID {
    if (!chatJID.length) return;
    [self record:@{ @"cmd": @"get_group_info", @"chat_jid": chatJID }];
}

- (void)requestContactsListWithReqID:(NSString *)reqID {
    [self record:@{ @"cmd": @"list_contacts", @"req_id": reqID ?: @"" }];
}

- (void)startChatWithPhone:(NSString *)phone reqID:(NSString *)reqID {
    if (!phone.length) return;
    [self record:@{ @"cmd": @"start_chat", @"req_id": reqID ?: @"", @"phone": phone }];
    NSString *digits = [[phone componentsSeparatedByCharactersInSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet]
                        componentsJoinedByString:@""];
    if (digits.length > 0) {
        NSString *jid = [digits stringByAppendingString:@"@s.whatsapp.net"];
        if (![_store chatWithJID:jid]) {
            WAChat *created = WATestMakeChat(jid, phone, NO, WAMockNowMs(), 0, NO, NO, NO, nil);
            [_store upsertChats:@[ created ]];
        }
        if (self.onStartChatResolved) {
            self.onStartChatResolved(reqID ?: @"", jid, nil);
        }
    }
}

- (void)sendSticker:(WAStickerItem *)sticker
             toChat:(NSString *)chatJID
            replyTo:(nullable WAMessage *)replyTo
              reqID:(NSString *)reqID {
    if (!sticker || !chatJID.length) return;
    NSMutableDictionary<NSString *, id> *cmd = [NSMutableDictionary dictionaryWithDictionary:@{
        @"cmd": @"send_media",
        @"req_id": reqID ?: @"",
        @"chat_jid": chatJID,
        @"media_type": @"sticker",
        @"is_sticker": @YES,
        @"sticker_id": sticker.stickerID ?: @"",
    }];
    if (sticker.localPath.length) cmd[@"file_path"] = sticker.localPath;
    if (replyTo.msgID.length) cmd[@"reply_to_id"] = replyTo.msgID;
    [self record:cmd];
    if (_autoAck && reqID.length) {
        [_store reconcileOptimisticRequestID:reqID
                             withServerMsgID:[@"srv-" stringByAppendingString:reqID]
                                 timestampMs:WAMockNowMs()
                                      status:WAMessageStatusDelivered];
    }
}

- (void)favoriteSticker:(WAStickerItem *)sticker
               favorite:(BOOL)favorite
                  reqID:(NSString *)reqID {
    if (!sticker.stickerID.length) return;
    [self record:@{
        @"cmd": @"favorite_sticker",
        @"req_id": reqID ?: @"",
        @"sticker_id": sticker.stickerID,
        @"favorite": @(favorite),
    }];
}

- (void)removeRecentSticker:(WAStickerItem *)sticker reqID:(NSString *)reqID {
    if (!sticker.stickerID.length) return;
    [self record:@{
        @"cmd": @"remove_recent_sticker",
        @"req_id": reqID ?: @"",
        @"sticker_id": sticker.stickerID,
    }];
}

- (void)downloadSticker:(WAStickerItem *)sticker {
    if (!sticker.stickerID.length) return;
    [self record:@{
        @"cmd": @"download_media",
        @"chat_jid": @"__sticker__",
        @"msg_id": sticker.stickerID,
        @"media_type": @"sticker",
    }];
}

- (void)syncStickers {
    [self record:@{ @"cmd": @"sync_stickers" }];
}

- (void)simulateConnectionState:(WAConnectionState)state
                         qrCode:(nullable NSString *)qrCode
                        selfJID:(nullable NSString *)selfJID
                       pushName:(nullable NSString *)pushName {
    [_store setConnectionState:state
                        qrCode:qrCode
                      pairCode:(state == WAConnectionQR ? _store.pairCode : nil)
                       selfJID:selfJID
                      pushName:pushName
                 statusMessage:nil];
}

- (void)simulateIncomingMessage:(WAMessage *)message {
    if (!message) return;
    [_store upsertMessages:@[ message ] isHistorySync:NO];
}

- (void)simulatePresence:(nullable NSString *)presence forChatJID:(NSString *)chatJID {
    if (!chatJID.length) return;
    [_store setPresence:presence forChatJID:chatJID];
}

@end

#pragma mark - Shared Test Fixtures

static void WAWriteU16LE(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
}

static void WAWriteU32LE(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static void WAWriteI64LE(uint8_t *p, int64_t v) {
    uint64_t u = (uint64_t)v;
    for (int i = 0; i < 8; i++) {
        p[i] = (uint8_t)((u >> (i * 8)) & 0xFFu);
    }
}

BOOL WATestWriteSampleWAV(NSString *path, double durationSec, double freqHz, uint32_t sampleRate) {
    if (!path.length || durationSec <= 0.0 || sampleRate == 0) return NO;
    uint32_t numSamples = (uint32_t)(durationSec * (double)sampleRate);
    uint32_t dataBytes = numSamples * 2u;
    uint32_t totalBytes = 44u + dataBytes;

    NSMutableData *buf = [NSMutableData dataWithLength:totalBytes];
    uint8_t *p = (uint8_t *)buf.mutableBytes;
    memcpy(p + 0, "RIFF", 4);
    WAWriteU32LE(p + 4, totalBytes - 8u);
    memcpy(p + 8, "WAVE", 4);
    memcpy(p + 12, "fmt ", 4);
    WAWriteU32LE(p + 16, 16u);
    WAWriteU16LE(p + 20, 1u); // PCM
    WAWriteU16LE(p + 22, 1u); // mono
    WAWriteU32LE(p + 24, sampleRate);
    WAWriteU32LE(p + 28, sampleRate * 2u);
    WAWriteU16LE(p + 32, 2u);
    WAWriteU16LE(p + 34, 16u);
    memcpy(p + 36, "data", 4);
    WAWriteU32LE(p + 40, dataBytes);

    uint8_t *samples = p + 44;
    for (uint32_t i = 0; i < numSamples; i++) {
        double t = (double)i / (double)sampleRate;
        double env = 0.25 + 0.75 * fabs(sin(M_PI * (double)i / (double)numSamples));
        double val = env * sin(2.0 * M_PI * freqHz * t);
        int16_t s = (int16_t)(val * 28000.0);
        WAWriteU16LE(samples + i * 2u, (uint16_t)s);
    }

    return [buf writeToFile:path atomically:YES];
}

BOOL WATestWriteSampleOggOpus(NSString *path, NSUInteger frameCount) {
    if (!path.length || frameCount == 0) return NO;
    NSMutableData *ogg = [NSMutableData data];
    __block uint32_t pageSeq = 0;

    void (^appendPage)(uint8_t, int64_t, const uint8_t *, uint8_t) =
        ^(uint8_t flags, int64_t granule48k, const uint8_t *payload, uint8_t payloadLen) {
            uint8_t hdr[27];
            memset(hdr, 0, sizeof(hdr));
            memcpy(hdr, "OggS", 4);
            hdr[4] = 0;
            hdr[5] = flags;
            WAWriteI64LE(hdr + 6, granule48k);
            WAWriteU32LE(hdr + 14, 0x12345678u);
            WAWriteU32LE(hdr + 18, pageSeq++);
            hdr[26] = 1;
            [ogg appendBytes:hdr length:sizeof(hdr)];
            [ogg appendBytes:&payloadLen length:1];
            [ogg appendBytes:payload length:payloadLen];
        };

    // RFC 7845 OpusHead (19 bytes, mono, 48kHz original rate, pre-skip 0) + OpusTags (16 bytes).
    const uint8_t opusHead[19] = { 'O','p','u','s','H','e','a','d', 1, 1, 0,0, 0x80,0xBB,0,0, 0,0, 0 };
    const uint8_t opusTags[16] = { 'O','p','u','s','T','a','g','s', 0,0,0,0, 0,0,0,0 };
    // Valid RFC 6716 20ms mono Opus packet (960 samples @ 48 kHz, 480 samples @ 24 kHz).
    const uint8_t opusFrame[3] = { 0xF8, 0xFF, 0xFE };

    appendPage(0x02, 0, opusHead, (uint8_t)sizeof(opusHead));
    appendPage(0x00, 0, opusTags, (uint8_t)sizeof(opusTags));
    for (NSUInteger f = 0; f < frameCount; f++) {
        uint8_t flags = (f + 1 == frameCount) ? 0x04 : 0x00;
        int64_t granule48k = (int64_t)(f + 1) * 960LL;
        appendPage(flags, granule48k, opusFrame, (uint8_t)sizeof(opusFrame));
    }
    return [ogg writeToFile:path atomically:YES];
}

WAChat *WATestMakeChat(NSString *jid,
                       NSString *name,
                       BOOL isGroup,
                       int64_t lastTsMs,
                       NSInteger unreadCount,
                       BOOL pinned,
                       BOOL muted,
                       BOOL archived,
                       NSString * _Nullable avatarPath) {
    return [[WAChat alloc] initWithJID:jid
                                  name:name
                           phoneNumber:isGroup ? nil : WAFormatPhoneFromJID(jid)
                               isGroup:isGroup
                            avatarPath:avatarPath
                         lastMessageID:nil
                    lastMessagePreview:@"Latest preview"
                lastMessageTimestampMs:lastTsMs
                     lastMessageFromMe:NO
                     lastMessageStatus:WAMessageStatusDelivered
                           unreadCount:unreadCount
                                pinned:pinned
                                 muted:muted
                              archived:archived
                             draftText:nil
                          presenceText:nil];
}

WAMessage *WATestMakeMessage(NSString *msgID,
                             NSString *chatJID,
                             BOOL fromMe,
                             int64_t tsMs,
                             NSString *text,
                             WAMessageStatus status) {
    return [[WAMessage alloc] initWithMsgID:msgID
                                    chatJID:chatJID
                                  senderJID:fromMe ? @"me@s.whatsapp.net" : chatJID
                                 senderName:fromMe ? @"Me" : @"Alice"
                                     fromMe:fromMe
                                timestampMs:tsMs
                                       kind:WAMessageKindText
                                     status:status
                                       text:text
                                    caption:nil
                                  replyToID:nil
                            replySenderName:nil
                               replyPreview:nil
                                      media:nil
                                  reactions:nil
                                     edited:NO
                                 localReqID:nil];
}

#pragma mark - WARunSelfTests Entry Point

static void WATestAfterEachFlush(void) {
    WAFlushStoreChanges();
}

int WARunSelfTests(NSString * _Nullable rootDir, NSArray<NSString *> * _Nullable filters) {
    const MCTestHooks hooks = {
        .beforeAll = NULL,
        .beforeEach = NULL,
        .afterEach = WATestAfterEachFlush,
        .afterAll = NULL,
    };
    return MCRunSelfTests(rootDir, filters, &hooks);
}

#endif
