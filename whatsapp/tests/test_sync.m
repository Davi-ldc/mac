// WASyncBridge NDJSON ingestion, wire command emission, stream_replaced handling, and mock protocol tests.
#ifndef MC_RELEASE

#import <Foundation/Foundation.h>
#include <sys/stat.h>

#import "data/db.h"
#import "data/model.h"
#import "data/store.h"
#import "data/sync.h"
#import "mc_test.h"
#import "mock_sync.h"

#pragma mark - Wire Capture Helpers

static NSString *WAWriteWireCaptureHelper(NSURL *dir, NSString *scriptName, NSString *logPath) {
    NSString *scriptPath = [dir.path stringByAppendingPathComponent:scriptName];
    NSString *escapedLog = [logPath stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
    NSString *script = [NSString stringWithFormat:
        @"#!/bin/sh\n"
        @"while IFS= read -r line; do\n"
        @"  printf '%%s\\n' \"$line\" >> '%@'\n"
        @"done\n", escapedLog];
    [script writeToFile:scriptPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    chmod(scriptPath.fileSystemRepresentation, 0755);
    return scriptPath;
}

static NSArray<NSDictionary<NSString *, id> *> *WAReadCapturedNDJSON(NSString *logPath) {
    NSString *raw = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:nil];
    if (!raw.length) return @[];
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray new];
    for (NSString *line in [raw componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (!line.length) continue;
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            [out addObject:obj];
        }
    }
    return out;
}

#pragma mark - 1. Sync Bridge NDJSON Parsing & Partial Chat Merge

MC_TEST(Foundation_BridgeNDJSONAndPartialChatBatch) {
    NSURL *dir = MCTestMakeTempDir(@"bridge-ndjson");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"bridge.sqlite"]];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:store];

    void (^feed)(NSString *) = ^(NSString *jsonLine) {
        [bridge ingestNDJSONLine:jsonLine];
        MCTestPumpRunLoop(0.015);
        WAFlushStoreChanges();
    };

    // 1. QR & connection state (exact core/wire.go NDJSON schema)
    feed(@"{\"evt\":\"qr\",\"code\":\"2@TESTQRPAYLOAD\",\"timeout_sec\":60}");
    MCExpectEqualInt(store.connectionState, WAConnectionQR);
    MCExpectEqualStr(store.qrCode, @"2@TESTQRPAYLOAD");

    feed(@"{\"evt\":\"state\",\"state\":\"connected\",\"self_jid\":\"15550009999@s.whatsapp.net\",\"push_name\":\"Davi\"}");
    MCExpectEqualInt(store.connectionState, WAConnectionConnected);
    MCExpectEqualStr(store.selfJID, @"15550009999@s.whatsapp.net");
    MCExpectEqualStr(store.pushName, @"Davi");

    // 2. Full chats_batch with pinned=true, muted_until_ms=-1, unread_count=5
    feed(@"{\"evt\":\"chats_batch\",\"chats\":[{\"jid\":\"15557770001@s.whatsapp.net\",\"name\":\"VIP Contact\",\"pinned\":true,\"muted_until_ms\":-1,\"unread_count\":5,\"last_msg_ts_ms\":1760000500000,\"last_msg_text\":\"Important\"}]}");
    WAChat *initial = [store chatWithJID:@"15557770001@s.whatsapp.net"];
    MCExpect(initial != nil, @"Initial chat missing");
    MCExpect(initial.pinned, @"Initial chat should be pinned");
    MCExpect(initial.muted, @"Initial chat should be muted");
    MCExpectEqualInt(initial.unreadCount, 5);

    // 3. Partial chats_batch updating ONLY name (omitting pinned, muted_until_ms, unread_count) must NOT clobber them!
    feed(@"{\"evt\":\"chats_batch\",\"chats\":[{\"jid\":\"15557770001@s.whatsapp.net\",\"name\":\"VIP Renamed\"}]}");
    WAChat *merged = [store chatWithJID:@"15557770001@s.whatsapp.net"];
    MCExpectEqualStr(merged.name, @"VIP Renamed");
    MCExpect(merged.pinned, @"Partial chats_batch clobbered pinned!");
    MCExpect(merged.muted, @"Partial chats_batch clobbered muted!");
    MCExpectEqualInt(merged.unreadCount, 5);

    // 4. Incoming message + presence + receipt
    [store selectChatWithJID:@"15557770001@s.whatsapp.net"];
    feed(@"{\"evt\":\"message\",\"message\":{\"id\":\"srv-m1\",\"chat_jid\":\"15557770001@s.whatsapp.net\",\"sender_jid\":\"15557770001@s.whatsapp.net\",\"from_me\":true,\"ts_ms\":1760000505000,\"kind\":\"text\",\"status\":\"sent\",\"text\":\"NDJSON live test\"}}");
    MCExpectEqualInt(store.activeMessages.count, 1);

    feed(@"{\"evt\":\"receipt\",\"chat_jid\":\"15557770001@s.whatsapp.net\",\"msg_ids\":[\"srv-m1\"],\"status\":\"read\",\"ts_ms\":1760000506000}");
    MCExpectEqualInt(store.activeMessages.firstObject.status, WAMessageStatusRead);

    feed(@"{\"evt\":\"presence\",\"chat_jid\":\"15557770001@s.whatsapp.net\",\"sender_jid\":\"15557770001@s.whatsapp.net\",\"state\":\"composing\"}");
    MCExpectEqualStr(store.presenceByChatJID[@"15557770001@s.whatsapp.net"], @"typing...");

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 2. Mock Protocol Client

