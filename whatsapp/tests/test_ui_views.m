// Headless UI component & rendering tests: theme palettes, QR matrix, CoreText layout/RTL/reactions,
// MCImageCache, search field, chat list, header, timeline virtualization, and composer lifecycle.
#ifndef MC_RELEASE

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <math.h>

#import "data/db.h"
#import "data/model.h"
#import "data/store.h"
#import "data/sync.h"
#import "mc_image.h"
#import "mc_list.h"
#import "mc_test.h"
#import "media/audio_ptt.h"
#import "mock_sync.h"
#import "ui/chatlist.h"
#import "ui/composer.h"
#import "ui/controls.h"
#import "ui/header.h"
#import "ui/icons.h"
#import "ui/qr.h"
#import "ui/search_field.h"
#import "ui/shell.h"
#import "ui/switcher.h"
#import "ui/text.h"
#import "ui/theme.h"
#import "ui/timeline.h"
#import "ui/window.h"

#pragma mark - 1. Theme Palettes & Deterministic JID Colors

MC_TEST(Foundation_ThemePalettesAndAvatarColors) {
    const WAColorPalette *dark = WAThemeDarkPalette();
    const WAColorPalette *light = WAThemeLightPalette();
    MCExpect(dark != NULL && light != NULL, @"Palettes must be non-null");
    MCExpect(WAThemePaletteForDark(YES) == dark, @"Dark selector mismatch");
    MCExpect(WAThemePaletteForDark(NO) == light, @"Light selector mismatch");

    MCExpectEqualInt(WAThemeAccentToken().hex, 0x25D366);
    MCExpectEqualInt(dark->accent.hex, 0x25D366);
    MCExpectEqualInt(light->accent.hex, 0x25D366);
    MCExpectEqualInt(dark->readTick.hex, 0x53BDEB);
    MCExpect(dark->bgWindow.r < 0.2 && light->bgWindow.r > 0.9, @"Dark/light window contrast invalid");
    MCExpect(dark->textPrimary.r > 0.8 && light->textPrimary.r < 0.2, @"Dark/light text contrast invalid");

    CGColorRef cg = WAColorCreateCG(dark->accent);
    MCExpect(cg != NULL, @"WAColorCreateCG failed");
    CGColorRelease(cg);

    const WATypographyScale *typo = WAThemeTypography();
    const WALayoutMetrics *metrics = WAThemeMetrics();
    MCExpect(typo->messageBody.size > 10.0 && typo->messageBody.lineHeight > typo->messageBody.size, @"Typography invalid");
    MCExpect(metrics->sidebarWidth >= metrics->minSidebarWidth && metrics->sidebarWidth <= metrics->maxSidebarWidth, @"Metrics invalid");

    WAColorToken c1 = WAAvatarColorForJID(@"15551234567@s.whatsapp.net");
    WAColorToken c2 = WAAvatarColorForJID(@"15551234567@s.whatsapp.net");
    MCExpectEqualInt(c1.hex, c2.hex);

    NSMutableSet<NSNumber *> *distinct = [NSMutableSet new];
    for (int i = 0; i < 30; i++) {
        NSString *jid = [NSString stringWithFormat:@"1555000%04d@s.whatsapp.net", i];
        [distinct addObject:@(WAAvatarColorForJID(jid).hex)];
    }
    MCExpect(distinct.count >= 4, @"Expected diverse deterministic JID avatar colors, got %lu", (unsigned long)distinct.count);
}

#pragma mark - 2. Pure-C QR Matrix Encoder (Version 1 + 220-Byte WhatsApp Payload)

static void WAVerifyQRStructuralInvariants(WAQRMatrix *m) {
    NSInteger s = m.size;
    MCExpect(s >= 21 && s <= 177 && ((s - 21) % 4 == 0), @"Invalid QR size %ld", (long)s);

    // Verify all 3 finder patterns (top-left, top-right, bottom-left)
    NSInteger origins[3][2] = { {0, 0}, {s - 7, 0}, {0, s - 7} };
    for (int f = 0; f < 3; f++) {
        NSInteger ox = origins[f][0];
        NSInteger oy = origins[f][1];
        for (NSInteger dy = 0; dy < 7; dy++) {
            for (NSInteger dx = 0; dx < 7; dx++) {
                BOOL expectedDark = (dx == 0 || dx == 6 || dy == 0 || dy == 6 ||
                                     (dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4));
                BOOL actual = [m moduleAtX:(ox + dx) y:(oy + dy)];
                MCExpect(actual == expectedDark,
                         @"Finder %d mismatch at (%ld,%ld): expected %d got %d",
                         f, (long)(ox + dx), (long)(oy + dy), expectedDark, actual);
            }
        }
    }

    // Verify horizontal & vertical timing patterns at row 6 / col 6
    for (NSInteger i = 8; i < s - 8; i++) {
        BOOL expected = ((i % 2) == 0);
        MCExpect([m moduleAtX:i y:6] == expected, @"Horizontal timing mismatch at x=%ld", (long)i);
        MCExpect([m moduleAtX:6 y:i] == expected, @"Vertical timing mismatch at y=%ld", (long)i);
    }

    // Verify mandatory fixed dark module at (x=8, y=size-8)
    MCExpect([m moduleAtX:8 y:(s - 8)], @"Dark module at (8, %ld) must be dark", (long)(s - 8));
}

MC_TEST(Foundation_QRMatrixShortAndWhatsAppPayload) {
    WAQRMatrix *v1 = [WAQRMatrix encodeString:@"HELLO"];
    MCExpect(v1 != nil, @"Failed to encode short QR string");
    MCExpectEqualInt(v1.size, 21);
    WAVerifyQRStructuralInvariants(v1);

    NSString *waPayload =
        @"2@AbCdEfGhIjKlMnOpQrStUvWxYz0123456789+/AbCdEfGhIjKlMnOpQrStUvWxYz=="
        @",9876543210abcdef9876543210abcdef9876543210abcdef=="
        @",PubKeyBase64Value0123456789abcdefghijklmnopqrstuvwxyz=="
        @",IdentityKey0123456789ABCDEFGH0123456789==";
    MCExpect(waPayload.length >= 210 && waPayload.length <= 240,
             @"Expected ~220-byte payload, got %lu", (unsigned long)waPayload.length);

    WAQRMatrix *waQR = [WAQRMatrix encodeString:waPayload];
    MCExpect(waQR != nil, @"Failed to encode 220-byte WhatsApp pairing payload");
    MCExpect(waQR.size >= 45, @"220-byte payload should be >= Version 7 (45x45), got %ld", (long)waQR.size);
    WAVerifyQRStructuralInvariants(waQR);

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, 240, 240, 8, 240 * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    MCExpect(ctx != NULL, @"Failed to create offscreen QR bitmap context");
    CGColorRef dark = WAColorCreateCG(WAColorHex(0x000000, 1.0));
    CGColorRef light = WAColorCreateCG(WAColorHex(0xFFFFFF, 1.0));
    WADrawQRMatrix(ctx, waQR, CGRectMake(0.0, 0.0, 240.0, 240.0), dark, light);
    CGColorRelease(dark);
    CGColorRelease(light);
    CGImageRef rendered = CGBitmapContextCreateImage(ctx);
    MCExpect(rendered != NULL, @"Rendered QR CGImage is NULL");
    CGImageRelease(rendered);
    CGContextRelease(ctx);
}

