// End-to-end tests for WhatsApp full-parity features: v4 extras, Ogg/Opus voice recording,
// navigation rail, favorites/archived, group grouping, edit/star/pin/forward, paste, search, inspector, lightbox, and sheets.
#ifndef MC_RELEASE

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>

#import "data/db.h"
#import "data/model.h"
#import "data/store.h"
#import "data/sync.h"
#import "mc_image.h"
#import "mc_test.h"
#import "media/audio_decode.h"
#import "media/audio_ptt.h"
#import "media/audio_record.h"
#import "mock_sync.h"
#import "ui/emoji_picker.h"
#import "ui/shell.h"
#import "ui/text.h"
#import "ui/theme.h"

static BOOL WATestWriteTinyPNG(NSString *path, int width, int height) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)width, (size_t)height, 8, (size_t)width * 4,
                                             cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NO;
    CGContextSetRGBFillColor(ctx, 0.15, 0.82, 0.40, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, width, height));
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!img) return NO;
    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],
                                                                CFSTR("public.png"), 1, NULL);
    if (!dst) {
        CGImageRelease(img);
        return NO;
    }
    CGImageDestinationAddImage(dst, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dst);
    CFRelease(dst);
    CGImageRelease(img);
    return ok;
}

#pragma mark - 1. Voice-Note Recorder Round-Trip (Ogg/Opus + Waveform)

MC_TEST(Foundation_AudioRecorderDryRunOggOpusRoundTrip) {
    NSURL *dir = MCTestMakeTempDir(@"audio-record");
    NSString *outPath = [dir URLByAppendingPathComponent:@"voice_note.ogg"].path;

    WAAudioRecorder *rec = [WAAudioRecorder new];
    rec.dryRunMode = YES;
    __block NSUInteger updateCallbacks = 0;
    rec.onUpdate = ^(WAAudioRecorderState state, double dur, float level, NSArray<NSNumber *> *bars) {
        (void)state; (void)dur; (void)level; (void)bars;
        updateCallbacks++;
    };

    NSError *err = nil;
    MCExpect([rec startRecordingToPath:outPath error:&err] && err == nil,
             @"Failed to start dryRun voice recording: %@", err);
    MCExpectEqualInt(rec.state, WAAudioRecorderStateRecording);

    MCTestPumpRunLoop(0.28);
    [rec pauseRecording];
    MCExpectEqualInt(rec.state, WAAudioRecorderStatePaused);
    MCExpect([rec resumeRecording:&err] && err == nil, @"Resume failed: %@", err);
    MCTestPumpRunLoop(0.18);

    __block BOOL finished = NO;
    __block WAAudioRecordingResult *result = nil;
    __block NSError *finishErr = nil;
    [rec finishRecordingWithCompletion:^(WAAudioRecordingResult * _Nullable r, NSError * _Nullable e) {
        result = r;
        finishErr = e;
        finished = YES;
    }];
    for (int i = 0; i < 150 && !finished; i++) {
        MCTestPumpRunLoop(0.02);
    }
    MCExpect(finished, @"Finish recording timed out");
    MCExpect(result != nil && finishErr == nil, @"Finish recording failed: %@", finishErr);
    MCExpectEqualStr(result.filePath, outPath);
    MCExpect(result.durationSec >= 0.20, @"Expected duration >= 0.20s, got %.3f", result.durationSec);
    MCExpectEqualInt(result.waveform.length, 64);
    MCExpect(updateCallbacks > 0, @"Expected live meter update callbacks");
    MCExpectEqualInt(rec.state, WAAudioRecorderStateIdle);

    // Round-trip validate & decode with WAStreamOpen / WAStreamReadChunk.
    MCExpect(WAValidateAudioFileHeader(outPath), @"Recorded Ogg/Opus header failed validation");
    WAPTTStreamReader reader;
    MCExpect(WAStreamOpen(&reader, outPath, YES), @"Failed to open recorded Ogg/Opus file for decode");
    MCExpectEqualInt(reader.format, WAPTTFormatOggOpus);
    float pcm[1024];
    size_t decoded = WAStreamReadChunk(&reader, pcm, 1024);
    MCExpect(decoded > 0, @"Expected decoded PCM frames from recorded Ogg/Opus");
    WAStreamClose(&reader);

    MCTestRemoveTempDir(dir);
}

#pragma mark - 2. Schema v4 Extras, In-Chat Search & Sync Ingest Events

MC_TEST(Foundation_ParityV4StoreAndSyncIngest) {
    NSURL *dir = MCTestMakeTempDir(@"parity-v4");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"v4.sqlite"];
    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:store];

    int64_t now = 1760000000000LL;
    WAChat *dm = WATestMakeChat(@"15551110001@s.whatsapp.net", @"Carla", NO, now - 1000, 1, NO, NO, NO, @"/tmp/carla.jpg");
    WAChat *archived = WATestMakeChat(@"15551110002@s.whatsapp.net", @"Old Thread", NO, now - 5000, 0, NO, NO, YES, nil);
    WAChat *grp = [[WAChat alloc] initWithJID:@"120363000011@g.us"
                                         name:@"Eng Team"
                                  phoneNumber:nil
                                      isGroup:YES
                                   avatarPath:nil
                                lastMessageID:@"g1"
                           lastMessagePreview:@"Deploy done"
                       lastMessageTimestampMs:now
                            lastMessageFromMe:NO
                            lastMessageStatus:WAMessageStatusDelivered
                        lastMessageSenderName:@"Lucas"
                              lastMessageKind:WAMessageKindText
                                  unreadCount:2
                                       pinned:NO
                                        muted:NO
                                     archived:NO
                                     favorite:YES
                                    draftText:nil
                                 presenceText:nil
                                        topic:@"Ship native"
                                 participants:@[
                                     [[WAGroupParticipant alloc] initWithJID:@"15551110001@s.whatsapp.net" name:@"Carla" phone:@"15551110001" isAdmin:YES],
                                     [[WAGroupParticipant alloc] initWithJID:@"15551110003@s.whatsapp.net" name:@"Lucas" phone:@"15551110003" isAdmin:NO],
                                 ]
                              linkedParentJID:@"120363999999@g.us"
                                  isCommunity:NO];
    [store upsertChats:@[ dm, archived, grp ]];
    WAFlushStoreChanges();

    MCExpectEqualInt(store.archivedChatCount, 1);
    MCExpectEqualInt(store.unreadChatCount, 2);
    MCExpectEqualInt([store filteredChatsForFilter:WAChatFilterFavorites query:nil].count, 1);
    MCExpectEqualInt([store loadCommunityGroups].count, 1);
    MCExpectEqualStr([store avatarPathForJID:dm.jid], @"/tmp/carla.jpg");
    MCExpect([grp.participantSummaryText containsString:@"Carla"] && [grp.participantSummaryText containsString:@"Lucas"],
             @"Expected participant summary text, got: %@", grp.participantSummaryText);

    // Messages with star, pin, edit, and in-chat search scoping.
    WAMessage *m1 = WATestMakeMessage(@"gm-1", grp.jid, YES, now - 2000, @"Alpha launch checklist", WAMessageStatusRead);
    WAMessage *m2 = WATestMakeMessage(@"dm-1", dm.jid, NO, now - 1500, @"Alpha unrelated DM", WAMessageStatusRead);
    [store upsertMessages:@[ m1, m2 ] isHistorySync:NO];
    [store setMessageStarred:YES forChat:grp.jid msgID:@"gm-1"];
    [store setMessagePinned:YES forChat:grp.jid msgID:@"gm-1"];
    [store applyEditText:@"Alpha launch checklist updated" forChat:grp.jid msgID:@"gm-1"];
    WAFlushStoreChanges();

    NSArray<WAMessage *> *starred = [store loadStarredMessagesLimit:20];
    MCExpectEqualInt(starred.count, 1);
    MCExpect(starred[0].starred && starred[0].pinnedInChat && starred[0].edited, @"Expected starred+pinned+edited flags");
    MCExpectEqualStr(starred[0].text, @"Alpha launch checklist updated");

    NSArray<WASearchHit *> *inChatHits = [store searchMessagesInChat:grp.jid query:@"Alpha" limit:10];
    MCExpectEqualInt(inChatHits.count, 1);
    MCExpectEqualStr(inChatHits[0].chatJID, grp.jid);

    // Sync ingest for contacts_list, call_log, and status_update.
    [bridge ingestNDJSONLine:@"{\"evt\":\"contacts_list\",\"contacts\":[{\"jid\":\"15552220001@s.whatsapp.net\",\"name\":\"Diana\",\"phone\":\"+1 555 222 0001\"}]}"];
    [bridge ingestNDJSONLine:@"{\"evt\":\"call_log\",\"call_id\":\"c1\",\"caller_jid\":\"15551110001@s.whatsapp.net\",\"caller_name\":\"Carla\",\"is_video\":true,\"is_group\":false,\"ts_ms\":1760000010000}"];
    [bridge ingestNDJSONLine:@"{\"evt\":\"status_update\",\"status_id\":\"st1\",\"sender_jid\":\"15551110001@s.whatsapp.net\",\"sender_name\":\"Carla\",\"text\":\"Coffee time\",\"ts_ms\":1760000020000}"];
    MCTestPumpRunLoop(0.08);
    WAFlushStoreChanges();

    MCExpectEqualInt(store.contacts.count, 1);
    MCExpectEqualInt(store.callRecords.count, 1);
    MCExpectEqualInt(store.statusUpdates.count, 1);
    MCExpect(!store.statusUpdates[0].viewed, @"Status should start unviewed");
    [store markStatusViewed:@"st1"];
    WAFlushStoreChanges();
    MCExpect(store.statusUpdates[0].viewed, @"Status should be marked viewed");

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 3. Full UI Parity: Rail, Search, Inspector, Lightbox, Sheets, Edit, Paste & PTT