MC_TEST(Foundation_MockProtocolClient) {
    WAStore *store = [[WAStore alloc] initWithDatabase:nil];
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    mock.autoAck = YES;
    MCExpectEqualInt(mock.corePID, 0);

    [mock startWithDataDirectory:@"/tmp/mock-wa"];
    MCExpectEqualInt(store.connectionState, WAConnectionConnected);
    MCExpectEqualStr(mock.startedDataDirectory, @"/tmp/mock-wa");

    NSString *jid = @"15554443333@s.whatsapp.net";
    [store upsertChats:@[ WATestMakeChat(jid, @"Mock Peer", NO, 1760000000000LL, 1, NO, NO, NO, nil) ]];
    [store selectChatWithJID:jid];

    WAMessage *opt = [[WAMessage alloc] initWithMsgID:@"local-r1"
                                              chatJID:jid
                                            senderJID:store.selfJID
                                           senderName:@"Mock"
                                               fromMe:YES
                                          timestampMs:1760000001000LL
                                                 kind:WAMessageKindText
                                               status:WAMessageStatusPending
                                                 text:@"Ping"
                                              caption:nil
                                            replyToID:nil
                                      replySenderName:nil
                                         replyPreview:nil
                                                media:nil
                                            reactions:nil
                                               edited:NO
                                           localReqID:@"r1"];
    [store insertOptimisticMessage:opt];
    [mock sendText:@"Ping" toChat:jid replyTo:nil reqID:@"r1"];
    WAFlushStoreChanges();

    MCExpectEqualInt(store.activeMessages.count, 1);
    MCExpectEqualStr(store.activeMessages[0].msgID, @"srv-r1");
    MCExpectEqualInt(store.activeMessages[0].status, WAMessageStatusDelivered);

    [mock simulateIncomingMessage:WATestMakeMessage(@"in-1", jid, NO, 1760000002000LL, @"Pong", WAMessageStatusDelivered)];
    WAFlushStoreChanges();
    MCExpectEqualInt(store.activeMessages.count, 2);
    [mock trimMemory];
    MCExpectEqualStr(mock.recordedCommands.lastObject[@"cmd"], @"trim");
    MCExpect(mock.recordedCommands.count >= 3, @"Commands should be recorded");

    [mock resetCommands];
    MCExpectEqualInt(mock.recordedCommands.count, 0);
}

#pragma mark - 3. Bridge QR/Pair Preserve, Events, Logout, Commands & Subprocess Stop

