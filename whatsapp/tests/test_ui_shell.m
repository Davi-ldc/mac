// Headless WAShell integration tests: local-first boot, pairing, quick switcher, privacy blur (Cmd+H vs Shift+Cmd+H),
// markChatRead regressions, occlusion/reclaim restore, and full-window composite pixel verification.
#ifndef MC_RELEASE

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#include <math.h>

#import "app/app.h"
#import "data/db.h"
#import "data/model.h"
#import "data/store.h"
#import "data/sync.h"
#import "mc_image.h"
#import "mc_list.h"
#import "mc_mem.h"
#import "mc_test.h"
#import "media/audio_ptt.h"
#import "mock_sync.h"
#import "ui/chatlist.h"
#import "ui/composer.h"
#import "ui/header.h"
#import "ui/pairing.h"
#import "ui/privacy_blur.h"
#import "ui/qr.h"
#import "ui/shell.h"
#import "ui/switcher.h"
#import "ui/text.h"
#import "ui/theme.h"
#import "ui/timeline.h"
#import "ui/window.h"

#pragma mark - Helpers

@interface WAUITestStoreObserver : NSObject <WAChangeObserver>
@property (nonatomic) NSUInteger deliveryCount;
@property (nonatomic, strong, nullable) WAChange *lastChange;
@end

@implementation WAUITestStoreObserver
- (void)storeChanged:(WAChange *)change {
    _deliveryCount++;
    _lastChange = change;
}
@end

@interface WATestSpyProtocolClient : WAMockProtocolClient
@property (nonatomic, readonly) NSMutableArray<NSDictionary<NSString *, id> *> *appStateCalls;
@property (nonatomic, readonly) NSMutableArray<NSString *> *presenceSubscriptions;
@end

@implementation WATestSpyProtocolClient

- (instancetype)initWithStore:(WAStore *)store {
    if (!(self = [super initWithStore:store])) return nil;
    _appStateCalls = [NSMutableArray new];
    _presenceSubscriptions = [NSMutableArray new];
    return self;
}

- (void)pinChat:(NSString *)chatJID pinned:(BOOL)pinned {
    [super pinChat:chatJID pinned:pinned];
    [_appStateCalls addObject:@{ @"op": @"pin", @"jid": chatJID ?: @"", @"val": @(pinned) }];
}

- (void)muteChat:(NSString *)chatJID muted:(BOOL)muted {
    [super muteChat:chatJID muted:muted];
    [_appStateCalls addObject:@{ @"op": @"mute", @"jid": chatJID ?: @"", @"val": @(muted) }];
}

- (void)archiveChat:(NSString *)chatJID archived:(BOOL)archived {
    [super archiveChat:chatJID archived:archived];
    [_appStateCalls addObject:@{ @"op": @"archive", @"jid": chatJID ?: @"", @"val": @(archived) }];
}

- (void)subscribePresenceForJID:(NSString *)jid {
    [super subscribePresenceForJID:jid];
    if (jid.length) [_presenceSubscriptions addObject:jid];
}

@end

static NSUInteger WACountBrightPixels(NSBitmapImageRep *rep, NSInteger x0, NSInteger y0, NSInteger x1, NSInteger y1) {
    NSUInteger count = 0;
    NSInteger w = rep.pixelsWide;
    NSInteger h = rep.pixelsHigh;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > w) x1 = w;
    if (y1 > h) y1 = h;
    for (NSInteger y = y0; y < y1; y += 2) {
        for (NSInteger x = x0; x < x1; x += 2) {
            NSUInteger px[4] = {0};
            [rep getPixel:px atX:x y:y];
            if (px[0] > 45 || px[1] > 45 || px[2] > 45) {
                count++;
            }
        }
    }
    return count;
}

#pragma mark - 1. WAShell Pairing QR View & Phone Pair Code

MC_TEST(UIRender_ShellPairingQRAndPhonePairCode) {
    WAStore *store = [[WAStore alloc] initWithDatabase:nil];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAAudioPTTPlayer *audio = [WAAudioPTTPlayer new];
    audio.dryRunMode = YES;
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:audio];

    [shell ensureWindow];
    MCExpect(shell.showingPairingView, @"Empty unauthenticated shell must show Pairing view");
    MCExpect(shell.pairingView != nil, @"pairingView must be instantiated");

    NSString *qr = @"2@LiveQRPayloadABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+/0123456789=="
                   @",abcdef0123456789abcdef0123456789abcdef0123456789=="
                   @",PubKey0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ=="
                   @",IdKey0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ==";
    [mock simulateConnectionState:WAConnectionQR qrCode:qr selfJID:nil pushName:nil];
    WAFlushStoreChanges();

    MCExpect(shell.pairingView.qrMatrix != nil, @"Pairing view should generate QR matrix on qr state");
    MCExpect(shell.pairingView.qrMatrix.size >= 45, @"Expected realistic QR matrix size, got %ld",
             (long)shell.pairingView.qrMatrix.size);

    [shell requestPairPhone:@"+15551234567"];
    WAFlushStoreChanges();
    MCExpect(store.pairCode.length > 0, @"Store should receive phone pair code");

    [shell closeWindowReleasingViews];
}

#pragma mark - 2. WAShell Local-First Cold Boot (< 50 ms) Before Network

MC_TEST(UIRender_ShellLocalFirstBootUnder50ms) {
    NSURL *dir = MCTestMakeTempDir(@"local-boot");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"local.sqlite"];

    WADatabase *seedDB = [WADatabase databaseAtURL:dbURL];
    NSMutableArray<WAChat *> *chats = [NSMutableArray arrayWithCapacity:30];
    NSMutableArray<WAMessage *> *msgs = [NSMutableArray arrayWithCapacity:30];
    NSString *activeJID = @"15550000000@s.whatsapp.net";
    for (NSUInteger i = 0; i < 30; i++) {
        NSString *jid = [NSString stringWithFormat:@"1555000%04lu@s.whatsapp.net", (unsigned long)i];
        int64_t ts = 1760000000000LL + (int64_t)(30 - i) * 5000LL;
        [chats addObject:WATestMakeChat(jid, [NSString stringWithFormat:@"Local Chat %lu", (unsigned long)i],
                                        NO, ts, (i == 0 ? 2 : 0), (i == 0), NO, NO, nil)];
        [msgs addObject:WATestMakeMessage([NSString stringWithFormat:@"lm-%lu", (unsigned long)i],
                                          activeJID, (i % 2 == 0), ts,
                                          [NSString stringWithFormat:@"Cached local message #%lu", (unsigned long)i],
                                          WAMessageStatusRead)];
    }
    [seedDB upsertChats:chats];
    [seedDB upsertMessages:msgs isHistorySync:YES];
    [seedDB setKV:activeJID forKey:@"last_active_chat_jid"];
    [seedDB close];

    double t0 = MCTestMonotonicMs();
    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAAudioPTTPlayer *audio = [WAAudioPTTPlayer new];
    audio.dryRunMode = YES;
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:audio];
    [shell ensureWindow];
    [shell.window.contentView layoutSubtreeIfNeeded];
    [shell.window.contentView displayIfNeeded];
    double elapsedMs = MCTestMonotonicMs() - t0;

    MCExpectEqualInt(store.connectionState, WAConnectionDisconnected);
    MCExpect(!shell.showingPairingView, @"Local-first boot with cached chats must bypass Pairing view");
    MCExpectEqualInt(shell.chatListView.displayedChats.count, 30);
    MCExpectEqualInt(shell.timelineView.displayedMessages.count, 30);
    MCExpect(elapsedMs < 50.0, @"Local-first boot exceeded 50 ms budget: %.2f ms", elapsedMs);

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 3. Quick Switcher Cmd+K, Arrow/Return/Esc & CapsLock Modifiers