#pragma mark - 3. WATextMeasureEngine Layout Consistency & Cache

MC_TEST(UIRender_TextMeasureEngineAndCache) {
    WATextMeasureEngine *engine = [WATextMeasureEngine sharedEngine];
    [engine invalidateCache];
    MCExpectEqualInt(engine.cacheEntryCount, 0);

    WAMessage *shortMsg = WATestMakeMessage(@"tm-1", @"c@s.whatsapp.net", YES, 1760000001000LL, @"Hi!", WAMessageStatusRead);
    WAMessage *longMsg = WATestMakeMessage(@"tm-2", @"c@s.whatsapp.net", NO, 1760000002000LL,
                                           @"This is a significantly longer WhatsApp message that wraps across multiple lines inside the CoreText layout engine so we can verify bubble height scaling accurately.",
                                           WAMessageStatusDelivered);

    WABubbleLayout lShort = [engine measureMessage:shortMsg maxRowWidth:640.0 showDateHeader:NO showSenderName:NO];
    WABubbleLayout lLong = [engine measureMessage:longMsg maxRowWidth:640.0 showDateHeader:YES showSenderName:YES];

    MCExpect(lShort.totalHeight > 24.0, @"Short bubble height too small: %.1f", lShort.totalHeight);
    MCExpect(lLong.totalHeight > lShort.totalHeight + 20.0, @"Long+date+sender bubble should be taller");
    MCExpect(lLong.showDateHeader && lLong.showSenderName, @"Date/sender flags should match");
    MCExpect(CGRectGetWidth(lLong.bubbleRect) <= 640.0, @"Bubble width exceeds row width");
    MCExpect(engine.cacheEntryCount >= 2, @"Expected cached measure entries");

    WABubbleLayout lShortAgain = [engine measureMessage:shortMsg maxRowWidth:640.0 showDateHeader:NO showSenderName:NO];
    MCExpect(fabs(lShortAgain.totalHeight - lShort.totalHeight) < 0.01, @"Measure not deterministic");

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, 320, 120, 8, 320 * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGColorRef textCol = WAColorCreateCG(WAThemeDarkPalette()->textPrimary);
    [engine drawWrappedText:longMsg.text
                  inContext:ctx
                       rect:CGRectMake(8.0, 8.0, 300.0, 80.0)
                      style:WAThemeTypography()->messageBody
                      color:textCol];
    [engine drawSingleLineText:@"Single Line Title"
                     inContext:ctx
                          rect:CGRectMake(8.0, 92.0, 300.0, 20.0)
                         style:WAThemeTypography()->chatName
                         color:textCol
                     alignment:NSTextAlignmentLeft];
    CGColorRelease(textCol);
    CGContextRelease(ctx);

    [engine invalidateCache];
    MCExpectEqualInt(engine.cacheEntryCount, 0);
}

#pragma mark - 4. MCImageCache Thumbnail Decode & EvictAll

MC_TEST(UIRender_ImageCacheThumbnailsAndEvictAll) {
    NSURL *dir = MCTestMakeTempDir(@"img-cache");
    MCImageCache *cache = [MCImageCache sharedCache];
    [cache evictAll];
    MCExpectEqualInt(cache.liveImageCount, 0);

    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:4];
    for (int i = 0; i < 4; i++) {
        NSString *p = [dir.path stringByAppendingPathComponent:[NSString stringWithFormat:@"img_%d.jpg", i]];
        MCExpect(MCTestWriteSampleJPEG(p, 240, 180, (uint8_t)(40 * i), 120, 200), @"Failed writing JPEG %d", i);
        [paths addObject:p];
    }

    __block NSUInteger loaded = 0;
    for (NSString *p in paths) {
        [cache loadImageAtPath:p maxPixelSize:88 completion:^(CGImageRef _Nullable image) {
            if (image != NULL) loaded++;
        }];
    }

    MCExpect(MCTestWaitUntil(2.0, ^BOOL { return loaded == 4; }), @"Expected 4 loaded images, got %lu", (unsigned long)loaded);
    MCExpect(cache.liveImageCount >= 4, @"Expected >= 4 cached images, got %lu", (unsigned long)cache.liveImageCount);

    CGImageRef first = [cache cachedImageForPath:paths[0] maxPixelSize:88];
    MCExpect(first != NULL, @"Expected cache hit for first thumbnail");
    MCExpect(CGImageGetWidth(first) <= 88 && CGImageGetHeight(first) <= 88,
             @"Thumbnail not downscaled: %lux%lu",
             (unsigned long)CGImageGetWidth(first), (unsigned long)CGImageGetHeight(first));

    [cache evictAll];
    MCExpectEqualInt(cache.liveImageCount, 0);
    MCExpect([cache cachedImageForPath:paths[0] maxPixelSize:88] == NULL, @"Cache should be empty after evictAll");

    MCTestRemoveTempDir(dir);
}

#pragma mark - 5. WAChatListView Instant Filtering, FTS5 Hits & Active Reclick