MC_TEST(UIRender_FullParityRailInspectorSearchLightboxSheetsAndPaste) {
    NSURL *dir = MCTestMakeTempDir(@"ui-parity");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"parity.sqlite"];
    NSString *imgPath = [dir URLByAppendingPathComponent:@"photo.png"].path;
    MCExpect(WATestWriteTinyPNG(imgPath, 64, 48), @"Failed to write sample PNG");

    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    int64_t now = 1760000000000LL;

    WAChat *grp = [[WAChat alloc] initWithJID:@"120363000055@g.us"
                                         name:@"Founders"
                                  phoneNumber:nil
                                      isGroup:YES
                                   avatarPath:nil
                                lastMessageID:@"p-2"
                           lastMessagePreview:@"Photo update"
                       lastMessageTimestampMs:now
                            lastMessageFromMe:NO
                            lastMessageStatus:WAMessageStatusDelivered
                        lastMessageSenderName:@"Bia"
                              lastMessageKind:WAMessageKindImage
                                  unreadCount:1
                                       pinned:NO
                                        muted:NO
                                     archived:NO
                                     favorite:NO
                                    draftText:nil
                                 presenceText:nil
                                        topic:@"Product parity"
                                 participants:@[
                                     [[WAGroupParticipant alloc] initWithJID:@"15553330001@s.whatsapp.net" name:@"Bia" phone:@"15553330001" isAdmin:YES],
                                     [[WAGroupParticipant alloc] initWithJID:@"15553330002@s.whatsapp.net" name:@"Rafa" phone:@"15553330002" isAdmin:NO],
                                 ]
                              linkedParentJID:nil
                                  isCommunity:NO];
    WAChat *dm = WATestMakeChat(@"15553330001@s.whatsapp.net", @"Bia", NO, now - 1000, 0, NO, NO, NO, nil);
    WAChat *arch = WATestMakeChat(@"15553330009@s.whatsapp.net", @"Archive Chat", NO, now - 9000, 0, NO, NO, YES, nil);
    [db upsertChats:@[ grp, dm, arch ]];

    WAMediaDescriptor *photoMedia = [[WAMediaDescriptor alloc] initWithMediaType:@"image"
                                                                        mimeType:@"image/png"
                                                                      directPath:nil
                                                                     mediaKeyB64:nil
                                                                fileEncSha256B64:nil
                                                                   fileSha256B64:nil
                                                                      fileLength:1234
                                                                           width:64
                                                                          height:48
                                                                     durationSec:0
                                                                        fileName:@"photo.png"
                                                                       localPath:imgPath
                                                                    waveformData:nil];
    WAMessage *m1 = [[WAMessage alloc] initWithMsgID:@"p-1" chatJID:grp.jid senderJID:dm.jid senderName:@"Bia"
                                              fromMe:NO timestampMs:now - 3000 kind:WAMessageKindText
                                              status:WAMessageStatusRead text:@"First grouped line" caption:nil
                                           replyToID:nil replySenderName:nil replyPreview:nil media:nil reactions:@[]
                                              edited:NO starred:YES forwarded:YES pinnedInChat:NO localReqID:nil];
    WAMessage *m2 = [[WAMessage alloc] initWithMsgID:@"p-2" chatJID:grp.jid senderJID:dm.jid senderName:@"Bia"
                                              fromMe:NO timestampMs:now - 2000 kind:WAMessageKindImage
                                              status:WAMessageStatusRead text:nil caption:@"Photo update"
                                           replyToID:nil replySenderName:nil replyPreview:nil media:photoMedia reactions:@[]
                                              edited:NO starred:NO forwarded:NO pinnedInChat:NO localReqID:nil];
    WAMessage *m3 = WATestMakeMessage(@"p-3", grp.jid, YES, now - 1000, @"Original outgoing text", WAMessageStatusRead);
    [db upsertMessages:@[ m1, m2, m3 ] isHistorySync:YES];
    [db setKV:grp.jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    [store upsertCallRecord:[[WACallRecord alloc] initWithCallID:@"call-1" callerJID:dm.jid callerName:@"Bia" isVideo:NO isGroup:NO timestampMs:now]];
    [store upsertStatusUpdate:[[WAStatusUpdate alloc] initWithStatusID:@"stat-1" senderJID:dm.jid senderName:@"Bia" text:@"Live update" timestampMs:now viewed:NO]];
    [store setContacts:@[ [[WAContactItem alloc] initWithJID:dm.jid name:@"Bia" phone:@"+1 555 333 0001"] ]];

    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    mock.autoAck = YES;
    [mock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Me"];
    WAFlushStoreChanges();

    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1280.0, 760.0) display:YES];
    [shell.window.contentView layoutSubtreeIfNeeded];

    // 1. Rail geometry, badges & tab switching.
    MCExpect(shell.railView != nil && !shell.railView.hidden, @"Navigation rail must be mounted and visible");
    MCExpect(fabs(NSWidth(shell.railView.frame) - WAThemeMetrics()->railWidth) < 0.5, @"Rail width mismatch");
    // Archived chat has 0 unread messages: banner is shown, but unread badge must be 0 (not total archived count).
    MCExpectEqualInt(store.archivedChatCount, 1);
    MCExpectEqualInt(store.archivedUnreadChatCount, 0);
    MCExpectEqualInt(shell.railView.archivedUnreadCount, 0);

    // Giving an archived chat unread messages should surface the true unread count (1).
    WAChat *archUnread = WATestMakeChat(arch.jid, arch.name, NO, now - 8000, 2, NO, NO, YES, nil);
    [store upsertChats:@[ archUnread ]];
    WAFlushStoreChanges();
    MCExpectEqualInt(store.archivedUnreadChatCount, 1);
    MCExpectEqualInt(shell.railView.archivedUnreadCount, 1);
    [store markChatRead:arch.jid];
    WAFlushStoreChanges();
    MCExpectEqualInt(store.archivedUnreadChatCount, 0);
    MCExpectEqualInt(shell.railView.archivedUnreadCount, 0);

    [shell selectRailTab:WARailTabCalls];
    MCExpect(shell.railListView != nil && !shell.railListView.hidden && shell.railListView.itemCount == 1,
             @"Calls rail tab should display 1 call record");
    [shell selectRailTab:WARailTabMedia];
    MCExpect(shell.railListView.itemCount == 1, @"Media rail tab should display 1 media item");
    [shell selectRailTab:WARailTabStarred];
    MCExpect(shell.railListView.itemCount == 1, @"Starred rail tab should display 1 starred message");
    [shell selectRailTab:WARailTabArchived];
    MCExpect(shell.chatListView.archivedMode && shell.chatListView.displayedChats.count == 1,
             @"Archived tab should switch chat list into archived mode");
    [shell selectRailTab:WARailTabChats];
    MCExpect(!shell.chatListView.archivedMode && shell.railListView.hidden, @"Chats tab should restore chat list");

    // 2. Favorite toggle + Favorites filter.
    [mock resetCommands];
    [shell toggleFavoriteChat:grp.jid];
    WAFlushStoreChanges();
    MCExpect([store chatWithJID:grp.jid].favorite, @"Group should be marked favorite");
    [shell.chatListView setFilter:WAChatFilterFavorites];
    MCExpectEqualInt(shell.chatListView.displayedChats.count, 1);
    [shell.chatListView setFilter:WAChatFilterAll];

    // 3. Edit message via composer + Star & Pin actions.
    [mock resetCommands];
    [shell beginEditMessage:m3];
    MCExpect(shell.composerView.editingTarget != nil, @"Composer must enter edit mode");
    MCExpectEqualStr(shell.composerView.text, @"Original outgoing text");
    shell.composerView.text = @"Edited outgoing text";
    MCExpect([shell.composerView sendCurrentMessage], @"Submitting edit should succeed");
    WAFlushStoreChanges();
    MCExpect(shell.composerView.editingTarget == nil, @"Edit target should clear after submit");
    BOOL sawEditCmd = NO;
    for (NSDictionary *c in mock.recordedCommands) {
        if ([c[@"cmd"] isEqualToString:@"edit_message"] && [c[@"text"] isEqualToString:@"Edited outgoing text"]) sawEditCmd = YES;
    }
    MCExpect(sawEditCmd, @"Expected edit_message command");

    [shell toggleStarMessage:m3];
    [shell togglePinMessage:m3];
    WAFlushStoreChanges();
    MCExpectEqualInt([store loadStarredMessagesForChat:grp.jid limit:10].count, 2);

    // 4. Forward overlay -> forward_message + optimistic forwarded message in target chat.
    [mock resetCommands];
    [shell openForwardSheetForMessage:m1];
    MCExpect(shell.forwardOverlay != nil && shell.forwardOverlay.visible, @"Forward overlay should open");
    [shell forwardMessage:m1 toChatJID:dm.jid];
    [shell.forwardOverlay dismiss];
    WAFlushStoreChanges();
    BOOL sawForwardCmd = NO;
    for (NSDictionary *c in mock.recordedCommands) {
        if ([c[@"cmd"] isEqualToString:@"forward_message"] && [c[@"to_chat_jid"] isEqualToString:dm.jid]) sawForwardCmd = YES;
    }
    MCExpect(sawForwardCmd, @"Expected forward_message command");

    // 5. In-chat search bar (Shift+Cmd+F) + Inspector (Cmd+I) + Lightbox + New Chat sheet (Cmd+N).
    NSEvent *shiftCmdF = MCTestMakeKeyEvent(@"f", @"F", NSEventModifierFlagCommand | NSEventModifierFlagShift, 3);
    MCExpect([shell.window handleKeyEvent:shiftCmdF], @"Shift+Cmd+F should toggle in-chat search");
    MCExpect(shell.inChatSearchOpen, @"In-chat search bar should be open");
    [shell toggleInChatSearch];
    MCExpect(!shell.inChatSearchOpen, @"In-chat search bar should close");

    NSEvent *cmdI = MCTestMakeKeyEvent(@"i", @"i", NSEventModifierFlagCommand, 34);
    MCExpect([shell.window handleKeyEvent:cmdI], @"Cmd+I should toggle inspector");
    MCExpect(shell.inspectorOpen && shell.inspectorView != nil && !shell.inspectorView.hidden, @"Inspector drawer must be open");
    [shell.window.contentView layoutSubtreeIfNeeded];
    MCExpect(fabs(NSWidth(shell.inspectorView.frame) - WAThemeMetrics()->inspectorWidth) < 0.5, @"Inspector width mismatch");

    [shell openMediaLightboxForMessage:m2];
    MCExpect(shell.lightboxOverlay != nil && shell.lightboxOverlay.visible, @"Media lightbox must open for downloaded image");
    NSEvent *esc = MCTestMakeKeyEvent(@"\x1b", @"\x1b", 0, 53);
    MCExpect([shell.window handleKeyEvent:esc], @"Esc should dismiss lightbox");
    MCExpect(!shell.lightboxOverlay.visible, @"Lightbox must be dismissed after Esc");

    NSEvent *cmdN = MCTestMakeKeyEvent(@"n", @"n", NSEventModifierFlagCommand, 45);
    MCExpect([shell.window handleKeyEvent:cmdN], @"Cmd+N should open New Chat sheet");
    MCExpect(shell.startChatOverlay != nil && shell.startChatOverlay.visible, @"New Chat sheet must be visible");
    [shell startChatWithPhone:@"+55 11 98888-7777"];
    WAFlushStoreChanges();
    MCExpect(!shell.startChatOverlay.visible, @"New Chat sheet must dismiss on startChat resolution");
    MCExpectEqualStr(store.activeChatJID, @"5511988887777@s.whatsapp.net");

    // 6. Clipboard image paste -> pending preview -> submit with caption -> send_media, plus PTT voice note send.
    [mock resetCommands];
    NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
    [pb clearContents];
    NSData *pngData = [NSData dataWithContentsOfFile:imgPath];
    [pb setData:pngData forType:NSPasteboardTypePNG];
    MCExpect([shell.composerView handlePasteFromPasteboard:pb], @"Composer must handle pasted PNG image");
    MCExpect(shell.composerView.hasPendingAttachment, @"Pasting image must show pending attachment preview before send");
    MCExpect(shell.composerView.pendingAttachmentPath.length > 0 &&
             [shell.composerView.pendingAttachmentPath containsString:@"media/sent/"],
             @"Pasted image must persist under media/sent/");
    [shell.composerView typeString:@"Screenshot caption"];
    MCExpect([shell.composerView sendCurrentMessage], @"Submitting pending attachment with caption must succeed");
    MCExpect(!shell.composerView.hasPendingAttachment, @"Pending attachment preview must clear after send");
    BOOL sawPasteMedia = NO;
    for (NSDictionary *c in mock.recordedCommands) {
        if ([c[@"cmd"] isEqualToString:@"send_media"] && [c[@"caption"] isEqualToString:@"Screenshot caption"]) {
            sawPasteMedia = YES;
        }
    }
    MCExpect(sawPasteMedia, @"Submitting pasted image must dispatch send_media with caption");

    [mock resetCommands];
    NSString *pttPath = [dir URLByAppendingPathComponent:@"sample.ogg"].path;
    MCExpect(WATestWriteSampleOggOpus(pttPath, 20), @"Failed to write sample Ogg/Opus");
    uint8_t wfBytes[64];
    for (int i = 0; i < 64; i++) wfBytes[i] = (uint8_t)(20 + (i % 60));
    [shell sendPTTAudioAtPath:pttPath durationSec:2 waveform:[NSData dataWithBytes:wfBytes length:64]];
    WAFlushStoreChanges();
    BOOL sawPTTCmd = NO;
    for (NSDictionary *c in mock.recordedCommands) {
        if ([c[@"cmd"] isEqualToString:@"send_media"] && [c[@"ptt"] boolValue] && [c[@"duration_sec"] integerValue] == 2) {
            sawPTTCmd = YES;
        }
    }
    MCExpect(sawPTTCmd, @"Expected send_media with ptt=true and duration_sec=2");

    // 7. Render the full 3-column + inspector window offscreen to verify zero crashes/overdraw.
    [shell.window.contentView layoutSubtreeIfNeeded];
    NSBitmapImageRep *rep = [shell.window.contentView bitmapImageRepForCachingDisplayInRect:shell.window.contentView.bounds];
    MCExpect(rep != nil, @"Failed to allocate bitmap rep");
    [shell.window.contentView cacheDisplayInRect:shell.window.contentView.bounds toBitmapImageRep:rep];

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 4. Image Paste Routing (Focused & Unfocused Cmd+V), Preview, Dimensions & Reconciliation