MC_TEST(UIRender_QuickSwitcherCmdKNavigationAndCapsLock) {
    NSURL *dir = MCTestMakeTempDir(@"switcher-ui");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"sw.sqlite"]];
    WAChat *c0 = WATestMakeChat(@"15559000001@s.whatsapp.net", @"First", NO, 1760000030000LL, 0, NO, NO, NO, nil);
    WAChat *c1 = WATestMakeChat(@"15559000002@s.whatsapp.net", @"Second", NO, 1760000020000LL, 0, NO, NO, NO, nil);
    WAChat *c2 = WATestMakeChat(@"15559000003@s.whatsapp.net", @"Third", NO, 1760000010000LL, 0, NO, NO, NO, nil);
    [db upsertChats:@[ c0, c1, c2 ]];
    [db setKV:c0.jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window.contentView layoutSubtreeIfNeeded];

    // Cmd+K WITH CapsLock engaged (uppercase "K") must still open Quick Switcher!
    NSEvent *cmdKCaps = MCTestMakeKeyEvent(@"K", @"K",
                                           NSEventModifierFlagCommand | NSEventModifierFlagCapsLock,
                                           40);
    MCExpect([shell.window handleKeyEvent:cmdKCaps], @"Cmd+K with CapsLock was not handled");
    MCExpect(shell.quickSwitcherOverlay != nil && shell.quickSwitcherOverlay.isPresented,
             @"Quick Switcher should be presented after Cmd+K");

    // Down arrow + Return switches from First -> Second and dismisses overlay
    unichar downChar = NSDownArrowFunctionKey;
    NSString *downStr = [NSString stringWithCharacters:&downChar length:1];
    NSEvent *downEvt = MCTestMakeKeyEvent(downStr, downStr,
                                          NSEventModifierFlagNumericPad | NSEventModifierFlagFunction,
                                          125);
    MCExpect([shell.window handleKeyEvent:downEvt], @"Down arrow should be consumed by Quick Switcher");

    NSEvent *retEvt = MCTestMakeKeyEvent(@"\r", @"\r", 0, 36);
    MCExpect([shell.window handleKeyEvent:retEvt], @"Return should be consumed by Quick Switcher");
    WAFlushStoreChanges();

    MCExpect(!shell.quickSwitcherOverlay.isPresented, @"Quick Switcher should dismiss on Return");
    MCExpectEqualStr(store.activeChatJID, c1.jid);

    // Re-open with Cmd+K, then dismiss with Escape
    MCExpect([shell.window handleKeyEvent:cmdKCaps], @"Second Cmd+K failed");
    MCExpect(shell.quickSwitcherOverlay.isPresented, @"Quick Switcher should reopen");
    NSEvent *escEvt = MCTestMakeKeyEvent(@"\x1b", @"\x1b", 0, 53);
    MCExpect([shell.window handleKeyEvent:escEvt], @"Escape should be consumed by Quick Switcher");
    MCExpect(!shell.quickSwitcherOverlay.isPresented, @"Quick Switcher should dismiss on Escape");

    // Cmd+F WITH CapsLock must be handled cleanly (and uncollapse sidebar if collapsed)
    NSEvent *cmdBackslash = MCTestMakeKeyEvent(@"\\", @"\\", NSEventModifierFlagCommand, 42);
    MCExpect([shell.window handleKeyEvent:cmdBackslash], @"Cmd+\\ should toggle sidebar");
    MCExpect(shell.sidebarCollapsed, @"Sidebar should be collapsed");

    NSEvent *cmdFCaps = MCTestMakeKeyEvent(@"F", @"F",
                                           NSEventModifierFlagCommand | NSEventModifierFlagCapsLock,
                                           3);
    MCExpect([shell.window handleKeyEvent:cmdFCaps], @"Cmd+F with CapsLock was not handled");
    MCExpect(!shell.sidebarCollapsed, @"Cmd+F should expand collapsed sidebar");

    // Cmd+3 jumps directly to index 2 (Third), Cmd+[ moves back to Second
    NSEvent *cmd3 = MCTestMakeKeyEvent(@"3", @"3", NSEventModifierFlagCommand, 20);
    MCExpect([shell.window handleKeyEvent:cmd3], @"Cmd+3 not handled");
    MCExpectEqualStr(store.activeChatJID, c2.jid);

    NSEvent *cmdPrev = MCTestMakeKeyEvent(@"[", @"[", NSEventModifierFlagCommand, 33);
    MCExpect([shell.window handleKeyEvent:cmdPrev], @"Cmd+[ not handled");
    MCExpectEqualStr(store.activeChatJID, c1.jid);

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 4. Memory-Reclaiming Window Close & Background Message Arrival

MC_TEST(UIRender_ShellCloseReleasingViewsAndBackgroundReceiving) {
    NSURL *dir = MCTestMakeTempDir(@"close-reclaim");
    NSString *avatarPath = [dir.path stringByAppendingPathComponent:@"av.jpg"];
    MCExpect(MCTestWriteSampleJPEG(avatarPath, 128, 128, 37, 211, 102), @"Failed creating avatar JPEG");

    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"reclaim.sqlite"]];
    NSString *jid = @"15552223333@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Lucas", NO, 1760000010000LL, 0, NO, NO, NO, avatarPath) ]];
    [db upsertMessages:@[ WATestMakeMessage(@"r-1", jid, NO, 1760000010000LL, @"Before close", WAMessageStatusRead) ]
         isHistorySync:NO];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAAudioPTTPlayer *audio = [WAAudioPTTPlayer new];
    audio.dryRunMode = YES;
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:audio];
    [shell ensureWindow];
    [shell.window.contentView layoutSubtreeIfNeeded];
    [shell.window.contentView displayIfNeeded];

    __block BOOL avatarLoaded = NO;
    [[MCImageCache sharedCache] loadImageAtPath:avatarPath maxPixelSize:72 completion:^(CGImageRef _Nullable image) {
        avatarLoaded = (image != NULL);
    }];
    MCExpect(MCTestWaitUntil(1.0, ^{ return avatarLoaded; }), @"Avatar failed to load");
    MCExpect(MCImageCache.sharedCache.liveImageCount > 0, @"Expected live cached image before close");

    [shell closeWindowReleasingViews];
    MCExpect(shell.window == nil, @"Window must be released");
    MCExpect(shell.chatListView == nil, @"chatListView must be released");
    MCExpect(shell.timelineView == nil, @"timelineView must be released");
    MCExpect(shell.composerView == nil, @"composerView must be released");
    MCExpect(shell.headerView == nil, @"headerView must be released");
    MCExpectEqualInt(MCImageCache.sharedCache.liveImageCount, 0);
    MCExpectEqualInt(WATextMeasureEngine.sharedEngine.cacheEntryCount, 0);
    MCExpect(shell.store == store && shell.protocolClient == mock, @"Store & protocol must stay alive while closed");

    WAMessage *bgMsg = WATestMakeMessage(@"r-bg-2", jid, NO, 1760000020000LL, @"Arrived while closed!", WAMessageStatusDelivered);
    [mock simulateIncomingMessage:bgMsg];
    WAFlushStoreChanges();

    MCExpectEqualInt(store.totalUnreadCount, 1);
    MCExpectEqualStr([store chatWithJID:jid].lastMessagePreview, @"Arrived while closed!");

    [shell ensureWindow];
    MCExpect(shell.window != nil, @"Window should reopen cleanly");
    MCExpectEqualInt(shell.timelineView.displayedMessages.count, 2);
    MCExpectEqualStr(shell.timelineView.displayedMessages.lastObject.msgID, @"r-bg-2");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 5. Pairing Mode Rules, Compact Layout & Downloaded Video Card