MC_TEST(UIRender_ChatListFilteringFTSAndReclick) {
    NSURL *dir = MCTestMakeTempDir(@"chatlist-ui");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"cl.sqlite"]];

    WAChat *cDM = WATestMakeChat(@"15550000010@s.whatsapp.net", @"Clara", NO, 1760000050000LL, 3, NO, NO, NO, nil);
    WAChat *cGroup = WATestMakeChat(@"1203630000011@g.us", @"Design Squad", YES, 1760000040000LL, 0, NO, NO, NO, nil);
    WAChat *cArchived = WATestMakeChat(@"15550000012@s.whatsapp.net", @"Old Vendor", NO, 1760000030000LL, 0, NO, NO, YES, nil);
    [db upsertChats:@[ cDM, cGroup, cArchived ]];
    [db upsertMessages:@[
        WATestMakeMessage(@"cl-m1", cDM.jid, NO, 1760000050000LL, @"Quarterly espresso roadmap ready", WAMessageStatusDelivered),
    ] isHistorySync:NO];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window.contentView layoutSubtreeIfNeeded];

    WAChatListView *list = shell.chatListView;
    MCExpectEqualInt(list.displayedChats.count, 2); // non-archived

    list.activeFilter = WAChatFilterUnread;
    MCExpectEqualInt(list.displayedChats.count, 1);
    MCExpectEqualStr(list.displayedChats[0].jid, cDM.jid);

    list.activeFilter = WAChatFilterGroups;
    MCExpectEqualInt(list.displayedChats.count, 1);
    MCExpectEqualStr(list.displayedChats[0].jid, cGroup.jid);

    list.activeFilter = WAChatFilterArchived;
    MCExpectEqualInt(list.displayedChats.count, 1);
    MCExpectEqualStr(list.displayedChats[0].jid, cArchived.jid);

    list.activeFilter = WAChatFilterAll;
    MCExpectEqualInt(list.displayedChats.count, 2);

    [list.searchField typeString:@"espresso"];
    MCExpect(MCTestWaitUntil(1.0, ^BOOL { return list.searchHits.count >= 1; }), @"Expected FTS5 search hit for 'espresso'");
    MCExpectEqualStr(list.searchHits[0].msgID, @"cl-m1");

    [list.searchField clearAndResign:YES];
    [shell selectChatWithJID:cDM.jid];
    [shell selectChatWithJID:cDM.jid];
    MCExpectEqualStr(store.activeChatJID, cDM.jid);

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 6. WATimelineView Virtualization, Pagination Anchor & In-Place Updates

MC_TEST(UIRender_TimelineVirtualizationPaginationAndInPlaceUpdates) {
    NSURL *dir = MCTestMakeTempDir(@"timeline-ui");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"tl.sqlite"]];
    NSString *jid = @"15556667777@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Heavy Thread", NO, 1760000500000LL, 0, NO, NO, NO, nil) ]];

    NSMutableArray<WAMessage *> *msgs = [NSMutableArray arrayWithCapacity:500];
    for (NSUInteger i = 0; i < 500; i++) {
        [msgs addObject:WATestMakeMessage([NSString stringWithFormat:@"t-%04lu", (unsigned long)i],
                                          jid, (i % 2 == 0),
                                          1760000000000LL + (int64_t)i * 1000LL,
                                          [NSString stringWithFormat:@"Timeline virtualized message #%lu", (unsigned long)i],
                                          WAMessageStatusDelivered)];
    }
    [db upsertMessages:msgs isHistorySync:YES];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAAudioPTTPlayer *audio = [WAAudioPTTPlayer new];
    audio.dryRunMode = YES;
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:audio];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1000.0, 640.0) display:NO];
    [shell.window.contentView layoutSubtreeIfNeeded];
    [shell.window.contentView displayIfNeeded];

    WATimelineView *tl = shell.timelineView;
    MCExpectEqualInt(tl.displayedMessages.count, 40);
    MCExpect(tl.listView.visibleRowCount > 0 && tl.listView.visibleRowCount < 40,
             @"Expected virtualized visible rows < 40, got %lu", (unsigned long)tl.listView.visibleRowCount);

    NSUInteger prepended = [store loadOlderMessagesForActiveChat];
    MCExpectEqualInt(prepended, 40);
    WAFlushStoreChanges();
    [tl.listView reloadDataPreservingTopAnchorAfterPrependingCount:prepended];
    [shell.window.contentView layoutSubtreeIfNeeded];

    MCExpectEqualInt(tl.displayedMessages.count, 80);
    MCExpect(tl.listView.visibleRowCount + tl.listView.pooledRowCount < 80,
             @"Row pool + visible rows must remain bounded (< 80), got %lu + %lu",
             (unsigned long)tl.listView.visibleRowCount, (unsigned long)tl.listView.pooledRowCount);
    MCExpect(tl.listView.scrollView.contentView.bounds.origin.y >= 0.0, @"Top anchor scroll offset corrupted");

    NSString *latestID = tl.displayedMessages.lastObject.msgID;
    [store applyReceiptForChat:jid msgIDs:@[ latestID ] status:WAMessageStatusRead];
    [store applyReaction:[[WAReaction alloc] initWithEmoji:@"🚀" senderJID:jid timestampMs:1760000501000LL]
                 chatJID:jid
             targetMsgID:latestID];
    WAFlushStoreChanges();

    WAMessage *updated = tl.displayedMessages.lastObject;
    MCExpectEqualInt(updated.status, WAMessageStatusRead);
    MCExpectEqualInt(updated.reactions.count, 1);
    MCExpectEqualStr(updated.reactions[0].emoji, @"🚀");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 7. WAComposerView Optimistic Send, Reply Target & Draft Persistence

MC_TEST(UIRender_ComposerOptimisticSendReplyAndDrafts) {
    NSURL *dir = MCTestMakeTempDir(@"composer-ui");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"comp.sqlite"]];

    NSString *jidA = @"15558880001@s.whatsapp.net";
    NSString *jidB = @"15558880002@s.whatsapp.net";
    [db upsertChats:@[
        WATestMakeChat(jidA, @"Alice", NO, 1760000020000LL, 0, NO, NO, NO, nil),
        WATestMakeChat(jidB, @"Bob", NO, 1760000010000LL, 0, NO, NO, NO, nil),
    ]];
    WAMessage *seedMsg = WATestMakeMessage(@"seed-1", jidA, NO, 1760000020000LL, @"Ping from Alice", WAMessageStatusDelivered);
    [db upsertMessages:@[ seedMsg ] isHistorySync:NO];
    [db setKV:jidA forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    mock.autoAck = YES;
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];

    // Draft saved & restored across chat switches
    [shell.composerView typeString:@"Unfinished draft for Alice"];
    [shell selectChatWithJID:jidB];
    WAFlushStoreChanges();
    MCExpectEqualStr(shell.composerView.text, @"");

    [shell selectChatWithJID:jidA];
    WAFlushStoreChanges();
    MCExpectEqualStr(shell.composerView.text, @"Unfinished draft for Alice");

    // Set reply target, clear draft, send new message optimistically
    [shell.composerView clearInput];
    [shell beginReplyToMessage:seedMsg];
    MCExpect(shell.composerView.replyTarget == seedMsg, @"Reply target not set");

    [shell.composerView typeString:@"Reply from native composer!"];
    BOOL submitted = [shell.composerView submitCurrentMessage];
    MCExpect(submitted, @"submitCurrentMessage should return YES");
    WAFlushStoreChanges();

    MCExpect(shell.composerView.replyTarget == nil, @"Reply target should clear after send");
    MCExpectEqualStr(shell.composerView.text, @"");
    MCExpectEqualInt(store.activeMessages.count, 2);

    WAMessage *sent = store.activeMessages.lastObject;
    MCExpect(sent.fromMe, @"Sent message must be fromMe");
    MCExpectEqualStr(sent.text, @"Reply from native composer!");
    MCExpectEqualStr(sent.replyToID, @"seed-1");

    BOOL sawSendCmd = NO;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"send_text"]) sawSendCmd = YES;
    }
    MCExpect(sawSendCmd, @"Expected send_text command recorded on protocol client");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 8. WAChatHeaderView Traffic-Light Shift, Drawing & Menu Actions