static NSData *WATestMakeTIFFData(int width, int height) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                    pixelsWide:width
                                                                    pixelsHigh:height
                                                                 bitsPerSample:8
                                                               samplesPerPixel:4
                                                                      hasAlpha:YES
                                                                      isPlanar:NO
                                                                colorSpaceName:NSCalibratedRGBColorSpace
                                                                   bytesPerRow:width * 4
                                                                  bitsPerPixel:32];
    if (!rep) return nil;
    uint8_t *px = rep.bitmapData;
    for (int i = 0; i < width * height; i++) {
        px[i * 4 + 0] = 38;
        px[i * 4 + 1] = 209;
        px[i * 4 + 2] = 102;
        px[i * 4 + 3] = 255;
    }
    return [rep TIFFRepresentation];
}

MC_TEST(UIRender_ImagePasteRoutingPreviewAndReconcile) {
    NSURL *dir = MCTestMakeTempDir(@"paste-routing");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"paste.sqlite"];
    NSString *pngFile = [dir URLByAppendingPathComponent:@"sample_120x80.png"].path;
    MCExpect(WATestWriteTinyPNG(pngFile, 120, 80), @"Failed to write 120x80 PNG");
    NSData *pngBytes = [NSData dataWithContentsOfFile:pngFile];
    NSData *tiffBytes = WATestMakeTIFFData(140, 90);
    MCExpect(pngBytes.length > 0 && tiffBytes.length > 0, @"Failed preparing sample image payloads");

    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    NSString *jid = @"15554440001@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Clara", NO, 1760000010000LL, 0, NO, NO, NO, nil) ]];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    mock.autoAck = NO;
    [mock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Me"];
    WAFlushStoreChanges();

    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1120.0, 720.0) display:NO];
    [shell.window.contentView layoutSubtreeIfNeeded];

    NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
    shell.window.pasteboardOverride = pb;
    shell.composerView.pasteboardOverride = pb;

    // 1. Unfocused Cmd+V (composer lazy NSTextView not yet created) with PNG screenshot stages preview.
    MCExpect(!shell.composerView.hasTextView, @"Composer text view should start torn down");
    [pb clearContents];
    [pb setData:pngBytes forType:NSPasteboardTypePNG];

    NSMenuItem *pasteMenu = [[NSMenuItem alloc] initWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    MCExpect([shell.window validateMenuItem:pasteMenu], @"Window Edit->Paste must enable for unfocused screenshot");
    MCExpect([shell.window validateUserInterfaceItem:pasteMenu], @"Window validateUserInterfaceItem must enable for screenshot");

    NSEvent *cmdV = MCTestMakeKeyEvent(@"v", @"v", NSEventModifierFlagCommand, 9);
    MCExpect([shell.window handleKeyEvent:cmdV], @"Unfocused Cmd+V with PNG screenshot must be handled");
    MCExpect(shell.composerView.hasPendingAttachment, @"Unfocused Cmd+V must show pending attachment preview");
    NSString *firstStagedPath = shell.composerView.pendingAttachmentPath;
    MCExpect([firstStagedPath containsString:@"media/sent/"], @"Pasted PNG must live in media/sent/");
    MCExpect([NSFileManager.defaultManager fileExistsAtPath:firstStagedPath], @"Staged PNG file must exist");

    // Cancelling with Esc removes preview AND deletes composer-owned temp PNG.
    [shell.composerView clearPendingAttachment];
    MCExpect(!shell.composerView.hasPendingAttachment, @"clearPendingAttachment must clear preview");
    MCExpect(![NSFileManager.defaultManager fileExistsAtPath:firstStagedPath], @"Cancelled pasted PNG should be unlinked");

    // 2. TIFF screenshot via window paste: -> converts via ImageIO -> submit with EMPTY caption -> exact dimensions & ack reconciliation.
    [mock resetCommands];
    [shell.window makeFirstResponder:nil];
    MCTestPumpRunLoop(0.05);
    [pb clearContents];
    [pb setData:tiffBytes forType:NSPasteboardTypeTIFF];
    [shell.window paste:nil];
    MCExpect(shell.composerView.hasPendingAttachment, @"TIFF screenshot via Edit->Paste must stage preview");
    NSString *tiffPngPath = shell.composerView.pendingAttachmentPath;
    MCExpect([tiffPngPath.pathExtension.lowercaseString isEqualToString:@"png"], @"TIFF paste must convert to PNG");

    MCExpect([shell.composerView sendCurrentMessage], @"Return/Send with empty caption must send pending attachment");
    WAFlushStoreChanges();
    MCExpect(!shell.composerView.hasPendingAttachment, @"Pending preview must clear after send");
    MCExpect(mock.recordedCommands.count == 1 && [mock.recordedCommands[0][@"cmd"] isEqualToString:@"send_media"],
             @"Expected single send_media command for empty-caption paste");
    MCExpect(mock.recordedCommands[0][@"caption"] == nil, @"Empty caption must omit caption field");

    WAMessage *optMsg = store.activeMessages.lastObject;
    MCExpect(optMsg != nil && optMsg.kind == WAMessageKindImage, @"Optimistic image message missing");
    MCExpectEqualStr(optMsg.media.localPath, tiffPngPath);
    MCExpectEqualInt(optMsg.media.width, 140);
    MCExpectEqualInt(optMsg.media.height, 90);

    // Reconcile optimistic send with server ack (including upload encryption metadata) and verify localPath + dimensions survive.
    WAMediaDescriptor *uploadMeta = [[WAMediaDescriptor alloc] initWithMediaType:@"" mimeType:nil
                                                                      directPath:@"/v/t62/uploaded-1" mediaKeyB64:@"k1"
                                                                fileEncSha256B64:@"enc1" fileSha256B64:@"sha1"
                                                                      fileLength:4321 width:0 height:0 durationSec:0
                                                                        fileName:nil localPath:nil waveformData:nil];
    [store reconcileOptimisticRequestID:optMsg.localReqID
                        withServerMsgID:@"srv-img-1"
                            timestampMs:1760000020000LL
                                 status:WAMessageStatusSent
                            mediaUpload:uploadMeta];
    WAFlushStoreChanges();
    WAMessage *reconciled = store.activeMessages.lastObject;
    MCExpectEqualStr(reconciled.msgID, @"srv-img-1");
    MCExpectEqualStr(reconciled.media.localPath, tiffPngPath);
    MCExpectEqualStr(reconciled.media.directPath, @"/v/t62/uploaded-1");
    MCExpectEqualInt(reconciled.media.width, 140);
    MCExpectEqualInt(reconciled.media.height, 90);
    // Verify SQLite reload also preserves localPath and dimensions.
    WAMessage *fromDB = [db loadMessagesForChat:jid limit:10].lastObject;
    MCExpectEqualStr(fromDB.media.localPath, tiffPngPath);
    MCExpectEqualInt(fromDB.media.width, 140);
    MCExpectEqualInt(fromDB.media.height, 90);

    // 2b. Echo-before-ack reconciliation preserves optimistic localPath, width, height, mime, and fileName.
    [mock resetCommands];
    [shell sendMediaAtPath:pngFile caption:@"Echo race"];
    WAFlushStoreChanges();
    WAMessage *opt2 = store.activeMessages.lastObject;
    MCExpect(opt2 != nil && opt2.media.width == 120 && opt2.media.height == 80, @"Optimistic PNG dimensions mismatch");
    WAMediaDescriptor *bareEchoMedia = [[WAMediaDescriptor alloc] initWithMediaType:@"image" mimeType:nil
                                                                         directPath:@"/v/t62/echo-2" mediaKeyB64:@"k2"
                                                                   fileEncSha256B64:@"e2" fileSha256B64:@"s2"
                                                                         fileLength:512 width:0 height:0 durationSec:0
                                                                           fileName:nil localPath:nil waveformData:nil];
    WAMessage *srvEcho = [[WAMessage alloc] initWithMsgID:@"srv-echo-img-2" chatJID:jid senderJID:@"me@s.whatsapp.net"
                                               senderName:@"Me" fromMe:YES timestampMs:opt2.timestampMs + 50
                                                     kind:WAMessageKindImage status:WAMessageStatusDelivered
                                                     text:nil caption:@"Echo race" replyToID:nil replySenderName:nil
                                             replyPreview:nil media:bareEchoMedia reactions:@[] edited:NO localReqID:nil];
    [store upsertMessages:@[ srvEcho ] isHistorySync:NO];
    [store reconcileOptimisticRequestID:opt2.localReqID
                        withServerMsgID:@"srv-echo-img-2"
                            timestampMs:opt2.timestampMs + 50
                                 status:WAMessageStatusSent
                            mediaUpload:nil];
    WAFlushStoreChanges();
    WAMessage *echoFinal = [db loadMessagesForChat:jid limit:10].lastObject;
    MCExpectEqualStr(echoFinal.msgID, @"srv-echo-img-2");
    MCExpectEqualStr(echoFinal.media.localPath, pngFile);
    MCExpectEqualInt(echoFinal.media.width, 120);
    MCExpectEqualInt(echoFinal.media.height, 80);
    MCExpectEqualStr(echoFinal.media.mimeType, @"image/png");
    MCExpectEqualStr(echoFinal.media.fileName, @"sample_120x80.png");

    // 3. Focused WAComposerTextView menu validation & paste:/pasteAsPlainText: with PNG-only clipboard (no plain text!).
    [shell.composerView focusInput];
    NSResponder *fr = shell.window.firstResponder;
    MCExpect([fr isKindOfClass:[NSTextView class]], @"Composer text view must be first responder");
    [pb clearContents];
    [pb setData:pngBytes forType:NSPasteboardTypePNG];
    MCExpect([(id<NSMenuItemValidation>)fr validateMenuItem:pasteMenu],
             @"Focused WAComposerTextView must enable Paste menu for PNG-only screenshot");
    NSMenuItem *pastePlain = [[NSMenuItem alloc] initWithTitle:@"Paste and Match Style" action:@selector(pasteAsPlainText:) keyEquivalent:@""];
    MCExpect([(id<NSUserInterfaceValidations>)fr validateUserInterfaceItem:pastePlain],
             @"Focused WAComposerTextView must enable pasteAsPlainText for PNG-only screenshot");
    [(NSTextView *)fr pasteAsPlainText:nil];
    MCExpect(shell.composerView.hasPendingAttachment, @"Focused pasteAsPlainText: must stage PNG attachment");
    [shell.composerView clearPendingAttachment];

    // 4. Pasteboard with Image + image URL string -> accepted as image.
    [pb clearContents];
    [pb setData:pngBytes forType:NSPasteboardTypePNG];
    [pb setString:@"https://cdn.example.com/screens/shot.png" forType:NSPasteboardTypeString];
    MCExpect([shell.window handleKeyEvent:cmdV], @"Image + URL pasteboard must be handled as image");
    MCExpect(shell.composerView.hasPendingAttachment, @"Image + URL must stage attachment");
    [shell.composerView clearPendingAttachment];

    // 5. Pasteboard with TIFF + normal prose text -> rejected as attachment so text paste wins.
    [pb clearContents];
    [pb setData:tiffBytes forType:NSPasteboardTypeTIFF];
    [pb setString:@"Quarterly revenue grew 24% year over year" forType:NSPasteboardTypeString];
    MCExpect(![shell canHandlePasteFromPasteboard:pb], @"Prose text + TIFF snapshot must prefer text paste");
    MCExpect(![shell.window handleKeyEvent:cmdV], @"Cmd+V must NOT hijack prose text paste");

    // 6. Finder file URL on pasteboard -> staged without deleting user file on cancel.
    [pb clearContents];
    [pb writeObjects:@[ [NSURL fileURLWithPath:pngFile] ]];
    [pb setString:@"sample_120x80.png" forType:NSPasteboardTypeString];
    MCExpect([shell.window handleKeyEvent:cmdV], @"Finder file URL Cmd+V must stage attachment");
    MCExpectEqualStr(shell.composerView.pendingAttachmentPath, pngFile);
    [shell.composerView clearPendingAttachment];
    MCExpect([NSFileManager.defaultManager fileExistsAtPath:pngFile], @"Cancelling Finder file must NEVER delete user's file");

    // 7. Search field focused -> Cmd+V must NOT hijack paste from search field.
    [shell focusSearch];
    [pb clearContents];
    [pb setData:pngBytes forType:NSPasteboardTypePNG];
    MCExpect(![shell canHandlePasteFromPasteboard:pb], @"Paste must not hijack when sidebar search is focused");
    MCExpect(![shell.window handleKeyEvent:cmdV], @"Cmd+V must pass through when search field is focused");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 5. WAMessageRowView Image Pixel Rendering & Download Transition

MC_TEST(UIRender_ImageRowPixelRenderAndDownloadTransition) {
    NSURL *dir = MCTestMakeTempDir(@"img-row-pixels");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"imgrow.sqlite"];
    NSString *greenPNG = [dir URLByAppendingPathComponent:@"bright_green.png"].path;
    MCExpect(WATestWriteTinyPNG(greenPNG, 160, 100), @"Failed to write bright green PNG");

    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    NSString *jid = @"15556660001@s.whatsapp.net";
    int64_t now = 1760000050000LL;
    [db upsertChats:@[ WATestMakeChat(jid, @"Pixel Friend", NO, now, 0, NO, NO, NO, nil) ]];
    WAMediaDescriptor *pendingMedia = [[WAMediaDescriptor alloc] initWithMediaType:@"image"
                                                                          mimeType:@"image/png"
                                                                        directPath:@"/v/t62/incoming-1"
                                                                       mediaKeyB64:@"k1"
                                                                  fileEncSha256B64:@"e1"
                                                                     fileSha256B64:@"s1"
                                                                        fileLength:2048
                                                                             width:160
                                                                            height:100
                                                                       durationSec:0
                                                                          fileName:@"bright_green.png"
                                                                         localPath:nil
                                                                      waveformData:nil];
    WAMessage *imgMsg = [[WAMessage alloc] initWithMsgID:@"img-dl-1" chatJID:jid senderJID:jid senderName:@"Pixel Friend"
                                                  fromMe:NO timestampMs:now kind:WAMessageKindImage
                                                  status:WAMessageStatusDelivered text:nil caption:nil
                                               replyToID:nil replySenderName:nil replyPreview:nil
                                                   media:pendingMedia reactions:@[] edited:NO localReqID:nil];
    [db upsertMessages:@[ imgMsg ] isHistorySync:NO];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    [[MCImageCache sharedCache] evictAll];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    [mock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Me"];
    WAFlushStoreChanges();

    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 960.0, 640.0) display:YES];
    [shell.window.contentView layoutSubtreeIfNeeded];

    // Visible incoming image when connected must auto-trigger download_media exactly once.
    NSUInteger dlCount = 0;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"download_media"] && [cmd[@"msg_id"] isEqualToString:@"img-dl-1"]) dlCount++;
    }
    MCExpectEqualInt(dlCount, 1);

    WAMessageRowView *row = (WAMessageRowView *)[shell.timelineView.listView visibleRowAtIndex:0];
    MCExpect([row isKindOfClass:[WAMessageRowView class]], @"Expected visible WAMessageRowView");

    BOOL (^rowHasBrightGreenPixels)(WAMessageRowView *) = ^BOOL(WAMessageRowView *r) {
        @autoreleasepool {
            NSBitmapImageRep *rep = [r bitmapImageRepForCachingDisplayInRect:r.bounds];
            if (!rep || !rep.bitmapData || rep.samplesPerPixel < 3) return NO;
            [r cacheDisplayInRect:r.bounds toBitmapImageRep:rep];
            NSInteger pw = rep.pixelsWide, ph = rep.pixelsHigh;
            NSInteger bpr = rep.bytesPerRow, spp = rep.samplesPerPixel;
            const uint8_t *buf = rep.bitmapData;
            NSInteger greenHits = 0;
            for (NSInteger y = 4; y < ph - 4; y += 3) {
                const uint8_t *rowPtr = buf + y * bpr;
                for (NSInteger x = 4; x < pw - 4; x += 3) {
                    int rv = rowPtr[x * spp + 0];
                    int gv = rowPtr[x * spp + 1];
                    int bv = rowPtr[x * spp + 2];
                    if (gv > 165 && (gv - rv) > 85 && (gv - bv) > 60) {
                        greenHits++;
                        if (greenHits >= 20) return YES;
                    }
                }
            }
            return NO;
        }
    };

    // Before download: placeholder only (no bright-green image pixels).
    MCExpect(!rowHasBrightGreenPixels(row), @"Undownloaded image row must render placeholder, not green image");

    // Simulate media_ready transitioning localPath from nil -> real PNG file.
    [store setMessageMediaLocalPath:greenPNG forChat:jid msgID:@"img-dl-1"];
    WAFlushStoreChanges();
    MCExpect(MCTestWaitUntil(1.0, ^BOOL {
        return [[MCImageCache sharedCache] cachedImageForPath:greenPNG maxPixelSize:560] != NULL;
    }), @"MCImageCache should decode downloaded PNG");
    MCTestPumpRunLoop(0.03);
    WAMessageRowView *loadedRow = (WAMessageRowView *)[shell.timelineView.listView visibleRowAtIndex:0];
    MCExpect(loadedRow != nil && rowHasBrightGreenPixels(loadedRow),
             @"WAMessageRowView must render real PNG image pixels after localPath transition");

    // Memory reclaim eviction + redraw must reload and render green pixels again (never stuck on placeholder).
    [[MCImageCache sharedCache] evictAll];
    [loadedRow releaseImages];
    [loadedRow setNeedsDisplay:YES];
    (void)rowHasBrightGreenPixels(loadedRow); // triggers drawRect lazy reload
    MCExpect(MCTestWaitUntil(1.0, ^BOOL {
        return [[MCImageCache sharedCache] cachedImageForPath:greenPNG maxPixelSize:560] != NULL;
    }), @"MCImageCache should re-decode PNG after eviction");
    MCTestPumpRunLoop(0.03);
    MCExpect(rowHasBrightGreenPixels(loadedRow),
             @"WAMessageRowView must recover and render image pixels after memory reclaim eviction");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 6. Official macOS Parity Polish & Regression Suite