MC_TEST(UIRender_PairingModeRulesCompactLayoutAndVideoCard) {
    NSURL *dir = MCTestMakeTempDir(@"pairing-video");
    NSString *fakeMP4 = [dir.path stringByAppendingPathComponent:@"clip.mp4"];
    [[NSData dataWithBytes:"ftypisom" length:8] writeToFile:fakeMP4 atomically:YES];

    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"pv.sqlite"]];
    NSString *jid = @"15555050001@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Media Friend", NO, 1760000010000LL, 0, NO, NO, NO, nil) ]];
    WAMediaDescriptor *vidMedia = [[WAMediaDescriptor alloc] initWithMediaType:@"video"
                                                                    mimeType:@"video/mp4"
                                                                  directPath:nil
                                                                 mediaKeyB64:nil
                                                            fileEncSha256B64:nil
                                                               fileSha256B64:nil
                                                                  fileLength:2048000
                                                                       width:640
                                                                      height:360
                                                                 durationSec:42
                                                                    fileName:@"clip.mp4"
                                                                   localPath:fakeMP4
                                                                waveformData:nil];
    WAMessage *vidMsg = [[WAMessage alloc] initWithMsgID:@"vid-1" chatJID:jid senderJID:jid senderName:@"Media Friend"
                                                  fromMe:NO timestampMs:1760000010000LL kind:WAMessageKindVideo
                                                  status:WAMessageStatusDelivered text:nil caption:@"Watch this"
                                               replyToID:nil replySenderName:nil replyPreview:nil
                                                   media:vidMedia reactions:nil edited:NO localReqID:nil];
    [db upsertMessages:@[ vidMsg ] isHistorySync:NO];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    [[MCImageCache sharedCache] evictAll];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 760.0, 520.0) display:NO];
    [shell.window.contentView layoutSubtreeIfNeeded];
    [shell.window.contentView displayIfNeeded];
    MCTestPumpRunLoop(0.02);

    // Downloaded video must NOT be submitted to MCImageCache (ImageIO cannot decode MP4).
    MCExpect(!shell.showingPairingView, @"Cached chat when Disconnected should show chat view");
    MCExpectEqualInt(MCImageCache.sharedCache.liveImageCount, 0);

    // Transition to WAConnectionQR MUST show pairing mode EVEN WHEN cached chats exist.
    [mock simulateConnectionState:WAConnectionQR qrCode:@"2@ReauthQRPayload0123456789" selfJID:nil pushName:nil];
    WAFlushStoreChanges();
    MCExpect(shell.showingPairingView, @"QR state must show pairing mode even with cached chats");

    // Sidebar hiding is disallowed during pairing mode.
    [shell toggleSidebar];
    MCExpect(!shell.sidebarCollapsed, @"Sidebar must not hide while pairing mode is active");

    // Compact 760x520 window with phone input + pair code must lay out & draw cleanly.
    [shell requestPairPhone:@"+15550009999"];
    WAFlushStoreChanges();
    [shell.window.contentView layoutSubtreeIfNeeded];
    [shell.pairingView displayIfNeeded];
    MCExpect(NSHeight(shell.pairingView.frame) <= 520.0, @"Pairing view should fit minSize height");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);

    // Empty store in WAConnectionConnected must stay in pairing mode until chats sync in.
    WAStore *emptyStore = [[WAStore alloc] initWithDatabase:nil];
    WAMockProtocolClient *emptyMock = [[WAMockProtocolClient alloc] initWithStore:emptyStore];
    WAShell *emptyShell = [[WAShell alloc] initWithStore:emptyStore protocolClient:emptyMock audioPlayer:[WAAudioPTTPlayer new]];
    [emptyShell ensureWindow];
    [emptyMock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Me"];
    WAFlushStoreChanges();
    MCExpect(emptyShell.showingPairingView, @"Connected store with 0 chats must keep pairing/syncing screen visible");
    [emptyShell closeWindowReleasingViews];
}

#pragma mark - 6. Group mark_read, App-State Sync, Delete-for-Me, Focus Tracking & External Logout