MC_TEST(UIRender_HeaderLayoutAndChatActions) {
    NSURL *dir = MCTestMakeTempDir(@"header-ui");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"hdr.sqlite"]];
    WAChat *chat = WATestMakeChat(@"15551230001@s.whatsapp.net", @"Sofia", NO, 1760000010000LL, 2, NO, NO, NO, nil);
    [db upsertChats:@[ chat ]];
    [db setKV:chat.jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window.contentView layoutSubtreeIfNeeded];

    WAChatHeaderView *hdr = shell.headerView;
    MCExpect(hdr != nil, @"Header view missing");
    MCExpect(!hdr.sidebarCollapsed, @"Sidebar should start expanded");
    MCExpect(hdr.sidebarButton.hidden, @"Sidebar toggle button must be hidden when sidebar is visible");
    MCExpect(NSWidth(hdr.sidebarButton.frame) < 0.5,
             @"Hidden sidebar button must take zero layout width, got %.1f", NSWidth(hdr.sidebarButton.frame));
    MCExpect(fabs(hdr.profileLeadingX - 16.0) < 0.5,
             @"Avatar/profile must sit at clean 16pt left margin when sidebar is visible, got %.1f",
             hdr.profileLeadingX);

    [shell toggleSidebar];
    [shell.window.contentView layoutSubtreeIfNeeded];
    MCExpect(hdr.sidebarCollapsed, @"Header sidebarCollapsed not synced");
    MCExpect(!hdr.sidebarButton.hidden, @"Sidebar toggle button must appear when sidebar is collapsed");
    MCExpect(fabs(NSMinX(hdr.sidebarButton.frame) - 94.0) < 1.0,
             @"Collapsed sidebar toggle must shift to x=94 to clear 19pt concentric traffic lights, got %.1f",
             NSMinX(hdr.sidebarButton.frame));
    MCExpect(hdr.profileLeadingX > 125.0,
             @"Collapsed header profile must clear traffic lights and sidebar button, got %.1f",
             hdr.profileLeadingX);

    [shell toggleSidebar];
    [shell.window.contentView layoutSubtreeIfNeeded];
    MCExpect(!hdr.sidebarCollapsed && hdr.sidebarButton.hidden,
             @"Sidebar toggle button must hide again when sidebar reopens");

    [hdr updateWithChat:chat connectionState:WAConnectionConnecting statusMessage:@"Reconnecting" presenceText:@"typing..."];
    [hdr displayIfNeeded];

    NSMenu *moreMenu = [hdr buildMoreMenu];
    MCExpect(moreMenu.numberOfItems >= 4, @"More menu should include Chat Info/Pin/Mute/Read/Archive");
    for (NSMenuItem *item in moreMenu.itemArray) {
        MCExpect(![item.title isEqualToString:@"Log Out"], @"Chat header More menu must NOT contain Log Out");
    }

    [shell togglePinChat:chat.jid];
    [shell toggleMuteChat:chat.jid];
    WAFlushStoreChanges();
    WAChat *updated = [store chatWithJID:chat.jid];
    MCExpect(updated.pinned && updated.muted, @"Pin/mute actions failed");

    [shell toggleArchiveChat:chat.jid];
    WAFlushStoreChanges();
    MCExpect([store chatWithJID:chat.jid].archived, @"Archive action failed");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 9. Incoming Messages Preserve Scroll When Scrolled Up & Zero-Jump Prepend

MC_TEST(UIRender_IncomingMessagePreservesScrollAndZeroJumpPrepend) {
    NSURL *dir = MCTestMakeTempDir(@"scroll-preserve");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"sp.sqlite"]];
    NSString *jid = @"15551010101@s.whatsapp.net";
    // Noon UTC so +/- 2 minutes stays within the same local calendar day across all timezones.
    const int64_t baseTs = 1760011200000LL;
    [db upsertChats:@[ WATestMakeChat(jid, @"Scroll Thread", NO, baseTs + 119000LL, 0, NO, NO, NO, nil) ]];

    NSMutableArray<WAMessage *> *msgs = [NSMutableArray arrayWithCapacity:120];
    for (NSUInteger i = 0; i < 120; i++) {
        [msgs addObject:WATestMakeMessage([NSString stringWithFormat:@"sp-%04lu", (unsigned long)i],
                                          jid, (i % 2 == 0),
                                          baseTs + (int64_t)i * 1000LL,
                                          [NSString stringWithFormat:@"Same-day message number #%lu with enough words to give predictable bubble height.", (unsigned long)i],
                                          WAMessageStatusDelivered)];
    }
    [db upsertMessages:msgs isHistorySync:YES];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAAudioPTTPlayer *audio = [WAAudioPTTPlayer new];
    audio.dryRunMode = YES;
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:audio];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1000.0, 560.0) display:NO];
    [shell.window.contentView layoutSubtreeIfNeeded];

    WATimelineView *tl = shell.timelineView;
    MCExpectEqualInt(tl.displayedMessages.count, 40);
    MCExpect(tl.listView.isNearBottom, @"Timeline should start pinned to bottom");

    [tl.listView.scrollView.contentView scrollToPoint:NSMakePoint(0.0, 200.0)];
    [tl.listView.scrollView reflectScrolledClipView:tl.listView.scrollView.contentView];
    MCExpect(!tl.listView.isNearBottom, @"Expected scrolled-up state");
    MCExpectEqualInt(tl.displayedMessages.count, 40);

    for (NSUInteger k = 0; k < 3; k++) {
        WAMessage *inc = WATestMakeMessage([NSString stringWithFormat:@"sp-inc-%lu", (unsigned long)k],
                                           jid, NO, baseTs + 130000LL + (int64_t)k * 1000LL,
                                           @"Incoming message arriving while user reads older history",
                                           WAMessageStatusDelivered);
        [mock simulateIncomingMessage:inc];
    }
    WAFlushStoreChanges();

    CGFloat scrollAfterIncoming = tl.listView.scrollView.contentView.bounds.origin.y;
    MCExpect(fabs(scrollAfterIncoming - 200.0) < 1.0,
             @"Incoming messages hijacked scroll offset: expected ~200.0, got %.1f", scrollAfterIncoming);

    // Prepend 40 older messages on the SAME calendar day: former row 0 loses its date header,
    // so anchor compensation must subtract (hWithDate - hWithoutDate) to keep the bubble pixel-locked.
    WAMessage *formerFirst = tl.displayedMessages.firstObject;
    CGFloat rowW = tl.listView.scrollView.contentView.bounds.size.width;
    CGFloat hWithDate = [[WATextMeasureEngine sharedEngine] measureMessage:formerFirst
                                                               maxRowWidth:rowW
                                                            showDateHeader:YES
                                                            showSenderName:NO].totalHeight;
    CGFloat hWithoutDate = [[WATextMeasureEngine sharedEngine] measureMessage:formerFirst
                                                                  maxRowWidth:rowW
                                                               showDateHeader:NO
                                                               showSenderName:NO].totalHeight;
    MCExpect(hWithDate > hWithoutDate + 20.0, @"Expected date header height delta > 20pt");

    CGFloat yBeforePrepend = tl.listView.scrollView.contentView.bounds.origin.y;
    NSUInteger prepended = [store loadOlderMessagesForActiveChat];
    MCExpectEqualInt(prepended, 40);
    WAFlushStoreChanges();

    CGFloat expectedAdded = 0.0;
    for (NSUInteger i = 0; i < prepended; i++) {
        expectedAdded += [[WATextMeasureEngine sharedEngine] measureMessage:tl.displayedMessages[i]
                                                                maxRowWidth:rowW
                                                             showDateHeader:(i == 0)
                                                             showSenderName:NO].totalHeight;
    }
    CGFloat expectedY = yBeforePrepend + expectedAdded - (hWithDate - hWithoutDate);
    CGFloat actualY = tl.listView.scrollView.contentView.bounds.origin.y;
    MCExpect(fabs(actualY - expectedY) < 2.0,
             @"Zero-jump prepend mismatch: expected %.1f, got %.1f (header delta %.1f)",
             expectedY, actualY, hWithDate - hWithoutDate);

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 10. Composer Auto-Grow, Attach Caption, Draft Debounce & Typing Teardown