MC_TEST(Foundation_R1BridgeEventsLogoutAndSubprocess) {
    NSURL *dir = MCTestMakeTempDir(@"r1-bridge");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"bridge.sqlite"]];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:store];

    __block NSString *failedAvatarJID = nil;
    __block BOOL externalLogoutFired = NO;
    bridge.onAvatarFetchFailed = ^(NSString *jid) { failedAvatarJID = jid; };
    bridge.onExternalLogout = ^{ externalLogoutFired = YES; };

    void (^feed)(NSString *) = ^(NSString *jsonLine) {
        [bridge ingestNDJSONLine:jsonLine];
        MCTestPumpRunLoop(0.015);
        WAFlushStoreChanges();
    };

    // QR and pair_code must not clobber each other!
    feed(@"{\"evt\":\"qr\",\"code\":\"QR-1\"}");
    feed(@"{\"evt\":\"pair_code\",\"code\":\"PAIR-1234\"}");
    MCExpectEqualStr(store.qrCode, @"QR-1");
    MCExpectEqualStr(store.pairCode, @"PAIR-1234");
    feed(@"{\"evt\":\"qr\",\"code\":\"QR-2\"}");
    MCExpectEqualStr(store.qrCode, @"QR-2");
    MCExpectEqualStr(store.pairCode, @"PAIR-1234");
    feed(@"{\"evt\":\"pair_code\",\"error\":\"rate limited\"}");
    MCExpectEqualStr(store.qrCode, @"QR-2");
    MCExpectEqualStr(store.statusMessage, @"rate limited");

    // Stale chats_batch must NOT overwrite newer preview
    feed(@"{\"evt\":\"chats_batch\",\"chats\":[{\"jid\":\"15551110009@s.whatsapp.net\",\"name\":\"Bob\",\"unread_count\":2,\"last_msg_ts_ms\":1760000900000,\"last_msg_text\":\"Newer preview\"}]}");
    feed(@"{\"evt\":\"chats_batch\",\"chats\":[{\"jid\":\"15551110009@s.whatsapp.net\",\"last_msg_ts_ms\":1760000100000,\"last_msg_text\":\"Stale preview\"}]}");
    MCExpectEqualStr([store chatWithJID:@"15551110009@s.whatsapp.net"].lastMessagePreview, @"Newer preview");

    // avatar_ready error triggers onAvatarFetchFailed
    feed(@"{\"evt\":\"avatar_ready\",\"jid\":\"15551110009@s.whatsapp.net\",\"error\":\"not found\"}");
    MCExpectEqualStr(failedAvatarJID, @"15551110009@s.whatsapp.net");

    // read_self marks chat read; delete_for_me removes message locally
    feed(@"{\"evt\":\"message\",\"message\":{\"id\":\"m-delme\",\"chat_jid\":\"15551110009@s.whatsapp.net\",\"sender_jid\":\"15551110009@s.whatsapp.net\",\"from_me\":false,\"ts_ms\":1760000905000,\"kind\":\"text\",\"status\":\"delivered\",\"text\":\"Vanish\"}}");
    feed(@"{\"evt\":\"read_self\",\"chat_jid\":\"15551110009@s.whatsapp.net\"}");
    MCExpectEqualInt([store chatWithJID:@"15551110009@s.whatsapp.net"].unreadCount, 0);

    [store selectChatWithJID:@"15551110009@s.whatsapp.net"];
    MCExpectEqualInt(store.activeMessages.count, 1);
    feed(@"{\"evt\":\"delete_for_me\",\"chat_jid\":\"15551110009@s.whatsapp.net\",\"msg_id\":\"m-delme\"}");
    MCExpectEqualInt(store.activeMessages.count, 0);

    // state:logged_out clears store & fires onExternalLogout
    feed(@"{\"evt\":\"state\",\"state\":\"logged_out\",\"reason\":\"unlinked\"}");
    MCExpect(externalLogoutFired, @"onExternalLogout should have fired");
    MCExpectEqualInt(store.chats.count, 0);
    MCExpectEqualInt(store.connectionState, WAConnectionLoggedOut);

    // Subprocess start + stopAndWaitWithTimeout reaps child cleanly without hanging
    NSString *scriptPath = [dir.path stringByAppendingPathComponent:@"mock_helper.sh"];
    [@"#!/bin/sh\necho '{\"evt\":\"pong\"}'\nsleep 30\n" writeToFile:scriptPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    chmod(scriptPath.fileSystemRepresentation, 0755);

    bridge.helperPath = scriptPath;
    [bridge startWithDataDirectory:dir.path];
    MCExpect(MCTestWaitUntil(1.0, ^BOOL { return bridge.isRunning && bridge.corePID > 0; }),
             @"Mock helper subprocess should be running");
    [bridge stopAndWaitWithTimeout:0.5];
    MCExpect(!bridge.isRunning, @"Bridge must not be running after stopAndWaitWithTimeout:");
    MCExpectEqualInt(bridge.corePID, 0);

    // Mock protocol client commands & sender_jid omission on fromMe
    WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
    [mock pinChat:@"1@s.whatsapp.net" pinned:YES];
    [mock muteChat:@"1@s.whatsapp.net" muted:YES];
    [mock archiveChat:@"1@s.whatsapp.net" archived:YES];
    [mock subscribePresenceForJID:@"1@s.whatsapp.net"];
    WAMessage *ownMsg = WATestMakeMessage(@"own-1", @"1@s.whatsapp.net", YES, 1760000000000LL, @"Mine", WAMessageStatusSent);
    [mock sendReaction:@"👍" toMessage:ownMsg reqID:@"rx-1"];
    [mock deleteMessage:ownMsg forEveryone:YES reqID:@"del-1"];
    for (NSDictionary *cmd in mock.recordedCommands) {
        if ([cmd[@"cmd"] isEqualToString:@"send_reaction"] || [cmd[@"cmd"] isEqualToString:@"delete_message"]) {
            MCExpect(cmd[@"sender_jid"] == nil, @"fromMe command must omit sender_jid");
        }
    }
    MCExpectEqualInt(mock.recordedCommands.count, 6);

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 4. WASyncBridge mark_read Empty msg_ids Wire Test

MC_TEST(Foundation_BridgeMarkReadEmptyMsgIDsWire) {
    NSURL *dir = MCTestMakeTempDir(@"wire-mark-read");
    NSString *logPath = [dir.path stringByAppendingPathComponent:@"stdin.ndjson"];
    NSString *helperPath = WAWriteWireCaptureHelper(dir, @"capture.sh", logPath);

    WAStore *store = [[WAStore alloc] initWithDatabase:nil];
    WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:store];
    bridge.helperPath = helperPath;
    [bridge startWithDataDirectory:dir.path];
    MCExpect(MCTestWaitUntil(1.0, ^{ return bridge.isRunning; }), @"Capture helper did not start");

    NSString *jid = @"15551112222@s.whatsapp.net";
    [bridge markChatRead:jid messageIDs:@[] senderJID:nil];
    [bridge markChatRead:@"12036300001@g.us" messageIDs:@[ @"g-1", @"g-2" ] senderJID:@"15559990001@s.whatsapp.net"];
    [bridge markChatRead:jid messageIDs:@[ @"m-self" ] senderJID:kWASelfPlaceholderJID];

    BOOL gotAll = MCTestWaitUntil(1.5, ^BOOL {
        NSArray<NSDictionary<NSString *, id> *> *cmds = WAReadCapturedNDJSON(logPath);
        NSUInteger markReads = 0;
        for (NSDictionary *c in cmds) {
            if ([c[@"cmd"] isEqualToString:@"mark_read"]) markReads++;
        }
        return markReads >= 3;
    });
    [bridge stopAndWaitWithTimeout:1.0];
    MCExpect(gotAll, @"Expected all 3 mark_read commands on stdin wire");

    NSMutableArray<NSDictionary<NSString *, id> *> *reads = [NSMutableArray new];
    for (NSDictionary *c in WAReadCapturedNDJSON(logPath)) {
        if ([c[@"cmd"] isEqualToString:@"mark_read"]) [reads addObject:c];
    }
    MCExpectEqualInt(reads.count, 3);
    // 1. Empty msgIDs must STILL emit mark_read (not silently dropped).
    MCExpectEqualStr(reads[0][@"chat_jid"], jid);
    MCExpect(reads[0][@"msg_ids"] == nil, @"Empty msg_ids should omit msg_ids field for appstate fallback");
    MCExpect(reads[0][@"sender_jid"] == nil, @"nil senderJID should omit sender_jid");
    // 2. Group receipt preserves msg_ids and sender_jid.
    MCExpectEqualStr(reads[1][@"chat_jid"], @"12036300001@g.us");
    MCExpectEqualStr(reads[1][@"sender_jid"], @"15559990001@s.whatsapp.net");
    MCExpectEqualInt([(NSArray *)reads[1][@"msg_ids"] count], 2);
    // 3. Placeholder self sender JID must be omitted.
    MCExpect(reads[2][@"sender_jid"] == nil, @"kWASelfPlaceholderJID must never be emitted as sender_jid");

    MCTestRemoveTempDir(dir);
}