MC_TEST(UIRender_GroupMarkReadAppStateSyncDeleteForMeFocusAndLogout) {
    NSURL *dir = MCTestMakeTempDir(@"shell-sync");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"ss.sqlite"]];
    NSString *groupJID = @"1203630000999@g.us";
    NSString *dmJID = @"15556060001@s.whatsapp.net";
    NSString *aliceJID = @"15556060010@s.whatsapp.net";
    NSString *bobJID = @"15556060020@s.whatsapp.net";

    [db upsertChats:@[
        WATestMakeChat(groupJID, @"Eng Team", YES, 1760000030000LL, 3, NO, NO, NO, nil),
        WATestMakeChat(dmJID, @"Direct Pal", NO, 1760000020000LL, 0, NO, NO, NO, nil),
    ]];
    WAMessage *gm1 = [[WAMessage alloc] initWithMsgID:@"gm-1" chatJID:groupJID senderJID:aliceJID senderName:@"Alice"
                                               fromMe:NO timestampMs:1760000010000LL kind:WAMessageKindText
                                               status:WAMessageStatusDelivered text:@"Hi from Alice 1" caption:nil
                                            replyToID:nil replySenderName:nil replyPreview:nil
                                                media:nil reactions:nil edited:NO localReqID:nil];
    WAMessage *gm2 = [[WAMessage alloc] initWithMsgID:@"gm-2" chatJID:groupJID senderJID:bobJID senderName:@"Bob"
                                               fromMe:NO timestampMs:1760000020000LL kind:WAMessageKindText
                                               status:WAMessageStatusDelivered text:@"Hi from Bob" caption:nil
                                            replyToID:nil replySenderName:nil replyPreview:nil
                                                media:nil reactions:nil edited:NO localReqID:nil];
    WAMessage *gm3 = [[WAMessage alloc] initWithMsgID:@"gm-3" chatJID:groupJID senderJID:aliceJID senderName:@"Alice"
                                               fromMe:NO timestampMs:1760000030000LL kind:WAMessageKindText
                                               status:WAMessageStatusDelivered text:@"Hi from Alice 2" caption:nil
                                            replyToID:nil replySenderName:nil replyPreview:nil
                                                media:nil reactions:nil edited:NO localReqID:nil];
    WAMessage *dm1 = WATestMakeMessage(@"dm-1", dmJID, NO, 1760000020000LL, @"Direct message", WAMessageStatusRead);
    [db upsertMessages:@[ gm1, gm2, gm3, dm1 ] isHistorySync:NO];
    [db setKV:groupJID forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WATestSpyProtocolClient *spy = [[WATestSpyProtocolClient alloc] initWithStore:store];
    spy.autoAck = NO;
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:spy audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [spy simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Me"];
    WAFlushStoreChanges();

    // 1. Group markChatRead must batch by distinct senderJID (one call for Alice, one for Bob).
    [spy resetCommands];
    [shell markChatRead:groupJID];
    WAFlushStoreChanges();

    NSMutableDictionary<NSString *, NSArray<NSString *> *> *readBySender = [NSMutableDictionary new];
    for (NSDictionary *cmd in spy.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"mark_read"]) {
            readBySender[cmd[@"sender_jid"]] = cmd[@"msg_ids"];
        }
    }
    MCExpectEqualInt(readBySender.count, 2);
    MCExpectEqualInt(readBySender[aliceJID].count, 2);
    MCExpectEqualInt(readBySender[bobJID].count, 1);
    MCExpectEqualStr(readBySender[bobJID][0], @"gm-2");

    // Repeated markChatRead emits zero duplicate mark_read commands.
    [spy resetCommands];
    [shell markChatRead:groupJID];
    NSUInteger dupReads = 0;
    for (NSDictionary *cmd in spy.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"mark_read"]) dupReads++;
    }
    MCExpectEqualInt(dupReads, 0);

    // 2. Pin / Mute / Archive forward to protocol client app-state sync.
    [shell togglePinChat:dmJID];
    [shell toggleMuteChat:dmJID];
    [shell toggleArchiveChat:dmJID];
    MCExpectEqualInt(spy.appStateCalls.count, 3);
    MCExpectEqualStr(spy.appStateCalls[0][@"op"], @"pin");
    MCExpectEqualStr(spy.appStateCalls[1][@"op"], @"mute");
    MCExpectEqualStr(spy.appStateCalls[2][@"op"], @"archive");

    // 3. Selecting 1:1 DM subscribes to presence; selecting group does NOT.
    [spy.presenceSubscriptions removeAllObjects];
    [shell selectChatWithJID:groupJID];
    MCExpectEqualInt(spy.presenceSubscriptions.count, 0);
    [shell selectChatWithJID:dmJID];
    MCExpectEqualInt(spy.presenceSubscriptions.count, 1);
    MCExpectEqualStr(spy.presenceSubscriptions[0], dmJID);

    // 4. Delete for Me removes message locally instead of revoking it.
    [shell selectChatWithJID:groupJID];
    WAFlushStoreChanges();
    MCExpectEqualInt(store.activeMessages.count, 3);
    [shell deleteMessage:gm2 forEveryone:NO];
    WAFlushStoreChanges();
    MCExpectEqualInt(store.activeMessages.count, 2);
    for (WAMessage *m in store.activeMessages) {
        MCExpect(![m.msgID isEqualToString:@"gm-2"], @"Deleted-for-me message must be removed locally");
    }

    // 5. Window focus delegate updates store.activeChatVisible accurately.
    MCExpect(store.activeChatVisible, @"Window should start activeChatVisible == YES");
    [shell windowDidResignKey:[NSNotification notificationWithName:NSWindowDidResignKeyNotification object:shell.window]];
    MCExpect(!store.activeChatVisible, @"Resign key must set activeChatVisible == NO");
    [shell windowDidBecomeKey:[NSNotification notificationWithName:NSWindowDidBecomeKeyNotification object:shell.window]];
    MCExpect(store.activeChatVisible, @"Become key must set activeChatVisible == YES");
    [shell windowDidMiniaturize:[NSNotification notificationWithName:NSWindowDidMiniaturizeNotification object:shell.window]];
    MCExpect(!store.activeChatVisible, @"Miniaturize must set activeChatVisible == NO");

    // 6. External logout dismisses Quick Switcher, clears caches, and enters pairing mode.
    [shell openQuickSwitcher];
    MCExpect(shell.quickSwitcherOverlay.isPresented, @"Quick Switcher should open");
    [store clearAllDataForLogout];
    if (spy.onExternalLogout) spy.onExternalLogout();
    WAFlushStoreChanges();
    MCExpect(!shell.quickSwitcherOverlay.isPresented, @"External logout must dismiss Quick Switcher");
    MCExpectEqualInt(MCImageCache.sharedCache.liveImageCount, 0);
    MCExpect(shell.showingPairingView, @"External logout must switch to pairing mode");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 7. Full-Window Centered Pairing & Shift+Cmd+H Privacy Blur Over Conversation Only

MC_TEST(UIRender_PairingFullWindowCenteredAndPrivacyBlurShiftCmdH) {
    // 1. Pairing view spans the full window width (centered card, empty sidebar hidden).
    WAStore *emptyStore = [[WAStore alloc] initWithDatabase:nil];
    WAMockProtocolClient *emptyMock = [[WAMockProtocolClient alloc] initWithStore:emptyStore];
    WAShell *pairShell = [[WAShell alloc] initWithStore:emptyStore
                                         protocolClient:emptyMock
                                            audioPlayer:[WAAudioPTTPlayer new]];
    [pairShell ensureWindow];
    [pairShell.window setFrame:NSMakeRect(0.0, 0.0, 1040.0, 680.0) display:NO];
    [pairShell.window.contentView layoutSubtreeIfNeeded];
    MCExpect(pairShell.showingPairingView, @"Empty store must show pairing mode");
    MCExpect(NSEqualRects(pairShell.pairingView.frame, pairShell.window.contentView.bounds),
             @"Pairing view must fill full window bounds so card is centered (got %@ vs %@)",
             NSStringFromRect(pairShell.pairingView.frame),
             NSStringFromRect(pairShell.window.contentView.bounds));

    // Shift+Cmd+H is a no-op during pairing mode.
    NSEvent *shiftCmdH = MCTestMakeKeyEvent(@"H", @"H", NSEventModifierFlagCommand | NSEventModifierFlagShift, 4);
    MCExpect([pairShell.window handleKeyEvent:shiftCmdH], @"Shift+Cmd+H should be handled by WAWindow");
    MCExpect(!pairShell.privacyBlurEnabled && pairShell.privacyBlurView == nil,
             @"Privacy blur must stay disabled during pairing mode");
    [pairShell closeWindowReleasingViews];

    // 2. In an active chat, Shift+Cmd+H toggles blur strictly over timelineView (never covering composerView or headerView).
    NSURL *dir = MCTestMakeTempDir(@"privacy-blur");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"pb.sqlite"]];
    NSString *jid = @"15557070001@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Secret Chat", NO, 1760000010000LL, 0, NO, NO, NO, nil) ]];
    [db upsertMessages:@[
        WATestMakeMessage(@"pb-1", jid, NO, 1760000010000LL, @"Confidential message text", WAMessageStatusRead),
    ] isHistorySync:NO];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1040.0, 680.0) display:NO];
    [shell.window.contentView layoutSubtreeIfNeeded];

    MCExpect(!shell.showingPairingView, @"Cached chat should show conversation view");
    MCExpect(!shell.privacyBlurEnabled && shell.privacyBlurView == nil, @"Privacy blur should start off with zero overlay view");

    // Toggle ON via Shift+Cmd+H with CapsLock active.
    NSEvent *shiftCmdHCaps = MCTestMakeKeyEvent(@"h", @"H",
                                                NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagCapsLock,
                                                4);
    MCExpect([shell.window handleKeyEvent:shiftCmdHCaps], @"Shift+Cmd+H with CapsLock must toggle privacy blur");
    MCExpect(shell.privacyBlurEnabled, @"Privacy blur should be enabled");
    MCExpect(shell.privacyBlurView != nil && !shell.privacyBlurView.hidden, @"Privacy blur overlay must be visible");
    MCExpect(NSEqualRects(shell.privacyBlurView.frame, shell.timelineView.frame),
             @"Privacy blur must exactly cover timelineView");
    MCExpect(!NSIntersectsRect(shell.privacyBlurView.frame, shell.headerView.frame),
             @"Privacy blur must NEVER overlap headerView");

    // Verify z-order: timelineView < privacyBlurView < composerView (composer stays crisp & interactive above blur).
    NSArray<NSView *> *siblings = shell.window.contentView.subviews;
    NSUInteger tlIdx = [siblings indexOfObject:shell.timelineView];
    NSUInteger blurIdx = [siblings indexOfObject:shell.privacyBlurView];
    NSUInteger hdrIdx = [siblings indexOfObject:shell.headerView];
    NSUInteger compIdx = [siblings indexOfObject:shell.composerView];
    MCExpect(tlIdx != NSNotFound && blurIdx != NSNotFound && hdrIdx != NSNotFound && compIdx != NSNotFound &&
             tlIdx < blurIdx && blurIdx < hdrIdx && blurIdx < compIdx,
             @"Expected timelineView (%lu) < privacyBlurView (%lu) < headerView (%lu) & composerView (%lu)",
             (unsigned long)tlIdx, (unsigned long)blurIdx, (unsigned long)hdrIdx, (unsigned long)compIdx);

    // Growing the composer vertically must grow timelineView.composerBottomInset while keeping blur below composer.
    CGFloat initialInset = shell.timelineView.composerBottomInset;
    [shell.composerView setDraftText:@"Line 1\nLine 2\nLine 3\nLine 4\nLine 5" forChatJID:jid];
    [shell.window.contentView layoutSubtreeIfNeeded];
    MCExpect(NSEqualRects(shell.privacyBlurView.frame, shell.timelineView.frame),
             @"Privacy blur frame must track timelineView as composer grows");
    MCExpect(shell.timelineView.composerBottomInset > initialInset + 20.0,
             @"Timeline composerBottomInset must grow in lockstep with expanded composer");

    [shell.privacyBlurView displayIfNeeded];

    // Closing window drops the overlay view; reopening preserves privacyBlurEnabled so messages never flash.
    [shell closeWindowReleasingViews];
    MCExpect(shell.privacyBlurView == nil, @"Window close must release privacyBlurView");
    MCExpect(shell.privacyBlurEnabled, @"privacyBlurEnabled state should persist across window reopen");
    [shell ensureWindow];
    MCExpect(shell.privacyBlurView != nil && !shell.privacyBlurView.hidden,
             @"Reopening window with privacy blur enabled must restore blur before showing messages");

    // Toggle OFF via Shift+Cmd+H releases the overlay view completely.
    MCExpect([shell.window handleKeyEvent:shiftCmdH], @"Second Shift+Cmd+H must toggle privacy blur off");
    MCExpect(!shell.privacyBlurEnabled && shell.privacyBlurView == nil,
             @"Toggling privacy blur off must remove and release overlay view");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 8. Pairing Disconnect / QR Timeout Shows Retry Button & Dispatches Reconnect