MC_TEST(UIRender_OfficialParityPolishAndRegressions) {
    // 1. Dark palette & layout metric assertions.
    const WAColorPalette *dark = WAThemeDarkPalette();
    const WALayoutMetrics *metrics = WAThemeMetrics();
    MCExpectEqualInt(dark->bgWindow.hex, 0x0A0A0A);
    MCExpectEqualInt(dark->bgRail.hex, 0x1C1C1C);
    MCExpectEqualInt(dark->bgRailActive.hex, 0x383838);
    MCExpectEqualInt(dark->bgSidebar.hex, 0x232323);
    MCExpectEqualInt(dark->bgSidebarSelected.hex, 0x343434);
    MCExpectEqualInt(dark->bgHeader.hex, 0x161616);
    MCExpectEqualInt(dark->bgBubbleIncoming.hex, 0x2B2D2E);
    MCExpectEqualInt(dark->bgBubbleOutgoing.hex, 0x2B5241);
    MCExpectEqualInt(dark->bgDatePill.hex, 0x181919);
    MCExpect(fabs(metrics->railWidth - 204.0) < 0.01, @"Expected expanded Tahoe railWidth == 204pt");
    MCExpect(fabs(metrics->avatarSize - 48.0) < 0.01, @"Expected avatarSize == 48pt");
    MCExpect(fabs(metrics->headerAvatarSize - 36.0) < 0.01, @"Expected headerAvatarSize == 36pt");
    MCExpect(fabs(metrics->composerMinHeight - 46.0) < 0.01, @"Expected composerMinHeight == 46pt");
    MCExpect(fabs(metrics->bubbleRadius - 12.0) < 0.01, @"Expected WhatsApp macOS bubbleRadius == 12pt");

    // 2. Link scanner & CoreText hit-testing.
    NSString *linkSample = @"Visit https://example.com/a(b), http://foo.bar/test! and www.whatsapp.com/download. Not a link: foo.bar.";
    NSArray<WADetectedLink *> *links = WADetectLinksInText(linkSample);
    MCExpectEqualInt(links.count, 3);
    MCExpectEqualStr(links[0].urlString, @"https://example.com/a(b)");
    MCExpectEqualStr(links[1].urlString, @"http://foo.bar/test");
    MCExpectEqualStr(links[2].urlString, @"https://www.whatsapp.com/download");
    MCExpectEqualInt(WADetectLinksInText(@"Plain message without URLs").count, 0);

    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    NSURL *hitURL = [eng linkURLAtPoint:CGPointMake(32.0, 9.0)
                                 inText:@"https://example.com/docs hello"
                                   rect:CGRectMake(0.0, 0.0, 260.0, 22.0)
                                  style:WAThemeTypography()->messageBody];
    MCExpectEqualStr(hitURL.absoluteString, @"https://example.com/docs");
    NSURL *missURL = [eng linkURLAtPoint:CGPointMake(230.0, 9.0)
                                  inText:@"https://example.com/docs hello"
                                    rect:CGRectMake(0.0, 0.0, 260.0, 22.0)
                                   style:WAThemeTypography()->messageBody];
    MCExpect(missURL == nil, @"Expected nil URL when clicking trailing plain text");

    // 3. Shell setup with 2 chats (1:1 + Group), messages, video attachment, and reply target.
    NSURL *dir = MCTestMakeTempDir(@"parity-polish");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"polish.sqlite"];
    NSString *fakeVideoPath = [dir URLByAppendingPathComponent:@"clip.mp4"].path;
    [[@"fake-mp4" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:fakeVideoPath atomically:YES];

    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    int64_t now = 1760000100000LL;
    NSString *dmJID = @"15558881111@s.whatsapp.net";
    NSString *grpJID = @"120363000111@g.us";
    WAChat *dmChat = WATestMakeChat(dmJID, @"Alex DM", NO, now, 0, NO, NO, NO, nil);
    NSArray<WAGroupParticipant *> *parts = @[
        [[WAGroupParticipant alloc] initWithJID:@"15551110001@s.whatsapp.net" name:@"Ana" phone:nil isAdmin:YES],
        [[WAGroupParticipant alloc] initWithJID:@"15551110002@s.whatsapp.net" name:@"Bruno" phone:nil isAdmin:NO],
    ];
    WAChat *grpChat = [[WAChat alloc] initWithJID:grpJID name:@"Design Team" phoneNumber:nil isGroup:YES
                                       avatarPath:nil lastMessageID:@"g-1" lastMessagePreview:@"Latest mock"
                           lastMessageTimestampMs:now - 10000 lastMessageFromMe:NO
                                lastMessageStatus:WAMessageStatusDelivered lastMessageSenderName:@"Ana"
                                  lastMessageKind:WAMessageKindText unreadCount:0
                                           pinned:NO muted:NO archived:NO favorite:NO
                                        draftText:nil presenceText:nil topic:nil
                                     participants:parts linkedParentJID:nil isCommunity:NO];
    [db upsertChats:@[ dmChat, grpChat ]];

    WAMessage *m1 = WATestMakeMessage(@"dm-1", dmJID, NO, now - 5000, @"Original question", WAMessageStatusRead);
    WAMessage *m2 = WATestMakeMessage(@"dm-2", dmJID, YES, now - 4000, @"My last sent text", WAMessageStatusRead);
    WAMediaDescriptor *vidMedia = [[WAMediaDescriptor alloc] initWithMediaType:@"video" mimeType:@"video/mp4"
                                                                    directPath:nil mediaKeyB64:nil
                                                              fileEncSha256B64:nil fileSha256B64:nil
                                                                    fileLength:12345 width:320 height:240
                                                                   durationSec:8 fileName:@"clip.mp4"
                                                                     localPath:fakeVideoPath waveformData:nil];
    WAMessage *m3 = [[WAMessage alloc] initWithMsgID:@"dm-3" chatJID:dmJID senderJID:@"me@s.whatsapp.net"
                                          senderName:@"Me" fromMe:YES timestampMs:now - 3000
                                                kind:WAMessageKindVideo status:WAMessageStatusRead
                                                text:nil caption:@"Video clip" replyToID:@"dm-1"
                                     replySenderName:@"Alex DM" replyPreview:@"Original question"
                                               media:vidMedia reactions:@[] edited:NO localReqID:nil];
    [db upsertMessages:@[ m1, m2, m3 ] isHistorySync:NO];
    [db setKV:dmJID forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    [mock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Me"];
    WAFlushStoreChanges();

    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1180.0, 720.0) display:YES];
    [shell.window.contentView layoutSubtreeIfNeeded];

    // Flush non-glass sidebar & 76pt rail geometry (no traffic-light collision).
    MCExpect(shell.chatListView.superview == shell.window.contentView,
             @"Chat list must be mounted directly in root contentView (no Liquid Glass wrapper)");
    MCExpect(shell.chatListView.isOpaque && !shell.chatListView.filterControl.hostedInGlass,
             @"Chat list must render opaque non-glass surface");
    MCExpect(NSWidth(shell.railView.frame) >= 75.5, @"Rail width must be 76pt to clear macOS traffic lights");
    MCExpect(NSMinX(shell.chatListView.frame) >= 75.5, @"Chat list must start flush right of 76pt rail");
    MCExpect(fabs(NSMinY(shell.chatListView.frame)) < 0.5, @"Flush chat list must start at y=0");
    MCExpect(fabs(NSHeight(shell.chatListView.frame) - NSHeight(shell.window.contentView.bounds)) < 0.5,
             @"Flush chat list must span full window height");
    MCExpect(!shell.chatListView.searchField.showKeyCap, @"Sidebar search field must hide Esc keycap pill");

    // 4. Header 1:1 hides phone fallback, shows live presence; group shows participants; More menu omits Log Out.
    BOOL isOnline = NO;
    MCExpect([shell.headerView resolvedSubtitleIsOnline:&isOnline].length == 0,
             @"1:1 header must omit phone fallback subtitle when no presence is active");
    [shell.headerView updateWithChat:dmChat connectionState:WAConnectionConnected statusMessage:nil presenceText:@"online"];
    MCExpectEqualStr([shell.headerView resolvedSubtitleIsOnline:&isOnline], @"online");
    MCExpect(isOnline, @"Expected online presence highlight");
    [shell.headerView updateWithChat:grpChat connectionState:WAConnectionConnected statusMessage:nil presenceText:nil];
    NSString *grpSub = [shell.headerView resolvedSubtitleIsOnline:&isOnline];
    MCExpect(grpSub.length > 0 && !isOnline, @"Group header must keep participant summary subtitle");
    for (NSMenuItem *item in [shell.headerView buildMoreMenu].itemArray) {
        MCExpect(![item.title isEqualToString:@"Log Out"], @"Chat header More menu must omit Log Out");
    }

    // 5. Reaction toggle-off sends empty string on repeat reaction and deletes from store.
    [mock resetCommands];
    [shell sendReaction:@"👍" toMessage:m1];
    WAFlushStoreChanges();
    WAMessage *afterAdd = store.activeMessages.firstObject;
    MCExpectEqualInt(afterAdd.reactions.count, 1);
    MCExpectEqualStr(mock.recordedCommands.lastObject[@"emoji"], @"👍");

    [shell sendReaction:@"👍" toMessage:m1];
    WAFlushStoreChanges();
    WAMessage *afterToggle = store.activeMessages.firstObject;
    MCExpectEqualInt(afterToggle.reactions.count, 0);
    MCExpectEqualStr(mock.recordedCommands.lastObject[@"emoji"], @"");

    // 6. Reply click jumps to quoted message.
    [shell.timelineView messageRow:(WAMessageRowView *)[shell.timelineView.listView visibleRowAtIndex:2]
           didClickReplyForMessage:m3];
    MCExpect(shell.timelineView.displayedMessages.count >= 3, @"Timeline remains valid after reply jump");

    // 7. Up Arrow in empty composer starts editing user's most recent sent text message (skipping video m3).
    MCExpect(shell.composerView.editingTarget == nil && shell.composerView.text.length == 0,
             @"Composer must start empty");
    NSEvent *upArrow = MCTestMakeKeyEvent([NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey],
                                          [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey],
                                          0, 126);
    [shell.composerView keyDown:upArrow];
    MCExpect(shell.composerView.editingTarget != nil, @"Up Arrow in empty composer must trigger quick edit");
    MCExpectEqualStr(shell.composerView.editingTarget.msgID, @"dm-2");
    MCExpectEqualStr(shell.composerView.text, @"My last sent text");
    [shell.composerView cancelEditing];

    // 8. Official macOS shortcuts: Opt+Cmd+F, Shift+Cmd+I, Opt+Cmd+S, Shift+Cmd+]/[.
    NSEvent *optCmdF = MCTestMakeKeyEvent(@"f", @"f", NSEventModifierFlagCommand | NSEventModifierFlagOption, 3);
    MCExpect([shell.window handleKeyEvent:optCmdF] && shell.inChatSearchOpen, @"Opt+Cmd+F must open in-chat search");
    MCExpect([shell.window handleKeyEvent:optCmdF] && !shell.inChatSearchOpen, @"Opt+Cmd+F must close in-chat search");

    NSEvent *shiftCmdI = MCTestMakeKeyEvent(@"I", @"i", NSEventModifierFlagCommand | NSEventModifierFlagShift, 34);
    MCExpect([shell.window handleKeyEvent:shiftCmdI] && shell.inspectorOpen, @"Shift+Cmd+I must open inspector");
    // Render inspector with local .mp4 video and verify MCImageCache is NOT populated for video.
    [[MCImageCache sharedCache] evictAll];
    [shell.inspectorView displayIfNeeded];
    MCTestPumpRunLoop(0.05);
    MCExpect([[MCImageCache sharedCache] cachedImageForPath:fakeVideoPath maxPixelSize:200] == NULL,
             @"Inspector must NOT decode video files through MCImageCache");
    MCExpect([shell.window handleKeyEvent:shiftCmdI] && !shell.inspectorOpen, @"Shift+Cmd+I must close inspector");

    NSEvent *optCmdS = MCTestMakeKeyEvent(@"s", @"s", NSEventModifierFlagCommand | NSEventModifierFlagOption, 1);
    MCExpect([shell.window handleKeyEvent:optCmdS] && shell.sidebarCollapsed, @"Opt+Cmd+S must collapse sidebar");
    MCExpect([shell.window handleKeyEvent:optCmdS] && !shell.sidebarCollapsed, @"Opt+Cmd+S must expand sidebar");

    NSEvent *shiftCmdNext = MCTestMakeKeyEvent(@"}", @"]", NSEventModifierFlagCommand | NSEventModifierFlagShift, 30);
    MCExpect([shell.window handleKeyEvent:shiftCmdNext], @"Shift+Cmd+] must advance chat");
    MCExpectEqualStr(store.activeChatJID, grpJID);
    NSEvent *shiftCmdPrev = MCTestMakeKeyEvent(@"{", @"[", NSEventModifierFlagCommand | NSEventModifierFlagShift, 33);
    MCExpect([shell.window handleKeyEvent:shiftCmdPrev], @"Shift+Cmd+[ must return to previous chat");
    MCExpectEqualStr(store.activeChatJID, dmJID);

    // 9. Soft reclaim in WAShell only clears layer.contents when window is genuinely hidden/minimized
    //    (never on occlusion-only), and marks visible windows dirty so reveal never shows a black frame.
    CALayer *sentinelLayer = shell.headerView.layer;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef tmpCtx = CGBitmapContextCreate(NULL, 4, 4, 8, 16, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef sentinelImg = CGBitmapContextCreateImage(tmpCtx);
    CGContextRelease(tmpCtx);
    CGColorSpaceRelease(cs);
    MCExpect(sentinelLayer != nil && sentinelImg != NULL, @"Expected header layer and sentinel image");
    [shell.window orderFront:nil];
    sentinelLayer.contents = (__bridge id)sentinelImg;
    [shell handleMemoryReclaimLevel:MCReclaimLevelSoft];
    MCExpect(sentinelLayer.contents != nil, @"WAShell soft reclaim on visible window must preserve layer.contents");
    MCExpect(shell.headerView.needsDisplay, @"WAShell soft reclaim on visible window must mark views dirty for reveal");
    [shell.window orderOut:nil];
    [shell handleMemoryReclaimLevel:MCReclaimLevelSoft];
    MCExpect(sentinelLayer.contents == nil, @"WAShell soft reclaim on hidden window must clear layer.contents");
    CGImageRelease(sentinelImg);

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

MC_TEST(UIRender_TahoeParityStickersRichCardsAndExpandedPrivacyBlur) {
    NSURL *dir = MCTestMakeTempDir(@"tahoe-parity");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"tahoe.sqlite"];
    NSString *thumbPath = [dir URLByAppendingPathComponent:@"thumb.png"].path;
    NSString *stickerPath = [dir URLByAppendingPathComponent:@"sticker.png"].path;
    NSData *tinyPng = [[NSData alloc] initWithBase64EncodedString:@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==" options:0];
    [tinyPng writeToFile:thumbPath atomically:YES];
    [tinyPng writeToFile:stickerPath atomically:YES];

    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    int64_t now = 1760000500000LL;
    NSString *jid = @"5511999990001@s.whatsapp.net";
    [db upsertChats:@[
        WATestMakeChat(jid, @"Isabelle", NO, now, 2, YES, NO, NO, nil),
        WATestMakeChat(@"5511999990002@s.whatsapp.net", @"Davi", NO, now - 60000, 0, NO, NO, NO, nil),
    ]];
    WAMessage *contactMsg = [[WAMessage alloc] initWithMsgID:@"m-ct" chatJID:jid senderJID:jid senderName:@"Isabelle"
                                                      fromMe:NO timestampMs:now - 4000 kind:WAMessageKindContact
                                                      status:WAMessageStatusDelivered text:@"👤 Carlos Silva" caption:nil
                                                   replyToID:nil replySenderName:nil replyPreview:nil media:nil reactions:nil
                                                      edited:NO starred:NO forwarded:NO pinnedInChat:NO localReqID:nil
                                                   extraJSON:@"{\"contacts\":[{\"display_name\":\"Carlos Silva\",\"phones\":[\"+55 11 98765-4321\"],\"waid\":\"5511987654321\"}]}"
                                                   thumbPath:nil];
    WAMessage *locMsg = [[WAMessage alloc] initWithMsgID:@"m-loc" chatJID:jid senderJID:jid senderName:@"Isabelle"
                                                  fromMe:NO timestampMs:now - 3000 kind:WAMessageKindLocation
                                                  status:WAMessageStatusDelivered text:@"📍 Ibirapuera" caption:nil
                                               replyToID:nil replySenderName:nil replyPreview:nil media:nil reactions:nil
                                                  edited:NO starred:NO forwarded:NO pinnedInChat:NO localReqID:nil
                                               extraJSON:@"{\"lat\":-23.5874,\"lng\":-46.6576,\"loc_name\":\"Parque Ibirapuera\",\"loc_address\":\"Sao Paulo\",\"loc_live\":true}"
                                               thumbPath:thumbPath];
    WAMessage *pollMsg = [[WAMessage alloc] initWithMsgID:@"m-poll" chatJID:jid senderJID:jid senderName:@"Isabelle"
                                                   fromMe:NO timestampMs:now - 2000 kind:WAMessageKindPoll
                                                   status:WAMessageStatusDelivered text:@"📊 Jantar hoje?" caption:nil
                                                replyToID:nil replySenderName:nil replyPreview:nil media:nil reactions:nil
                                                   edited:NO starred:NO forwarded:NO pinnedInChat:NO localReqID:nil
                                                extraJSON:@"{\"poll_name\":\"Jantar hoje?\",\"poll_options\":[\"Japones\",\"Pizza\",\"Burger\"],\"poll_selectable\":1}"
                                                thumbPath:nil];
    WAMessage *linkMsg = [[WAMessage alloc] initWithMsgID:@"m-link" chatJID:jid senderJID:@"me@s.whatsapp.net" senderName:@"You"
                                                   fromMe:YES timestampMs:now - 1000 kind:WAMessageKindText
                                                   status:WAMessageStatusRead text:@"Check https://apple.com" caption:nil
                                                replyToID:nil replySenderName:nil replyPreview:nil media:nil reactions:nil
                                                   edited:NO starred:NO forwarded:NO pinnedInChat:NO localReqID:nil
                                                extraJSON:@"{\"link_url\":\"https://apple.com\",\"link_title\":\"Apple\",\"link_desc\":\"Discover macOS Tahoe\"}"
                                                thumbPath:thumbPath];
    [db upsertMessages:@[ contactMsg, locMsg, pollMsg, linkMsg ] isHistorySync:NO];

    WAStickerItem *favSticker = [[WAStickerItem alloc] initWithStickerID:@"stk-fav-1"
                                                              directPath:@"/v/fav1.webp"
                                                             mediaKeyB64:@"a2V5"
                                                        fileEncSha256B64:@"stk-fav-1"
                                                           fileSha256B64:@"sha1"
                                                              fileLength:2048
                                                                mimeType:@"image/webp"
                                                                   width:512
                                                                  height:512
                                                              isAnimated:NO
                                                                favorite:YES
                                                               localPath:stickerPath
                                                              lastUsedMs:now];
    [db upsertStickers:@[ favSticker ]];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    mock.autoAck = YES;
    [mock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Davi"];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:nil];
    [shell ensureWindow];
    [shell selectChatWithJID:jid];
    WAFlushStoreChanges();
    [shell.window.contentView layoutSubtreeIfNeeded];

    // 1. Concentric traffic lights & floating Tahoe glass sidebar width (expanded 204pt at 1120px, compact 76pt at 820px).
    MCExpect(fabs(shell.window.trafficLightsInset - 19.0) < 0.01, @"Expected 19pt concentric trafficLightsInset");
    shell.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [shell.window layoutIfNeeded];
    NSButton *closeBtn = [shell.window standardWindowButton:NSWindowCloseButton];
    MCExpect(closeBtn != nil, @"Expected close button");
    if (closeBtn.superview) {
        NSPoint closeInWin = [closeBtn convertPoint:NSMakePoint(NSMidX(closeBtn.bounds), NSMidY(closeBtn.bounds)) toView:nil];
        CGFloat topCenterY = NSHeight(shell.window.frame) - closeInWin.y;
        MCExpect(fabs(closeInWin.x - 26.0) <= 2.5 && fabs(topCenterY - 26.0) <= 2.5,
                 @"Traffic light center (%.1f, %.1f) must be concentric (26,26) with 8pt+18pt floating glass sidebar",
                 closeInWin.x, topCenterY);
    }
    MCExpect(fabs(NSWidth(shell.railView.frame) - 204.0) < 0.5, @"Expected 204pt expanded Tahoe sidebar");
    MCExpect(shell.chatListView.filterControl.preferredWidth <= NSWidth(shell.chatListView.frame) + 4.0,
             @"Filter pills (%.1fpt) must fit cleanly inside chatlist sidebar (%.1fpt) without truncation",
             shell.chatListView.filterControl.preferredWidth, NSWidth(shell.chatListView.frame));
    [shell layoutPanesInBounds:NSMakeRect(0.0, 0.0, 820.0, 620.0)];
    MCExpect(fabs(NSWidth(shell.railView.frame) - 76.0) < 0.5, @"Expected 76pt compact rail at narrow 820px width");
    [shell layoutPanesInBounds:shell.window.contentView.bounds];

    // 2. Render rich Contact, Location, Poll, and Link Preview cards in timeline and audit dark pixels.
    NSBitmapImageRep *rep = [shell.window.contentView bitmapImageRepForCachingDisplayInRect:shell.window.contentView.bounds];
    MCExpect(rep != nil, @"Expected window bitmap rep");
    [shell.window.contentView cacheDisplayInRect:shell.window.contentView.bounds toBitmapImageRep:rep];
    NSColor *sidebarSample = [rep colorAtX:(NSInteger)(NSMinX(shell.chatListView.frame) + 6)
                                         y:(NSInteger)(NSHeight(shell.window.contentView.bounds) - 20)];
    NSColor *sidebarRGB = [sidebarSample colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    MCExpect(sidebarRGB != nil && fabs(sidebarRGB.redComponent - (0x23 / 255.0)) < 0.06,
             @"Expected dark Tahoe chatlist surface near #232323, got r=%.3f", sidebarRGB.redComponent);

    // 3. Send sticker + toggle favorite sticker via shell actions.
    [mock resetCommands];
    [shell sendSticker:favSticker replyTo:nil];
    WAFlushStoreChanges();
    BOOL sawStickerSend = NO;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"send_media"] && [cmd[@"is_sticker"] boolValue]) {
            sawStickerSend = YES;
            break;
        }
    }
    MCExpect(sawStickerSend, @"sendSticker: must dispatch send_media with is_sticker=YES");
    [shell toggleFavoriteSticker:favSticker];
    WAFlushStoreChanges();
    MCExpect(![store isStickerFavoritedWithID:@"stk-fav-1"], @"toggleFavoriteSticker: must unfavorite");
    BOOL sawFavCmd = NO;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"favorite_sticker"]) sawFavCmd = YES;
    }
    MCExpect(sawFavCmd, @"toggleFavoriteSticker: must dispatch favorite_sticker command");

    // 4. Expanded Privacy Blur covers timeline + chatlist sidebar + masks chat header.
    MCExpect(!shell.privacyBlurEnabled && !shell.headerView.privacyBlurEnabled, @"Privacy blur should start disabled");
    [shell togglePrivacyBlur];
    MCExpect(shell.privacyBlurEnabled, @"Privacy blur must enable");
    MCExpect(shell.privacyBlurOverlay != nil && !shell.privacyBlurOverlay.hidden, @"Timeline blur overlay must be visible");
    MCExpect(shell.privacyBlurSidebarOverlay != nil && !shell.privacyBlurSidebarOverlay.hidden, @"Sidebar blur overlay must be visible");
    MCExpect(shell.headerView.privacyBlurEnabled, @"Header must mask contact avatar/title when Privacy Blur is active");
    MCExpect(NSEqualRects(shell.privacyBlurSidebarOverlay.frame, shell.chatListView.frame),
             @"Sidebar privacy blur must match chat list frame");
    [shell.headerView displayIfNeeded];
    [shell.privacyBlurSidebarOverlay displayIfNeeded];

    [shell togglePrivacyBlur];
    MCExpect(!shell.privacyBlurEnabled && shell.privacyBlurOverlay == nil && shell.privacyBlurSidebarOverlay == nil &&
             !shell.headerView.privacyBlurEnabled, @"Disabling Privacy Blur must remove all overlays and unmask header");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