MC_TEST(UIRender_ComposerAutoGrowAttachCaptionAndDraftDebounce) {
    NSURL *dir = MCTestMakeTempDir(@"composer-grow");
    NSString *jpegPath = [dir.path stringByAppendingPathComponent:@"photo.jpg"];
    MCExpect(MCTestWriteSampleJPEG(jpegPath, 160, 120, 40, 180, 100), @"Failed creating sample JPEG");

    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"cg.sqlite"]];
    NSString *jid = @"15552020202@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Composer Test", NO, 1760000010000LL, 0, NO, NO, NO, nil) ]];
    WAMessage *seed = WATestMakeMessage(@"cg-1", jid, NO, 1760000010000LL, @"Original message", WAMessageStatusDelivered);
    [db upsertMessages:@[ seed ] isHistorySync:NO];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAAudioPTTPlayer *audio = [WAAudioPTTPlayer new];
    audio.dryRunMode = YES;
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:audio];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1000.0, 640.0) display:NO];
    [shell.window.contentView layoutSubtreeIfNeeded];

    WAComposerView *comp = shell.composerView;
    CGFloat singleLineH = comp.preferredHeight;
    [comp typeString:@"Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6"];
    MCExpect(comp.preferredHeight > singleLineH + 30.0,
             @"Multiline composer should auto-grow: single=%.1f multi=%.1f", singleLineH, comp.preferredHeight);

    [shell beginReplyToMessage:seed];
    [shell.window.contentView layoutSubtreeIfNeeded];
    MCExpect(comp.preferredHeight > 140.0 && comp.preferredHeight <= 184.0,
             @"Expected reply+multiline preferredHeight in (140, 184], got %.1f", comp.preferredHeight);
    MCExpect(NSHeight(comp.frame) > 140.0,
             @"Shell composer frame should grow beyond old 140pt cap, got %.1f", NSHeight(comp.frame));

    // Draft persistence is debounced until flushed.
    WAFlushStoreChanges();
    MCExpect([store chatWithJID:jid].draftText == nil, @"Draft should be debounced before 350ms timer or flush");
    [comp flushDraftNow];
    WAFlushStoreChanges();
    MCExpect([store chatWithJID:jid].draftText.length > 0, @"flushDraftNow must persist draft");

    // clearInput must clear persisted draft as well.
    [comp clearInput];
    WAFlushStoreChanges();
    MCExpect([store chatWithJID:jid].draftText == nil, @"clearInput must clear persisted draft");

    // Attaching a file preserves typed caption and clears input & draft.
    [mock resetCommands];
    [comp typeString:@"  Sunset at the beach  "];
    MCExpect(comp.onAttachFile != nil, @"Expected onAttachFile wired by shell");
    comp.onAttachFile(jpegPath);
    WAFlushStoreChanges();

    MCExpectEqualStr(comp.text, @"");
    MCExpect([store chatWithJID:jid].draftText == nil, @"Attach with caption should clear draft");
    NSString *recordedCaption = nil;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"send_media"]) {
            recordedCaption = cmd[@"caption"];
        }
    }
    MCExpectEqualStr(recordedCaption, @"Sunset at the beach");

    // Closing window while actively typing must emit "paused" presence before tearing down callbacks.
    [mock simulateConnectionState:WAConnectionConnected qrCode:nil selfJID:@"me@s.whatsapp.net" pushName:@"Me"];
    WAFlushStoreChanges();
    [mock resetCommands];
    [comp typeString:@"Still typing before closing"];
    [shell closeWindowReleasingViews];

    BOOL sawComposing = NO;
    BOOL sawPaused = NO;
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"set_presence"]) {
            if ([cmd[@"state"] isEqualToString:@"composing"]) sawComposing = YES;
            if ([cmd[@"state"] isEqualToString:@"paused"]) sawPaused = YES;
        }
    }
    MCExpect(sawComposing && sawPaused, @"Expected composing then paused presence on close (composing=%d paused=%d)",
             sawComposing, sawPaused);

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 11. SearchField Esc Keycap & Quick Switcher Modal Shortcut Isolation