MC_TEST(UIRender_PairingRetryButtonAndReconnectRecovery) {
    WAStore *store = [[WAStore alloc] initWithDatabase:nil];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store
                                     protocolClient:mock
                                        audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 960.0, 640.0) display:NO];
    [shell.window.contentView layoutSubtreeIfNeeded];

    [store setConnectionState:WAConnectionConnecting qrCode:nil pairCode:nil selfJID:nil pushName:nil statusMessage:@"Connecting..."];
    WAFlushStoreChanges();
    MCExpect(!shell.pairingView.showingRetryButton, @"Connecting state must not show retry button");

    [store setConnectionState:WAConnectionDisconnected
                       qrCode:nil
                     pairCode:nil
                      selfJID:nil
                     pushName:nil
                statusMessage:@"connect for qr: failed to dial whatsapp web websocket: i/o timeout"];
    WAFlushStoreChanges();
    [shell.pairingView displayIfNeeded];
    MCExpect(shell.pairingView.showingRetryButton, @"Dial failure must surface clickable Retry button");

    [mock resetCommands];
    [shell.pairingView triggerRetry];
    WAFlushStoreChanges();
    MCExpectEqualInt(mock.recordedCommands.count, 1);
    MCExpectEqualStr(mock.recordedCommands.firstObject[@"cmd"], @"reconnect");
    MCExpectEqualInt(store.connectionState, WAConnectionConnecting);
    MCExpect(!shell.pairingView.showingRetryButton, @"Triggering retry should hide retry button while reconnecting");

    [store setConnectionState:WAConnectionDisconnected qrCode:nil pairCode:nil selfJID:nil pushName:nil statusMessage:@"qr_timeout"];
    WAFlushStoreChanges();
    MCExpect(shell.pairingView.showingRetryButton, @"qr_timeout must surface Refresh QR button");

    [mock simulateConnectionState:WAConnectionQR qrCode:@"2@RetryRecoveredQRPayload0123456789" selfJID:nil pushName:nil];
    WAFlushStoreChanges();
    MCExpect(!shell.pairingView.showingRetryButton, @"Receiving QR code must hide Retry button");
    MCExpect(shell.pairingView.qrMatrix != nil, @"QR matrix should render after recovery");

    [shell closeWindowReleasingViews];
}

#pragma mark - 9. markChatRead 3-Bug Regression Suite