#pragma mark - 5. WASyncBridge subscribe_presence Wire Test

MC_TEST(Foundation_BridgeSubscribePresenceWire) {
    NSURL *dir = MCTestMakeTempDir(@"wire-sub-pres");
    NSString *logPath = [dir.path stringByAppendingPathComponent:@"stdin.ndjson"];
    NSString *helperPath = WAWriteWireCaptureHelper(dir, @"capture.sh", logPath);

    WAStore *store = [[WAStore alloc] initWithDatabase:nil];
    WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:store];
    bridge.helperPath = helperPath;
    [bridge startWithDataDirectory:dir.path];
    MCExpect(MCTestWaitUntil(1.0, ^{ return bridge.isRunning; }), @"Capture helper did not start");

    NSString *peer = @"15553334444@s.whatsapp.net";
    [bridge subscribePresenceForJID:peer];

    BOOL gotSub = MCTestWaitUntil(1.5, ^{
        for (NSDictionary *c in WAReadCapturedNDJSON(logPath)) {
            if ([c[@"cmd"] isEqualToString:@"subscribe_presence"]) return YES;
        }
        return NO;
    });
    [bridge stopAndWaitWithTimeout:1.0];
    MCExpect(gotSub, @"Expected subscribe_presence command on stdin wire");

    NSDictionary *subCmd = nil;
    for (NSDictionary *c in WAReadCapturedNDJSON(logPath)) {
        if ([c[@"cmd"] isEqualToString:@"subscribe_presence"]) subCmd = c;
    }
    MCExpect(subCmd != nil, @"subscribe_presence record missing");
    MCExpectEqualStr(subCmd[@"chat_jid"], peer);
    MCExpect(subCmd[@"jid"] == nil, @"subscribe_presence must emit chat_jid (not legacy jid)");

    MCTestRemoveTempDir(dir);
}