MC_TEST(UIRender_SearchFieldEscKeycapAndModalShortcutIsolation) {
    WASearchField *sf = [[WASearchField alloc] initWithFrame:NSMakeRect(0.0, 0.0, 260.0, 34.0)];
    __block NSInteger keyCapCount = 0;
    __block NSInteger escapeCount = 0;
    __weak WASearchField *weakSF = sf;
    sf.onKeyCapPress = ^{ keyCapCount++; };
    sf.onEscape = ^{
        escapeCount++;
        [weakSF clearAndResign:YES];
    };

    WAKeyCapButton *capButton = nil;
    for (NSView *sub in sf.subviews) {
        if ([sub isKindOfClass:[WAKeyCapButton class]]) {
            capButton = (WAKeyCapButton *)sub;
            break;
        }
    }
    MCExpect(capButton != nil && capButton.onPress != nil, @"Expected keycap button inside WASearchField");

    capButton.onPress();
    MCExpectEqualInt(keyCapCount, 1);
    MCExpectEqualInt(escapeCount, 0);

    [sf typeString:@"filter"];
    MCExpectEqualStr(capButton.labelText, @"Esc");
    capButton.onPress();
    MCExpectEqualInt(keyCapCount, 1);
    MCExpectEqualInt(escapeCount, 1);
    MCExpectEqualStr(sf.text, @"");

    NSURL *dir = MCTestMakeTempDir(@"modal-iso");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"mi.sqlite"]];
    WAChat *c0 = WATestMakeChat(@"15553030001@s.whatsapp.net", @"Alpha", NO, 1760000020000LL, 0, NO, NO, NO, nil);
    WAChat *c1 = WATestMakeChat(@"15553030002@s.whatsapp.net", @"Beta", NO, 1760000010000LL, 0, NO, NO, NO, nil);
    [db upsertChats:@[ c0, c1 ]];
    [db setKV:c0.jid forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];

    NSEvent *cmdK = MCTestMakeKeyEvent(@"k", @"k", NSEventModifierFlagCommand, 40);
    MCExpect([shell.window handleKeyEvent:cmdK], @"Cmd+K should open Quick Switcher");
    MCExpect(shell.quickSwitcherOverlay.isPresented, @"Switcher should be presented");

    NSEvent *cmdF = MCTestMakeKeyEvent(@"f", @"f", NSEventModifierFlagCommand, 3);
    NSEvent *cmd2 = MCTestMakeKeyEvent(@"2", @"2", NSEventModifierFlagCommand, 19);
    NSEvent *cmdNext = MCTestMakeKeyEvent(@"]", @"]", NSEventModifierFlagCommand, 30);
    NSEvent *cmdBS = MCTestMakeKeyEvent(@"\\", @"\\", NSEventModifierFlagCommand, 42);

    MCExpect([shell.window handleKeyEvent:cmdF], @"Cmd+F should be consumed while switcher open");
    MCExpect([shell.window handleKeyEvent:cmd2], @"Cmd+2 should be consumed while switcher open");
    MCExpect([shell.window handleKeyEvent:cmdNext], @"Cmd+] should be consumed while switcher open");
    MCExpect([shell.window handleKeyEvent:cmdBS], @"Cmd+\\ should be consumed while switcher open");

    MCExpect(shell.quickSwitcherOverlay.isPresented, @"Switcher must remain presented");
    MCExpectEqualStr(store.activeChatJID, c0.jid);
    MCExpect(!shell.sidebarCollapsed, @"Sidebar must not toggle behind modal switcher");

    MCExpect([shell.window handleKeyEvent:cmdK], @"Cmd+K should dismiss switcher");
    MCExpect(!shell.quickSwitcherOverlay.isPresented, @"Switcher should dismiss cleanly");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 12. Older FTS5 Search Hit (> 40 Messages) Load Without Bottom-Scroll Clobber

MC_TEST(UIRender_OlderSearchHitLoadAndNoScrollClobber) {
    NSURL *dir = MCTestMakeTempDir(@"older-hit");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"oh.sqlite"]];
    NSString *jidA = @"15554040001@s.whatsapp.net";
    NSString *jidB = @"15554040002@s.whatsapp.net";
    [db upsertChats:@[
        WATestMakeChat(jidA, @"Recent Chat", NO, 1760000500000LL, 0, NO, NO, NO, nil),
        WATestMakeChat(jidB, @"Deep Archive", NO, 1760000400000LL, 0, NO, NO, NO, nil),
    ]];
    NSMutableArray<WAMessage *> *msgs = [NSMutableArray arrayWithCapacity:101];
    [msgs addObject:WATestMakeMessage(@"a-1", jidA, NO, 1760000500000LL, @"Hello from A", WAMessageStatusRead)];
    for (NSUInteger i = 0; i < 100; i++) {
        NSString *text = (i == 5)
            ? @"Historical match containing quantum_pineapple_token inside old thread"
            : [NSString stringWithFormat:@"Archived message #%lu in deep conversation", (unsigned long)i];
        [msgs addObject:WATestMakeMessage([NSString stringWithFormat:@"b-%04lu", (unsigned long)i],
                                          jidB, (i % 2 == 0),
                                          1760000000000LL + (int64_t)i * 1000LL,
                                          text, WAMessageStatusRead)];
    }
    [db upsertMessages:msgs isHistorySync:YES];
    [db setKV:jidA forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window setFrame:NSMakeRect(0.0, 0.0, 1000.0, 560.0) display:NO];
    [shell.window.contentView layoutSubtreeIfNeeded];

    NSArray<WASearchHit *> *hits = [store searchMessagesFTS:@"quantum_pineapple_token" limit:10];
    MCExpectEqualInt(hits.count, 1);
    MCExpectEqualStr(hits[0].msgID, @"b-0005");

    MCExpect(shell.chatListView.onSelectSearchHit != nil, @"Expected onSelectSearchHit wired");
    shell.chatListView.onSelectSearchHit(hits[0]);
    WAFlushStoreChanges();
    MCTestPumpRunLoop(0.02);

    MCExpectEqualStr(store.activeChatJID, jidB);
    WATimelineView *tl = shell.timelineView;
    MCExpect(tl.displayedMessages.count >= 95,
             @"Expected older messages loaded through b-0005 (>= 95), got %lu",
             (unsigned long)tl.displayedMessages.count);
    BOOL foundTarget = NO;
    for (WAMessage *m in tl.displayedMessages) {
        if ([m.msgID isEqualToString:@"b-0005"]) {
            foundTarget = YES;
            break;
        }
    }
    MCExpect(foundTarget, @"Target search hit b-0005 must be loaded in timeline");
    MCExpect(!tl.listView.isNearBottom, @"Coalesced storeChanged must NOT clobber search hit scroll back to bottom");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 13. RTL Meta Placement, Revoked Italic Draw, Reaction Width Parity & Retina QR