MC_TEST(UIRender_MarkChatReadThreeBugRegressions) {
    NSURL *dir = MCTestMakeTempDir(@"mark-read-3bugs");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"mr.sqlite"];
    WADatabase *seedDB = [WADatabase databaseAtURL:dbURL];

    // Seed 60 chats: top 50 have 0 unread; chat #55 (below top-50 boot window) has 4 unread!
    NSString *belowTop50JID = @"15559100055@s.whatsapp.net";
    NSString *evictedGroupJID = @"120363000555@g.us";
    NSString *offlineJID = @"15559100001@s.whatsapp.net";
    NSString *aliceJID = @"15559100101@s.whatsapp.net";
    NSString *bobJID = @"15559100102@s.whatsapp.net";

    NSMutableArray<WAChat *> *chats = [NSMutableArray arrayWithCapacity:62];
    for (NSUInteger i = 0; i < 60; i++) {
        NSString *jid = [NSString stringWithFormat:@"1555910%04lu@s.whatsapp.net", (unsigned long)i];
        int64_t ts = 1760000000000LL + (int64_t)(60 - i) * 1000LL;
        NSInteger unread = (i == 55) ? 4 : (i == 1 ? 2 : 0);
        [chats addObject:WATestMakeChat(jid, [NSString stringWithFormat:@"Peer %02lu", (unsigned long)i],
                                        NO, ts, unread, NO, NO, NO, nil)];
    }
    [chats addObject:WATestMakeChat(evictedGroupJID, @"LRU Group", YES, 1760000090000LL, 3, NO, NO, NO, nil)];
    [seedDB upsertChats:chats];

    // Messages for LRU-evicted group (2 distinct senders) and offline chat.
    WAMessage *g1 = [[WAMessage alloc] initWithMsgID:@"ev-g1" chatJID:evictedGroupJID senderJID:aliceJID senderName:@"Alice"
                                              fromMe:NO timestampMs:1760000090001LL kind:WAMessageKindText
                                              status:WAMessageStatusDelivered text:@"Group msg 1" caption:nil
                                           replyToID:nil replySenderName:nil replyPreview:nil
                                               media:nil reactions:nil edited:NO localReqID:nil];
    WAMessage *g2 = [[WAMessage alloc] initWithMsgID:@"ev-g2" chatJID:evictedGroupJID senderJID:bobJID senderName:@"Bob"
                                              fromMe:NO timestampMs:1760000090002LL kind:WAMessageKindText
                                              status:WAMessageStatusDelivered text:@"Group msg 2" caption:nil
                                           replyToID:nil replySenderName:nil replyPreview:nil
                                               media:nil reactions:nil edited:NO localReqID:nil];
    WAMessage *g3 = [[WAMessage alloc] initWithMsgID:@"ev-g3" chatJID:evictedGroupJID senderJID:aliceJID senderName:@"Alice"
                                              fromMe:NO timestampMs:1760000090003LL kind:WAMessageKindText
                                              status:WAMessageStatusDelivered text:@"Group msg 3" caption:nil
                                           replyToID:nil replySenderName:nil replyPreview:nil
                                               media:nil reactions:nil edited:NO localReqID:nil];
    WAMessage *off1 = WATestMakeMessage(@"off-1", offlineJID, NO, 1760000059001LL, @"Offline unread 1", WAMessageStatusDelivered);
    WAMessage *off2 = WATestMakeMessage(@"off-2", offlineJID, NO, 1760000059002LL, @"Offline unread 2", WAMessageStatusDelivered);
    [seedDB upsertMessages:@[ g1, g2, g3, off1, off2 ] isHistorySync:YES];
    [seedDB close];

    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];

    // --- Bug 1: Below-top-50 unread chat emits WAChange.chatsChanged and updates totalUnreadCount ---
    MCExpectEqualInt(store.chats.count, 50);
    MCExpectEqualInt(store.totalUnreadCount, 9); // 4 (#55) + 2 (#1) + 3 (LRU Group)

    WAUITestStoreObserver *obs = [WAUITestStoreObserver new];
    [store addObserver:obs];
    WAFlushStoreChanges();
    obs.deliveryCount = 0;
    obs.lastChange = nil;

    [store markChatRead:belowTop50JID];
    WAFlushStoreChanges();
    MCExpectEqualInt(obs.deliveryCount, 1);
    MCExpect(obs.lastChange.chatsChanged, @"Below-top-50 markChatRead must emit chatsChanged");
    MCExpect([obs.lastChange.changedChatJIDs containsObject:belowTop50JID],
             @"changedChatJIDs must include below-top-50 JID");
    MCExpectEqualInt(store.totalUnreadCount, 5); // 2 (#1) + 3 (LRU Group)
    [store removeObserver:obs];

    // --- Bug 3: Offline markChatRead must NOT poison _sentReadIDsByChat / _lastReadTsByChat ---
    MCExpectEqualInt(store.connectionState, WAConnectionDisconnected);
    [mock resetCommands];
    [shell markChatRead:offlineJID];
    WAFlushStoreChanges();
    MCExpectEqualInt([store chatWithJID:offlineJID].unreadCount, 0);
    NSUInteger offlineMarkReads = 0;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"mark_read"]) offlineMarkReads++;
    }
    MCExpectEqualInt(offlineMarkReads, 0);

    // Connect now and markChatRead again: must STILL transmit off-1 & off-2!
    [mock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Me"];
    WAFlushStoreChanges();
    [mock resetCommands];
    [shell markChatRead:offlineJID];
    WAFlushStoreChanges();

    NSMutableSet<NSString *> *transmittedOfflineIDs = [NSMutableSet set];
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"mark_read"] && [cmd[@"chat_jid"] isEqualToString:offlineJID]) {
            [transmittedOfflineIDs addObjectsFromArray:cmd[@"msg_ids"]];
        }
    }
    MCExpect([transmittedOfflineIDs containsObject:@"off-1"] && [transmittedOfflineIDs containsObject:@"off-2"],
             @"Offline markChatRead poisoned dedup maps; expected off-1 & off-2 after reconnect, got %@",
             transmittedOfflineIDs);

    // --- Bug 2: LRU-evicted group chat marked read from sidebar queries SQLite & sends per-sender sender_jid ---
    // Visit 5 other chats so evictedGroupJID is guaranteed outside WAStore's active+2 LRU cache.
    for (NSUInteger i = 2; i < 7; i++) {
        NSString *otherJID = [NSString stringWithFormat:@"1555910%04lu@s.whatsapp.net", (unsigned long)i];
        [shell selectChatWithJID:otherJID];
    }
    WAFlushStoreChanges();
    MCExpect(![store.activeChatJID isEqualToString:evictedGroupJID], @"Group should not be active");

    [mock resetCommands];
    [shell markChatRead:evictedGroupJID];
    WAFlushStoreChanges();

    NSMutableDictionary<NSString *, NSArray<NSString *> *> *groupReadsBySender = [NSMutableDictionary new];
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"mark_read"] && [cmd[@"chat_jid"] isEqualToString:evictedGroupJID]) {
            NSString *sender = cmd[@"sender_jid"];
            MCExpect(sender.length > 0, @"Group mark_read must always include per-sender sender_jid");
            groupReadsBySender[sender] = cmd[@"msg_ids"];
        }
    }
    MCExpectEqualInt(groupReadsBySender.count, 2);
    MCExpectEqualInt(groupReadsBySender[aliceJID].count, 2);
    MCExpectEqualInt(groupReadsBySender[bobJID].count, 1);
    MCExpectEqualStr(groupReadsBySender[bobJID][0], @"ev-g2");
    MCExpectEqualInt(store.totalUnreadCount, 0);

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 10. Occlusion & Memory-Pressure Reclaim Purge