#pragma mark - 6. WASyncBridge stream_replaced State & No Auto-Reconnect

MC_TEST(Foundation_BridgeStreamReplacedStateNoAutoReconnect) {
    NSURL *dir = MCTestMakeTempDir(@"wire-stream-replaced");
    NSString *logPath = [dir.path stringByAppendingPathComponent:@"stdin.ndjson"];
    NSString *helperPath = WAWriteWireCaptureHelper(dir, @"capture.sh", logPath);

    WAStore *store = [[WAStore alloc] initWithDatabase:nil];
    WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:store];
    bridge.helperPath = helperPath;
    [bridge startWithDataDirectory:dir.path];
    MCExpect(MCTestWaitUntil(1.0, ^BOOL { return bridge.isRunning; }), @"Helper did not start");
    BOOL sawInitialStart = MCTestWaitUntil(1.5, ^BOOL {
        for (NSDictionary *c in WAReadCapturedNDJSON(logPath)) {
            if ([c[@"cmd"] isEqualToString:@"start"]) return YES;
        }
        return NO;
    });
    MCExpect(sawInitialStart, @"Expected initial start command on stdin wire");
    MCTestPumpRunLoop(0.02);
    WAFlushStoreChanges();

    // 1. stream_replaced transitions store to WAConnectionStreamReplaced.
    [bridge ingestNDJSONLine:@"{\"evt\":\"state\",\"state\":\"stream_replaced\",\"reason\":\"session replaced elsewhere\"}"];
    MCTestPumpRunLoop(0.02);
    WAFlushStoreChanges();
    MCExpectEqualInt(store.connectionState, WAConnectionStreamReplaced);
    MCExpectEqualStr(store.statusMessage, @"session replaced elsewhere");

    // 2. Trailing disconnected event MUST NOT overwrite WAConnectionStreamReplaced or trigger auto-reconnect!
    [bridge ingestNDJSONLine:@"{\"evt\":\"state\",\"state\":\"disconnected\",\"reason\":\"connect: closed\",\"rolled_back\":true}"];
    MCTestPumpRunLoop(0.04);
    WAFlushStoreChanges();
    MCExpectEqualInt(store.connectionState, WAConnectionStreamReplaced);

    NSUInteger startOrReconnectBefore = 0;
    for (NSDictionary *c in WAReadCapturedNDJSON(logPath)) {
        if ([c[@"cmd"] isEqualToString:@"start"] || [c[@"cmd"] isEqualToString:@"reconnect"]) {
            startOrReconnectBefore++;
        }
    }
    MCExpectEqualInt(startOrReconnectBefore, 1); // Only the initial start!

    // 3. Explicit manual reconnect clears stream_replaced and sends reconnect on the wire.
    [bridge reconnect];
    BOOL sawManualReconnect = MCTestWaitUntil(1.5, ^{
        for (NSDictionary *c in WAReadCapturedNDJSON(logPath)) {
            if ([c[@"cmd"] isEqualToString:@"reconnect"]) return YES;
        }
        return NO;
    });
    [bridge stopAndWaitWithTimeout:1.0];
    MCExpect(sawManualReconnect, @"Manual reconnect should clear stream_replaced and send reconnect command");

    MCTestRemoveTempDir(dir);
}