MC_TEST(UIRender_RTLTextLayoutRevokedItalicReactionParityAndRetinaQR) {
    WATextMeasureEngine *engine = [WATextMeasureEngine sharedEngine];
    [engine invalidateCache];

    // RTL Arabic message must place metaRect below textRect to prevent overlap.
    WAMessage *rtlMsg = WATestMakeMessage(@"rtl-1", @"c@s.whatsapp.net", NO, 1760000010000LL,
                                          @"مرحبا بالعالم", WAMessageStatusRead);
    WABubbleLayout rtlLayout = [engine measureMessage:rtlMsg maxRowWidth:560.0 showDateHeader:NO showSenderName:NO];
    MCExpect(CGRectGetMinY(rtlLayout.metaRect) >= CGRectGetMaxY(rtlLayout.textRect),
             @"RTL text must not place timestamp inline over text (metaMinY=%.1f textMaxY=%.1f)",
             CGRectGetMinY(rtlLayout.metaRect), CGRectGetMaxY(rtlLayout.textRect));

    // Short LTR message keeps inline timestamp beside text.
    WAMessage *ltrMsg = WATestMakeMessage(@"ltr-1", @"c@s.whatsapp.net", NO, 1760000010000LL,
                                          @"Hello", WAMessageStatusRead);
    WABubbleLayout ltrLayout = [engine measureMessage:ltrMsg maxRowWidth:560.0 showDateHeader:NO showSenderName:NO];
    MCExpect(CGRectGetMinY(ltrLayout.metaRect) < CGRectGetMaxY(ltrLayout.textRect),
             @"Short LTR message should keep inline metadata");

    // Multi-emoji reactions with counts compute accurate non-clipped strip width and distinct cache keys.
    NSArray<WAReaction *> *r1 = @[
        [[WAReaction alloc] initWithEmoji:@"👍" senderJID:@"u1" timestampMs:1],
    ];
    NSArray<WAReaction *> *rMany = @[
        [[WAReaction alloc] initWithEmoji:@"👍" senderJID:@"u1" timestampMs:1],
        [[WAReaction alloc] initWithEmoji:@"👍" senderJID:@"u2" timestampMs:2],
        [[WAReaction alloc] initWithEmoji:@"❤️" senderJID:@"u3" timestampMs:3],
        [[WAReaction alloc] initWithEmoji:@"😂" senderJID:@"u4" timestampMs:4],
        [[WAReaction alloc] initWithEmoji:@"🔥" senderJID:@"u5" timestampMs:5],
    ];
    WAMessage *mOneRx = [[WAMessage alloc] initWithMsgID:@"rx-same" chatJID:@"c@s.whatsapp.net"
                                               senderJID:@"u1" senderName:@"Ana" fromMe:NO
                                             timestampMs:1760000010000LL kind:WAMessageKindText
                                                  status:WAMessageStatusRead text:@"Hi" caption:nil
                                               replyToID:@"r0" replySenderName:@"Bob" replyPreview:@"Orig"
                                                   media:nil reactions:r1 edited:NO localReqID:nil];
    WAMessage *mManyRx = [[WAMessage alloc] initWithMsgID:@"rx-same" chatJID:@"c@s.whatsapp.net"
                                                senderJID:@"u1" senderName:@"Ana" fromMe:NO
                                              timestampMs:1760000010000LL kind:WAMessageKindText
                                                   status:WAMessageStatusRead text:@"Hi" caption:nil
                                                replyToID:@"r0" replySenderName:@"Very Long Reply Sender Name" replyPreview:@"Orig"
                                                    media:nil reactions:rMany edited:NO localReqID:nil];
    WABubbleLayout lOneRx = [engine measureMessage:mOneRx maxRowWidth:560.0 showDateHeader:NO showSenderName:NO];
    WABubbleLayout lManyRx = [engine measureMessage:mManyRx maxRowWidth:560.0 showDateHeader:NO showSenderName:NO];
    MCExpect(CGRectGetWidth(lManyRx.reactionsRect) > CGRectGetWidth(lOneRx.reactionsRect) + 60.0,
             @"Multi-emoji reaction strip width should scale accurately: one=%.1f many=%.1f",
             CGRectGetWidth(lOneRx.reactionsRect), CGRectGetWidth(lManyRx.reactionsRect));
    MCExpect(CGRectGetWidth(lManyRx.bubbleRect) > CGRectGetWidth(lOneRx.bubbleRect),
             @"Cache key must distinguish replySenderName width changes");

    // Draw revoked italic text + 2x Retina QR matrix cleanly into offscreen context.
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, 480, 480, 8, 480 * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGContextScaleCTM(ctx, 2.0, 2.0);
    CGColorRef darkCol = WAColorCreateCG(WAColorHex(0x111B21, 1.0));
    CGColorRef lightCol = WAColorCreateCG(WAColorHex(0xFFFFFF, 1.0));
    [engine drawWrappedText:@"This message was deleted"
                  inContext:ctx
                       rect:CGRectMake(8.0, 8.0, 220.0, 24.0)
                      style:WAThemeTypography()->messageBody
                     italic:YES
                      color:darkCol];
    WAQRMatrix *qr = [WAQRMatrix encodeString:@"2@RetinaQRTestPayload0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789,abcdef0123456789ABCDEF0123456789,PubKey0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789,IdentityKey0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ=="];
    MCExpect(qr != nil && qr.size >= 45 && qr.size <= 89, @"Expected valid V7..V18 QR matrix");
    WADrawQRMatrix(ctx, qr, CGRectMake(20.0, 40.0, 180.0, 180.0), darkCol, lightCol);
    CGColorRelease(darkCol);
    CGColorRelease(lightCol);
    CGContextRelease(ctx);
}

#pragma mark - 14. Lazy WAComposerView NSTextView Lifecycle

MC_TEST(UIRender_LazyComposerTextViewLifecycle) {
    NSURL *dir = MCTestMakeTempDir(@"lazy-composer");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"lc.sqlite"]];
    NSString *jidA = @"15559400001@s.whatsapp.net";
    NSString *jidB = @"15559400002@s.whatsapp.net";
    [db upsertChats:@[
        WATestMakeChat(jidA, @"Empty Chat", NO, 1760000020000LL, 0, NO, NO, NO, nil),
        WATestMakeChat(jidB, @"Draft Chat", NO, 1760000010000LL, 0, NO, NO, NO, nil),
    ]];
    [db setChat:jidB draftText:@"Saved draft in B"];
    [db setKV:jidA forKey:@"last_active_chat_jid"];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window.contentView layoutSubtreeIfNeeded];

    WAComposerView *comp = shell.composerView;
    // 1. Initial empty mount has NO NSTextView allocated.
    MCExpect(!comp.hasTextView, @"Composer must NOT allocate NSTextView on initial empty mount");

    // 2. focusInput lazily creates NSTextView; resigning while empty tears it down cleanly.
    [comp focusInput];
    MCExpect(comp.hasTextView, @"focusInput must lazily instantiate NSTextView");
    [shell.window makeFirstResponder:nil];
    MCExpect(MCTestWaitUntil(0.5, ^BOOL { return !comp.hasTextView; }),
             @"NSTextView must tear down when empty and unfocused");

    // 3. typeString: lazily creates NSTextView; clearInput tears it down when unfocused.
    [comp typeString:@"Hello lazy"];
    MCExpect(comp.hasTextView, @"typeString: must lazily instantiate NSTextView");
    MCExpectEqualStr(comp.text, @"Hello lazy");
    [comp clearInput];
    MCExpect(!comp.hasTextView, @"clearInput while unfocused must tear down NSTextView");

    // 4. Switching to a chat with a persisted draft instantiates NSTextView; switching back to empty tears it down.
    [shell selectChatWithJID:jidB];
    WAFlushStoreChanges();
    MCExpect(comp.hasTextView, @"Non-empty draft should instantiate NSTextView");
    MCExpectEqualStr(comp.text, @"Saved draft in B");

    [shell selectChatWithJID:jidA];
    WAFlushStoreChanges();
    MCExpect(!comp.hasTextView, @"Switching to empty unfocused chat must tear down NSTextView");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 15. Single-Pass CoreText Boot & Layout Parity