MC_TEST(UIRender_OcclusionAndMemoryPressureReclaimPurge) {
    NSURL *dir = MCTestMakeTempDir(@"reclaim-purge");
    NSString *avatarPath = [dir.path stringByAppendingPathComponent:@"avatar.jpg"];
    NSString *bigMediaPath = [dir.path stringByAppendingPathComponent:@"photo_big.jpg"];
    MCExpect(MCTestWriteSampleJPEG(avatarPath, 96, 96, 37, 211, 102), @"Failed writing avatar JPEG");
    MCExpect(MCTestWriteSampleJPEG(bigMediaPath, 512, 384, 80, 120, 220), @"Failed writing media JPEG");

    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"reclaim.sqlite"]];
    NSString *jid = @"15559200001@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Reclaim Peer", NO, 1760000100000LL, 0, NO, NO, NO, avatarPath) ]];
    NSMutableArray<WAMessage *> *msgs = [NSMutableArray arrayWithCapacity:60];
    for (NSUInteger i = 0; i < 60; i++) {
        [msgs addObject:WATestMakeMessage([NSString stringWithFormat:@"rc-%03lu", (unsigned long)i],
                                          jid, (i % 2 == 0),
                                          1760000000000LL + (int64_t)i * 1000LL,
                                          [NSString stringWithFormat:@"Reclaim test message #%lu", (unsigned long)i],
                                          WAMessageStatusRead)];
    }
    [db upsertMessages:msgs isHistorySync:YES];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window.contentView layoutSubtreeIfNeeded];
    [shell.window.contentView displayIfNeeded];

    // Load older page so activeMessages > 40 and decode both avatar (<=128px) and media (>128px).
    MCExpectEqualInt([store loadOlderMessagesForActiveChat], 20);
    WAFlushStoreChanges();
    MCExpectEqualInt(store.activeMessages.count, 60);
    MCExpect(WATextMeasureEngine.sharedEngine.cacheEntryCount > 0, @"Expected warm CoreText measure cache");

    MCImageCache *imgCache = [MCImageCache sharedCache];
    [imgCache evictAll];
    __block NSUInteger loaded = 0;
    [imgCache loadImageAtPath:avatarPath maxPixelSize:88 completion:^(CGImageRef _Nullable img) {
        if (img) loaded++;
    }];
    [imgCache loadImageAtPath:bigMediaPath maxPixelSize:480 completion:^(CGImageRef _Nullable img) {
        if (img) loaded++;
    }];
    MCExpect(MCTestWaitUntil(2.0, ^BOOL { return loaded == 2; }), @"Failed decoding test images");
    MCExpectEqualInt(imgCache.liveImageCount, 2);

    // 1. Soft reclaim (occlusion/memory-warn): drops >128px media, keeps <=128px avatars, clears CoreText,
    // trims WAStore back to 40, and sends {"cmd":"trim"} to protocol.
    [mock resetCommands];
    [shell.reclaimCoordinator triggerReclaim:MCReclaimLevelSoft];
    WAFlushStoreChanges();

    MCExpect([imgCache cachedImageForPath:bigMediaPath maxPixelSize:480] == NULL,
             @"Soft reclaim must evict >128px media bitmaps");
    MCExpect([imgCache cachedImageForPath:avatarPath maxPixelSize:88] != NULL,
             @"Soft reclaim should keep <=128px avatars warm");
    MCExpectEqualInt(WATextMeasureEngine.sharedEngine.cacheEntryCount, 0);
    MCExpectEqualInt(store.activeMessages.count, 40);
    BOOL sawSoftTrim = NO;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"trim"]) sawSoftTrim = YES;
    }
    MCExpect(sawSoftTrim, @"Soft reclaim must send trim command to protocol client");

    // Re-render cleanly after soft reclaim.
    [shell.window.contentView layoutSubtreeIfNeeded];
    [shell.window.contentView displayIfNeeded];

    // 2. Critical reclaim: evicts ALL MCImageCache entries (including avatars), invalidates CoreText,
    // trims WAStore, sends {"cmd":"trim"}, and re-renders cleanly afterward.
    [mock resetCommands];
    [shell.reclaimCoordinator triggerReclaim:MCReclaimLevelCritical];
    WAFlushStoreChanges();

    MCExpectEqualInt(imgCache.liveImageCount, 0);
    MCExpectEqualInt(WATextMeasureEngine.sharedEngine.cacheEntryCount, 0);
    BOOL sawCriticalTrim = NO;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"trim"]) sawCriticalTrim = YES;
    }
    MCExpect(sawCriticalTrim, @"Critical reclaim must send trim command to protocol client");

    [shell.timelineView reloadActiveChatScrollingToBottom:YES];
    [shell.window.contentView layoutSubtreeIfNeeded];
    [shell.window.contentView displayIfNeeded];
    MCExpectEqualInt(shell.timelineView.displayedMessages.count, 40);
    MCExpect(WATextMeasureEngine.sharedEngine.cacheEntryCount > 0, @"CoreText cache should repopulate on re-render");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 11. Cmd+H vs Cmd+Shift+H & Reconciled WAThemeMetrics

MC_TEST(UIRender_CmdHVsCmdShiftHAndReconciledThemeMetrics) {
    NSURL *dir = MCTestMakeTempDir(@"metrics-shortcuts");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"ms.sqlite"];

    // 1. Verify WAAppDelegate menu bar keeps Hide WhatsApp on Cmd+H and Blur Conversation on Shift+Cmd+H.
    WABootPreload *preload = [WABootPreload startAsyncPreloadWithDatabaseURL:dbURL];
    WAAppDelegate *appDelegate = [[WAAppDelegate alloc] initWithBootPreload:preload];
    (void)[preload waitForStore];
    SEL buildMenuSel = NSSelectorFromString(@"buildMainMenu");
    MCExpect([appDelegate respondsToSelector:buildMenuSel], @"WAAppDelegate should implement buildMainMenu");
    ((void (*)(id, SEL))objc_msgSend)(appDelegate, buildMenuSel);

    NSMenu *mainMenu = NSApp.mainMenu;
    MCExpect(mainMenu != nil, @"NSApp.mainMenu must be built");
    NSMenuItem *hideItem = nil;
    NSMenuItem *blurItem = nil;
    for (NSMenuItem *top in mainMenu.itemArray) {
        for (NSMenuItem *item in top.submenu.itemArray) {
            if ([item.title isEqualToString:@"Hide WhatsApp"]) hideItem = item;
            if ([item.title isEqualToString:@"Blur Conversation"]) blurItem = item;
        }
    }
    MCExpect(hideItem != nil, @"Hide WhatsApp menu item missing");
    MCExpectEqualStr(hideItem.keyEquivalent, @"h");
    MCExpectEqualInt(hideItem.keyEquivalentModifierMask, NSEventModifierFlagCommand);
    MCExpect(hideItem.action == @selector(hide:), @"Hide WhatsApp must keep standard @selector(hide:)");

    MCExpect(blurItem != nil, @"Blur Conversation menu item missing");
    MCExpectEqualStr(blurItem.keyEquivalent.lowercaseString, @"h");
    MCExpectEqualInt(blurItem.keyEquivalentModifierMask, (NSEventModifierFlagCommand | NSEventModifierFlagShift));

    NSApp.mainMenu = nil;
    NSApp.windowsMenu = nil;

    // 2. Verify WAWindow shortcut routing and reconciled live view metrics.
    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    NSString *jid = @"15559300001@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Metrics Chat", NO, 1760000010000LL, 0, NO, NO, NO, nil) ]];
    WAMessage *seed = WATestMakeMessage(@"m-met-1", jid, NO, 1760000010000LL, @"Metric check", WAMessageStatusRead);
    [db upsertMessages:@[ seed ] isHistorySync:NO];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1200.0, 720.0) display:NO];
    [shell.window.contentView layoutSubtreeIfNeeded];

    // Plain Cmd+H must NOT be consumed by WAWindow (stays free for macOS Hide WhatsApp).
    NSEvent *plainCmdH = MCTestMakeKeyEvent(@"h", @"h", NSEventModifierFlagCommand, 4);
    MCExpect(![shell.window handleKeyEvent:plainCmdH], @"Plain Cmd+H must NOT be hijacked by WAWindow");
    MCExpect(!shell.privacyBlurEnabled, @"Plain Cmd+H must NOT toggle privacy blur");

    // Shift+Cmd+H (including with CapsLock) toggles privacy blur and renders the ⇧⌘H pill cleanly.
    NSEvent *shiftCmdHCaps = MCTestMakeKeyEvent(@"h", @"H",
                                                NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagCapsLock,
                                                4);
    MCExpect([shell.window handleKeyEvent:shiftCmdHCaps], @"Shift+Cmd+H with CapsLock must toggle privacy blur");
    MCExpect(shell.privacyBlurEnabled && shell.privacyBlurOverlay != nil, @"Privacy blur overlay should be active");
    NSBitmapImageRep *blurRep = [shell.privacyBlurOverlay bitmapImageRepForCachingDisplayInRect:shell.privacyBlurOverlay.bounds];
    MCExpect(blurRep != nil, @"Failed to allocate bitmap rep for privacy blur overlay");
    [shell.privacyBlurOverlay cacheDisplayInRect:shell.privacyBlurOverlay.bounds toBitmapImageRep:blurRep];

    // Toggle back off cleanly.
    NSEvent *shiftCmdH = MCTestMakeKeyEvent(@"H", @"H", NSEventModifierFlagCommand | NSEventModifierFlagShift, 4);
    MCExpect([shell.window handleKeyEvent:shiftCmdH], @"Shift+Cmd+H should toggle privacy blur off");
    MCExpect(!shell.privacyBlurEnabled, @"Privacy blur should be off");

    // Reconciled WAThemeMetrics() match live rendered frames and bounds.
    const WALayoutMetrics *metrics = WAThemeMetrics();
    MCExpect(fabs(metrics->headerHeight - 56.0) < 0.01, @"Expected headerHeight == 56pt");
    MCExpect(fabs(metrics->chatRowHeight - 70.0) < 0.01, @"Expected chatRowHeight == 70pt");
    MCExpect(fabs(metrics->minSidebarWidth - 240.0) < 0.01, @"Expected minSidebarWidth == 240pt");
    MCExpect(fabs(metrics->maxSidebarWidth - 420.0) < 0.01, @"Expected maxSidebarWidth == 420pt");
    MCExpect(fabs(metrics->composerMinHeight - 46.0) < 0.01, @"Expected composerMinHeight == 46pt");
    MCExpect(fabs(metrics->composerMaxHeight - 184.0) < 0.01, @"Expected composerMaxHeight == 184pt");

    MCExpect(fabs(NSHeight(shell.headerView.frame) - 56.0) < 0.5,
             @"Live headerView height mismatch: %.1f", NSHeight(shell.headerView.frame));
    CGRect firstRowRect = [shell.chatListView.listView rectForRowAtIndex:0];
    MCExpect(fabs(firstRowRect.size.height - 70.0) < 0.5,
             @"Live chat row height mismatch: %.1f", firstRowRect.size.height);

    [shell setSidebarWidth:100.0 persist:NO];
    MCExpect(fabs(shell.sidebarWidth - 240.0) < 0.5, @"Sidebar min clamp failed: %.1f", shell.sidebarWidth);
    [shell setSidebarWidth:700.0 persist:NO];
    MCExpect(fabs(shell.sidebarWidth - 420.0) < 0.5, @"Sidebar max clamp failed: %.1f", shell.sidebarWidth);

    MCExpect(fabs(shell.composerView.preferredHeight - 46.0) < 0.5,
             @"Empty composer height mismatch: %.1f", shell.composerView.preferredHeight);
    [shell beginReplyToMessage:seed];
    [shell.composerView typeString:@"L1\nL2\nL3\nL4\nL5\nL6\nL7\nL8\nL9\nL10\nL11\nL12"];
    MCExpect(shell.composerView.preferredHeight <= 184.0 + 0.5 && shell.composerView.preferredHeight >= 150.0,
             @"Composer max height clamp mismatch: %.1f", shell.composerView.preferredHeight);

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 12. Full-Window Composite Pixel Check & Reclaim Restore