MC_TEST(UIRender_OfficialStickerExpressionTrayCreateAndEditMode) {
    NSURL *dir = MCTestMakeTempDir(@"ui-sticker-tray");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"tray.sqlite"]];
    int64_t now = 1760000800000LL;
    NSString *jid = @"5511999991234@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Stickers Test", NO, now, 0, NO, NO, NO, nil) ]];

    // Write a non-square 120x60 PNG to verify 512x512 Create Sticker normalization + local previews.
    NSString *srcPNG = [dir URLByAppendingPathComponent:@"source_wide.png"].path;
    MCExpect(WATestWriteTinyPNG(srcPNG, 120, 60), @"Failed to write test PNG");

    // Seed 24 non-favorite stickers so the tray proves it defaults to All (never empty Favorites!) and scrolls.
    NSMutableArray<WAStickerItem *> *seed = [NSMutableArray arrayWithCapacity:24];
    for (NSUInteger i = 0; i < 24; i++) {
        NSString *sid = [NSString stringWithFormat:@"stk-%02lu", (unsigned long)i];
        [seed addObject:[[WAStickerItem alloc] initWithStickerID:sid
                                                      directPath:[NSString stringWithFormat:@"/v/%@.webp", sid]
                                                     mediaKeyB64:@"bWtleQ=="
                                                fileEncSha256B64:sid
                                                   fileSha256B64:[NSString stringWithFormat:@"sha-%02lu", (unsigned long)i]
                                                      fileLength:1024
                                                        mimeType:@"image/webp"
                                                           width:512
                                                          height:512
                                                      isAnimated:(i % 5 == 0)
                                                        favorite:NO
                                                       localPath:(i < 8 ? srcPNG : nil)
                                                      lastUsedMs:now - (int64_t)i * 1000LL]];
    }
    [db upsertStickers:seed];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    mock.autoAck = NO;
    [mock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Davi"];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:nil];
    [shell ensureWindow];
    [shell selectChatWithJID:jid];
    WAFlushStoreChanges();
    shell.composerView.recordingOutputDirectory = [dir URLByAppendingPathComponent:@"ptt"].path;
    shell.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [shell.window orderBack:nil];
    [shell.window layoutIfNeeded];

    // 1. Open full Expression Tray in Stickers mode and verify dimensions + viewport-capped prefetch.
    __block NSUInteger prefetchRequests = 0;
    WAEmojiPickerPopover *picker = [WAEmojiPickerPopover sharedPicker];
    [picker showRelativeToRect:shell.composerView.bounds
                        ofView:shell.composerView
                 preferredEdge:NSRectEdgeMinY
                      stickers:store.stickers
                   initialMode:1
                 onSelectEmoji:^(NSString *emoji) { (void)emoji; }
               onSelectSticker:^(WAStickerItem *st) { [shell sendSticker:st replyTo:nil]; }
              onToggleFavorite:^(WAStickerItem *st) { [shell toggleFavoriteSticker:st]; }
             onRequestDownload:^(WAStickerItem *st) { (void)st; prefetchRequests++; }
               onCreateSticker:^(NSString *path) { [shell createStickerFromFilePath:path replyTo:nil]; }
              onRemoveStickers:^(NSArray<WAStickerItem *> *rem) { [shell removeStickers:rem]; }];
    MCExpect(picker.isShown, @"Expression tray popover must be shown");
    MCExpectEqualInt(picker.activeMode, 1);
    MCExpect(!picker.isEditMode, @"Edit mode must start OFF");
    MCExpect(prefetchRequests <= 16, @"Viewport prefetch must cap batch downloads (got %lu)", (unsigned long)prefetchRequests);

    // Updating stickers while open must keep popover alive and in Stickers mode without crashing.
    [picker updateStickers:store.stickers];
    MCExpect(picker.isShown && picker.activeMode == 1, @"updateStickers must preserve active mode");
    [picker close];
    MCExpect(!picker.isShown, @"close must dismiss Expression tray");

    // 2. Create sticker from 120x60 PNG -> normalized 512x512 PNG sent as is_sticker=YES -> ACK adds to store.stickers!
    [mock resetCommands];
    [shell createStickerFromFilePath:srcPNG replyTo:nil];
    WAFlushStoreChanges();
    NSDictionary *createCmd = nil;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"send_media"] && [cmd[@"is_sticker"] boolValue]) {
            createCmd = cmd;
            break;
        }
    }
    MCExpect(createCmd != nil, @"createStickerFromFilePath: must dispatch send_media with is_sticker=YES");
    NSString *createdPath = createCmd[@"file_path"];
    MCExpect(createdPath.length > 0 && [NSFileManager.defaultManager isReadableFileAtPath:createdPath],
             @"Normalized sticker output file must exist on disk");
    CGImageSourceRef imgSrc = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:createdPath], NULL);
    MCExpect(imgSrc != NULL, @"Normalized sticker file must be readable by ImageIO");
    if (imgSrc) {
        NSDictionary *props = (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(imgSrc, 0, NULL);
        MCExpectEqualInt([props[(__bridge id)kCGImagePropertyPixelWidth] integerValue], 512);
        MCExpectEqualInt([props[(__bridge id)kCGImagePropertyPixelHeight] integerValue], 512);
        CFRelease(imgSrc);
    }

    // Reconcile server ACK for newly created sticker -> must auto-index into store.stickers!
    NSString *reqID = createCmd[@"req_id"];
    WAMediaDescriptor *uploadMeta = [[WAMediaDescriptor alloc] initWithMediaType:@"sticker"
                                                                        mimeType:@"image/webp"
                                                                      directPath:@"/v/t62/created.webp"
                                                                     mediaKeyB64:@"bmV3a2V5"
                                                                fileEncSha256B64:@"NEW_CREATED_ENC"
                                                                   fileSha256B64:@"NEW_CREATED_SHA"
                                                                      fileLength:4096
                                                                           width:512
                                                                          height:512
                                                                     durationSec:0
                                                                        fileName:@"sticker.webp"
                                                                       localPath:nil
                                                                    waveformData:nil];
    [store reconcileOptimisticRequestID:reqID
                        withServerMsgID:@"srv-created-stk-1"
                            timestampMs:now + 5000LL
                                 status:WAMessageStatusSent
                            mediaUpload:uploadMeta];
    WAFlushStoreChanges();
    BOOL foundCreated = NO;
    for (WAStickerItem *st in store.stickers) {
        if ([st.stickerID isEqualToString:@"NEW_CREATED_ENC"]) {
            foundCreated = YES;
            break;
        }
    }
    MCExpect(foundCreated, @"Reconciled created sticker must immediately appear in store.stickers");

    // 3. removeStickers: removes from store and dispatches both unfavorite + remove_recent_sticker!
    WAStickerItem *favToRemove = [seed[0] stickerByUpdatingFavorite:YES];
    [store upsertStickers:@[ favToRemove ]];
    [mock resetCommands];
    [shell removeStickers:@[ favToRemove ]];
    WAFlushStoreChanges();
    BOOL stillPresent = NO;
    for (WAStickerItem *st in store.stickers) {
        if ([st.stickerID isEqualToString:favToRemove.stickerID]) stillPresent = YES;
    }
    MCExpect(!stillPresent, @"removeStickers: must delete sticker from store");
    BOOL sawUnfav = NO, sawRemoveRecent = NO;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"favorite_sticker"] && ![cmd[@"favorite"] boolValue]) sawUnfav = YES;
        if ([cmd[@"cmd"] isEqualToString:@"remove_recent_sticker"]) sawRemoveRecent = YES;
    }
    MCExpect(sawUnfav, @"Removing a favorited sticker must also dispatch favorite_sticker(false)");
    MCExpect(sawRemoveRecent, @"Removing a sticker must dispatch remove_recent_sticker");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#endif