MC_TEST(UIRender_SinglePassCoreTextBootAndParity) {
    NSURL *dir = MCTestMakeTempDir(@"single-pass-ct");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"ct.sqlite"]];
    NSString *jid = @"15559500001@s.whatsapp.net";
    const int64_t baseTs = 1760011200000LL;
    [db upsertChats:@[ WATestMakeChat(jid, @"CoreText Parity", NO, baseTs + 20000LL, 0, NO, NO, NO, nil) ]];

    NSMutableArray<WAMessage *> *msgs = [NSMutableArray arrayWithCapacity:20];
    for (NSUInteger i = 0; i < 20; i++) {
        NSString *mid = [NSString stringWithFormat:@"ct-%02lu", (unsigned long)i];
        NSString *body = [NSString stringWithFormat:@"Message #%lu with distinct content for single-pass check.", (unsigned long)i];
        NSString *replyID = nil;
        NSString *replySender = nil;
        NSString *replyPrev = nil;
        NSArray<WAReaction *> *rx = nil;

        if (i == 0) {
            body = @"Hi";
        } else if (i == 1) {
            body = @"مرحبا بكم في اختبار النص العربي";
        } else if (i == 2) {
            body = @"Family emoji test 👨‍👩‍👧‍👦🔥🎉🚀";
        } else if (i == 3) {
            body = @"Paragraph one.\n\nParagraph two.\n\nParagraph three.";
        } else if (i == 4) {
            body = @"Replying to your earlier note with details.";
            replyID = @"ct-00";
            replySender = @"Alice";
            replyPrev = @"Hi";
        } else if (i == 5) {
            body = @"Reacted message";
            rx = @[
                [[WAReaction alloc] initWithEmoji:@"👍" senderJID:@"u1" timestampMs:baseTs + 6000LL],
                [[WAReaction alloc] initWithEmoji:@"❤️" senderJID:@"u2" timestampMs:baseTs + 6001LL],
            ];
        }
        WAMessage *m = [[WAMessage alloc] initWithMsgID:mid
                                                chatJID:jid
                                              senderJID:(i % 2 == 0) ? @"me@s.whatsapp.net" : jid
                                             senderName:(i % 2 == 0) ? @"Me" : @"Alice"
                                                 fromMe:(i % 2 == 0)
                                            timestampMs:baseTs + (int64_t)i * 1000LL
                                                   kind:WAMessageKindText
                                                 status:WAMessageStatusRead
                                                   text:body
                                                caption:nil
                                              replyToID:replyID
                                        replySenderName:replySender
                                           replyPreview:replyPrev
                                                  media:nil
                                              reactions:rx
                                                 edited:NO
                                             localReqID:nil];
        [msgs addObject:m];
    }
    [db upsertMessages:msgs isHistorySync:YES];
    [db setKV:jid forKey:@"last_active_chat_jid"];

    WATextMeasureEngine *engine = [WATextMeasureEngine sharedEngine];
    [engine invalidateCache];
    MCExpectEqualInt(engine.cacheEntryCount, 0);

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:[WAAudioPTTPlayer new]];
    [shell ensureWindow];
    [shell.window.contentView layoutSubtreeIfNeeded];
    [shell.window.contentView displayIfNeeded];

    // Timeline must have laid out ONCE at full detail width (> 600pt), producing exactly 20 cache entries (never 40!).
    CGFloat detailW = NSWidth(shell.timelineView.frame);
    MCExpect(detailW > 600.0, @"Expected full detail width > 600pt on boot, got %.1f", detailW);
    MCExpectEqualInt(engine.cacheEntryCount, 20);

    // Verify single-pass CoreText layout invariants across LTR, Arabic RTL, emoji, multi-paragraph, reply, and reactions.
    const WATypographyScale *typo = WAThemeTypography();
    WABubbleLayout lLTR = [engine measureMessage:msgs[0] maxRowWidth:detailW showDateHeader:NO showSenderName:NO];
    MCExpect(CGRectGetMinY(lLTR.metaRect) < CGRectGetMaxY(lLTR.textRect), @"Short LTR must place metaRect inline");
    MCExpect(CGRectGetMaxX(lLTR.metaRect) <= CGRectGetMaxX(lLTR.bubbleRect), @"Meta must stay inside bubble");

    WABubbleLayout lRTL = [engine measureMessage:msgs[1] maxRowWidth:detailW showDateHeader:NO showSenderName:NO];
    MCExpect(CGRectGetMinY(lRTL.metaRect) >= CGRectGetMaxY(lRTL.textRect),
             @"Arabic RTL must place metaRect below textRect");

    WABubbleLayout lEmoji = [engine measureMessage:msgs[2] maxRowWidth:detailW showDateHeader:NO showSenderName:NO];
    MCExpect(CGRectGetWidth(lEmoji.textRect) > 40.0 && CGRectGetHeight(lEmoji.textRect) >= typo->messageBody.lineHeight - 1.0,
             @"Emoji text layout invalid");

    WABubbleLayout lMultiPara = [engine measureMessage:msgs[3] maxRowWidth:detailW showDateHeader:NO showSenderName:NO];
    MCExpect(CGRectGetHeight(lMultiPara.textRect) >= typo->messageBody.lineHeight * 3.0,
             @"Multi-paragraph height too small: %.1f", CGRectGetHeight(lMultiPara.textRect));

    WABubbleLayout lReply = [engine measureMessage:msgs[4] maxRowWidth:detailW showDateHeader:NO showSenderName:NO];
    MCExpect(lReply.hasReply && !CGRectIsEmpty(lReply.replyRect), @"Reply layout missing replyRect");
    MCExpect(CGRectGetMaxY(lReply.replyRect) <= CGRectGetMinY(lReply.textRect),
             @"replyRect must sit above textRect");

    WABubbleLayout lRx = [engine measureMessage:msgs[5] maxRowWidth:detailW showDateHeader:NO showSenderName:NO];
    MCExpect(lRx.hasReactions && !CGRectIsEmpty(lRx.reactionsRect), @"Reactions layout missing reactionsRect");
    MCExpect(lRx.totalHeight > CGRectGetMaxY(lRx.bubbleRect), @"totalHeight must include reaction strip");

    [shell closeWindowReleasingViews];
    [db close];
    MCTestRemoveTempDir(dir);
}

#endif