MC_TEST(UIRender_FullWindowCompositeAndReclaimRestore) {
    NSURL *dir = MCTestMakeTempDir(@"fullwin-pixels");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"fw.sqlite"];
    WADatabase *db = [WADatabase databaseAtURL:dbURL];

    int64_t now = 1760000000000LL;
    NSMutableArray<WAChat *> *chats = [NSMutableArray new];
    for (int i = 0; i < 6; i++) {
        NSString *jid = [NSString stringWithFormat:@"1555990000%d@s.whatsapp.net", i];
        [chats addObject:WATestMakeChat(jid, [NSString stringWithFormat:@"Contact %d", i], NO, now - i * 60000, i == 0 ? 2 : 0, i == 0, NO, NO, nil)];
    }
    [db upsertChats:chats];
    NSString *activeJID = chats[0].jid;
    [db upsertMessages:@[
        WATestMakeMessage(@"fw-1", activeJID, NO, now - 2000, @"First visible message bubble", WAMessageStatusRead),
        WATestMakeMessage(@"fw-2", activeJID, YES, now - 1000, @"Reply bubble on right side", WAMessageStatusRead),
    ] isHistorySync:YES];
    [db setKV:activeJID forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    [mock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Me"];
    WAFlushStoreChanges();

    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1120.0, 740.0) display:YES];
    NSView *cv = shell.window.contentView;
    [cv layoutSubtreeIfNeeded];
    MCTestPumpRunLoop(0.05);

    NSBitmapImageRep *rep = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
    [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:rep];
    NSInteger pw = rep.pixelsWide;
    NSInteger ph = rep.pixelsHigh;

    // Verify every pane paints visible non-background pixels (guards against macOS 14+ clipsToBounds==NO overdraw).
    NSUInteger sidebarPx = WACountBrightPixels(rep, 0, 0, (NSInteger)(pw * 0.28), ph);
    NSUInteger headerPx = WACountBrightPixels(rep, (NSInteger)(pw * 0.30), 0, pw, (NSInteger)(ph * 0.10));
    NSUInteger timelinePx = WACountBrightPixels(rep, (NSInteger)(pw * 0.30), (NSInteger)(ph * 0.12), pw, (NSInteger)(ph * 0.88));
    NSUInteger composerPx = WACountBrightPixels(rep, (NSInteger)(pw * 0.30), (NSInteger)(ph * 0.88), pw, ph);

    MCExpect(sidebarPx > 500, @"Sidebar must render visible rows/controls (got %lu bright px)", (unsigned long)sidebarPx);
    MCExpect(headerPx > 200, @"Header must render visible title/controls (got %lu bright px)", (unsigned long)headerPx);
    MCExpect(timelinePx > 200, @"Timeline must render visible message bubbles (got %lu bright px)", (unsigned long)timelinePx);
    MCExpect(composerPx > 100, @"Composer must render visible glass input (got %lu bright px)", (unsigned long)composerPx);

    // Reclaim while hidden/occluded then restore: pool empties and full window re-renders cleanly after onRestore.
    [shell.reclaimCoordinator triggerReclaim:MCReclaimLevelSoft];
    MCExpectEqualInt(shell.chatListView.listView.pooledRowCount, 0);
    MCExpectEqualInt(shell.timelineView.listView.pooledRowCount, 0);

    if (shell.reclaimCoordinator.onRestore) {
        shell.reclaimCoordinator.onRestore();
    }
    [cv layoutSubtreeIfNeeded];
    MCTestPumpRunLoop(0.05);
    NSBitmapImageRep *repAfter = [cv bitmapImageRepForCachingDisplayInRect:cv.bounds];
    [cv cacheDisplayInRect:cv.bounds toBitmapImageRep:repAfter];
    MCExpect(WACountBrightPixels(repAfter, 0, 0, (NSInteger)(pw * 0.28), ph) > 500,
             @"Sidebar must repaint visible pixels after reclaim restore");
    MCExpect(WACountBrightPixels(repAfter, (NSInteger)(pw * 0.30), (NSInteger)(ph * 0.12), pw, (NSInteger)(ph * 0.88)) > 200,
             @"Timeline must repaint visible pixels after reclaim restore");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#endif