#pragma mark - 7. WASyncBridge trimMemory Wire Test

MC_TEST(Foundation_BridgeTrimMemoryWire) {
    NSURL *dir = MCTestMakeTempDir(@"wire-trim");
    NSString *logPath = [dir.path stringByAppendingPathComponent:@"stdin.ndjson"];
    NSString *helperPath = WAWriteWireCaptureHelper(dir, @"capture.sh", logPath);

    WAStore *store = [[WAStore alloc] initWithDatabase:nil];
    WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:store];
    bridge.helperPath = helperPath;

    // trimMemory while NOT running must be a no-op (must not queue stale trim before start).
    [bridge trimMemory];
    MCTestPumpRunLoop(0.02);

    [bridge startWithDataDirectory:dir.path];
    MCExpect(MCTestWaitUntil(1.0, ^{ return bridge.isRunning; }), @"Helper did not start");

    BOOL gotStart = MCTestWaitUntil(1.0, ^{
        for (NSDictionary *c in WAReadCapturedNDJSON(logPath)) {
            if ([c[@"cmd"] isEqualToString:@"start"]) return YES;
        }
        return NO;
    });
    MCExpect(gotStart, @"Expected initial start command");

    NSUInteger trimBefore = 0;
    for (NSDictionary *c in WAReadCapturedNDJSON(logPath)) {
        if ([c[@"cmd"] isEqualToString:@"trim"]) trimBefore++;
    }
    MCExpectEqualInt(trimBefore, 0);

    // trimMemory while running MUST emit {"cmd":"trim"}.
    [bridge trimMemory];
    BOOL gotTrim = MCTestWaitUntil(1.5, ^{
        for (NSDictionary *c in WAReadCapturedNDJSON(logPath)) {
            if ([c[@"cmd"] isEqualToString:@"trim"]) return YES;
        }
        return NO;
    });
    [bridge stopAndWaitWithTimeout:1.0];
    MCExpect(gotTrim, @"Expected {\"cmd\":\"trim\"} on stdin wire when running");

    MCTestRemoveTempDir(dir);
}

#endif
