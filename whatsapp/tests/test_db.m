// Domain model, SQLite WAL + FTS5 + v1->v3 migrations, KV, and WAStore cache/mutation unit tests.
#ifndef MC_RELEASE

#import <Foundation/Foundation.h>
#import <sqlite3.h>
#include <sys/stat.h>

#import "data/db.h"
#import "data/model.h"
#import "data/store.h"
#import "mc_test.h"
#import "mock_sync.h"

#pragma mark - Helpers

@interface WATestStoreObserver : NSObject <WAChangeObserver>
@property (nonatomic) NSUInteger deliveryCount;
@property (nonatomic, strong, nullable) WAChange *lastChange;
@end

@implementation WATestStoreObserver
- (void)storeChanged:(WAChange *)change {
    _deliveryCount++;
    _lastChange = change;
}
@end

#pragma mark - 1. Model Parsing & Pure-C Date Formatters

MC_TEST(Foundation_ModelParsingAndDateFormatters) {
    MCExpect(WAIsGroupJID(@"1203630123456@g.us"), @"Group JID should be recognized");
    MCExpect(!WAIsGroupJID(@"15551234567@s.whatsapp.net"), @"DM JID should not be group");
    MCExpect(WAFormatPhoneFromJID(@"5511999887766@s.whatsapp.net").length > 5, @"Phone formatting empty");
    MCExpectEqualStr(WAInitialsForName(@"Alice Bob"), @"AB");
    MCExpectEqualStr(WAInitialsForName(@"Charlie"), @"C");

    // Round-trip enums
    MCExpectEqualInt(WAMessageKindFromString(WAMessageKindToString(WAMessageKindPTT)), WAMessageKindPTT);
    MCExpectEqualInt(WAMessageKindFromString(WAMessageKindToString(WAMessageKindDocument)), WAMessageKindDocument);
    MCExpectEqualInt(WAMessageStatusFromString(WAMessageStatusToString(WAMessageStatusRead)), WAMessageStatusRead);
    MCExpectEqualInt(WAConnectionStateFromString(WAConnectionStateToString(WAConnectionQR)), WAConnectionQR);
    MCExpectEqualInt(WAConnectionStateFromString(WAConnectionStateToString(WAConnectionStreamReplaced)),
                     WAConnectionStreamReplaced);

    NSDictionary *chatDict = @{
        @"jid": @"15551112222@s.whatsapp.net",
        @"name": @"Davi Lima",
        @"unread_count": @4,
        @"pinned": @YES,
        @"muted": @NO,
        @"archived": @NO,
        @"last_msg_ts_ms": @1760000123456LL,
        @"last_msg_preview": @"See you soon",
    };
    WAChat *chat = WAParseChatFromDict(chatDict);
    MCExpect(chat != nil, @"Failed to parse chat dict");
    MCExpectEqualStr(chat.displayTitle, @"Davi Lima");
    MCExpectEqualInt(chat.unreadCount, 4);
    MCExpect(chat.pinned, @"Chat should be pinned");

    NSDictionary *msgDict = @{
        @"msg_id": @"srv-99",
        @"chat_jid": @"15551112222@s.whatsapp.net",
        @"sender_jid": @"15551112222@s.whatsapp.net",
        @"sender_name": @"Davi",
        @"from_me": @NO,
        @"ts_ms": @1760000123456LL,
        @"kind": @"image",
        @"status": @"delivered",
        @"caption": @"Sunset photo",
        @"media": @{
            @"media_type": @"image",
            @"mime": @"image/jpeg",
            @"file_len": @24576,
            @"width": @800,
            @"height": @600,
            @"file_name": @"sunset.jpg",
        },
        @"reactions": @[
            @{ @"emoji": @"❤️", @"sender_jid": @"me@s.whatsapp.net", @"ts_ms": @1760000124000LL }
        ],
    };
    WAMessage *msg = WAParseMessageFromDict(msgDict);
    MCExpect(msg != nil, @"Failed to parse message dict");
    MCExpectEqualInt(msg.kind, WAMessageKindImage);
    MCExpectEqualInt(msg.status, WAMessageStatusDelivered);
    MCExpect(msg.media != nil && msg.media.width == 800 && msg.media.height == 600, @"Media descriptor mismatch");
    MCExpectEqualInt(msg.reactions.count, 1);
    MCExpectEqualStr(msg.reactions.firstObject.emoji, @"❤️");
    MCExpect(msg.displayPreviewText.length > 0, @"displayPreviewText should be non-empty");

    // Pure-C timestamp formatters
    int64_t nowMs = (int64_t)([[NSDate date] timeIntervalSince1970] * 1000.0);
    MCExpect(WAFormatMessageTimeMs(nowMs).length >= 4, @"Message time format empty");
    MCExpect(WAFormatChatTimestampMs(nowMs).length >= 4, @"Chat timestamp format empty");
    MCExpect(WAFormatDateSeparatorMs(nowMs).length > 0, @"Date separator format empty");
    MCExpect(WAFormatDateSeparatorMs(nowMs - 86400000LL * 10LL).length > 0, @"Older date separator empty");
}

#pragma mark - 2. SQLite WAL & Persistence Across Reopen

MC_TEST(Foundation_DatabaseWALAndPersistence) {
    NSURL *dir = MCTestMakeTempDir(@"db-wal");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"test.sqlite"];

    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    MCExpect(db != nil, @"Failed to open WADatabase");
    MCExpectEqualStr(db.journalMode.lowercaseString, @"wal");
    MCExpectEqualInt(db.schemaVersion, 5);

    WAChat *c1 = WATestMakeChat(@"15550000001@s.whatsapp.net", @"Ana", NO, 1760000005000LL, 2, YES, NO, NO, nil);
    WAChat *c2 = WATestMakeChat(@"15550000002@s.whatsapp.net", @"Bruno", NO, 1760000010000LL, 0, NO, YES, NO, nil);
    [db upsertChats:@[ c1, c2 ]];
    [db upsertMessages:@[
        WATestMakeMessage(@"m1", c1.jid, NO, 1760000004000LL, @"First note", WAMessageStatusDelivered),
        WATestMakeMessage(@"m2", c1.jid, YES, 1760000005000LL, @"Second note", WAMessageStatusRead),
    ] isHistorySync:NO];
    [db setKV:@"340" forKey:@"sidebar_width"];
    [db setKV:c1.jid forKey:@"last_active_chat_jid"];
    [db close];

    WADatabase *reopened = [WADatabase databaseAtURL:dbURL];
    MCExpect(reopened != nil, @"Failed to reopen WADatabase");
    NSArray<WAChat *> *chats = [reopened loadTopChatsLimit:20 includeArchived:NO];
    MCExpectEqualInt(chats.count, 2);
    // Pinned chat must come first even with older timestamp.
    MCExpectEqualStr(chats[0].jid, c1.jid);
    MCExpect(chats[0].pinned, @"Pinned state lost after reopen");
    MCExpectEqualStr(chats[1].jid, c2.jid);
    MCExpect(chats[1].muted, @"Muted state lost after reopen");

    NSArray<WAMessage *> *msgs = [reopened loadMessagesForChat:c1.jid limit:20];
    MCExpectEqualInt(msgs.count, 2);
    MCExpectEqualStr(msgs[0].msgID, @"m1");
    MCExpectEqualStr(msgs[1].msgID, @"m2");
    MCExpectEqualStr([reopened kvForKey:@"sidebar_width"], @"340");
    MCExpectEqualStr([reopened kvForKey:@"last_active_chat_jid"], c1.jid);

    [reopened close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 3. SQLite FTS5 Diacritic-Insensitive Search

MC_TEST(Foundation_DatabaseFTS5DiacriticSearch) {
    NSURL *dir = MCTestMakeTempDir(@"db-fts");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"fts.sqlite"]];
    MCExpect(db != nil, @"Failed to open DB");

    NSString *jid = @"5511988887777@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Maria", NO, 1760000020000LL, 0, NO, NO, NO, nil) ]];
    [db upsertMessages:@[
        WATestMakeMessage(@"f1", jid, NO, 1760000001000LL, @"Vamos tomar um café em São Paulo hoje!", WAMessageStatusDelivered),
        WATestMakeMessage(@"f2", jid, YES, 1760000002000LL, @"A reunião de orçamento começa às 14h.", WAMessageStatusSent),
        WATestMakeMessage(@"f3", jid, NO, 1760000003000LL, @"Secret message to revoke", WAMessageStatusDelivered),
    ] isHistorySync:NO];

    NSArray<WASearchHit *> *cafeHits = [db searchFTS:@"cafe" limit:10];
    MCExpectEqualInt(cafeHits.count, 1);
    MCExpectEqualStr(cafeHits[0].msgID, @"f1");

    NSArray<WASearchHit *> *spHits = [db searchFTS:@"sao paulo" limit:10];
    MCExpectEqualInt(spHits.count, 1);
    MCExpectEqualStr(spHits[0].msgID, @"f1");

    NSArray<WASearchHit *> *orcHits = [db searchFTS:@"orcamento" limit:10];
    MCExpectEqualInt(orcHits.count, 1);
    MCExpectEqualStr(orcHits[0].msgID, @"f2");

    // Revoking must remove message content from FTS5 index.
    [db revokeMessageInChat:jid msgID:@"f3"];
    NSArray<WASearchHit *> *revokedHits = [db searchFTS:@"Secret" limit:10];
    MCExpectEqualInt(revokedHits.count, 0);

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 4. Optimistic Reconciliation & Monotonic Receipts

MC_TEST(Foundation_DatabaseOptimisticReconciliationAndReceipts) {
    NSURL *dir = MCTestMakeTempDir(@"db-opt");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"opt.sqlite"]];
    NSString *jid = @"15551002000@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Peer", NO, 1760000000000LL, 0, NO, NO, NO, nil) ]];

    WAMessage *opt = [[WAMessage alloc] initWithMsgID:@"local-req-1"
                                              chatJID:jid
                                            senderJID:@"me@s.whatsapp.net"
                                           senderName:@"Me"
                                               fromMe:YES
                                          timestampMs:1760000001000LL
                                                 kind:WAMessageKindText
                                               status:WAMessageStatusPending
                                                 text:@"Optimistic hello"
                                              caption:nil
                                            replyToID:nil
                                      replySenderName:nil
                                         replyPreview:nil
                                                media:nil
                                            reactions:nil
                                               edited:NO
                                           localReqID:@"req-1"];
    [db insertOptimisticMessage:opt];

    WAMessage *reconciled = [db reconcileOptimisticRequestID:@"req-1"
                                             withServerMsgID:@"srv-101"
                                                 timestampMs:1760000001500LL
                                                      status:WAMessageStatusSent];
    MCExpect(reconciled != nil, @"Reconciliation returned nil");
    MCExpectEqualStr(reconciled.msgID, @"srv-101");
    MCExpectEqualInt(reconciled.status, WAMessageStatusSent);

    NSArray<WAMessage *> *msgs = [db loadMessagesForChat:jid limit:10];
    MCExpectEqualInt(msgs.count, 1);
    MCExpectEqualStr(msgs[0].msgID, @"srv-101");

    // Monotonic upgrades: Sent -> Delivered -> Read -> Played
    [db applyReceiptForChat:jid msgIDs:@[ @"srv-101" ] status:WAMessageStatusDelivered];
    [db applyReceiptForChat:jid msgIDs:@[ @"srv-101" ] status:WAMessageStatusRead];
    // Attempt regression: Read -> Delivered must NOT downgrade!
    [db applyReceiptForChat:jid msgIDs:@[ @"srv-101" ] status:WAMessageStatusDelivered];

    msgs = [db loadMessagesForChat:jid limit:10];
    MCExpectEqualInt(msgs[0].status, WAMessageStatusRead);

    [db applyReceiptForChat:jid msgIDs:@[ @"srv-101" ] status:WAMessageStatusPlayed];
    msgs = [db loadMessagesForChat:jid limit:10];
    MCExpectEqualInt(msgs[0].status, WAMessageStatusPlayed);

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 5. Reactions Add/Update/Remove & Revocation

MC_TEST(Foundation_DatabaseReactionsAndRevocation) {
    NSURL *dir = MCTestMakeTempDir(@"db-rx");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"rx.sqlite"]];
    NSString *jid = @"15553334444@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Elena", NO, 1760000000000LL, 0, NO, NO, NO, nil) ]];
    [db upsertMessages:@[ WATestMakeMessage(@"m-rx", jid, NO, 1760000001000LL, @"React to me", WAMessageStatusDelivered) ]
         isHistorySync:NO];

    WAReaction *r1 = [[WAReaction alloc] initWithEmoji:@"👍" senderJID:@"me@s.whatsapp.net" timestampMs:1760000002000LL];
    WAReaction *r2 = [[WAReaction alloc] initWithEmoji:@"🔥" senderJID:jid timestampMs:1760000003000LL];
    [db applyReaction:r1 chatJID:jid targetMsgID:@"m-rx"];
    NSArray<WAReaction *> *afterTwo = [db applyReaction:r2 chatJID:jid targetMsgID:@"m-rx"];
    MCExpectEqualInt(afterTwo.count, 2);

    // Replace sender's emoji
    WAReaction *r1Updated = [[WAReaction alloc] initWithEmoji:@"🎉" senderJID:@"me@s.whatsapp.net" timestampMs:1760000004000LL];
    NSArray<WAReaction *> *afterUpdate = [db applyReaction:r1Updated chatJID:jid targetMsgID:@"m-rx"];
    MCExpectEqualInt(afterUpdate.count, 2);

    // Remove sender's reaction using empty emoji
    WAReaction *r1Remove = [[WAReaction alloc] initWithEmoji:@"" senderJID:@"me@s.whatsapp.net" timestampMs:1760000005000LL];
    NSArray<WAReaction *> *afterRemove = [db applyReaction:r1Remove chatJID:jid targetMsgID:@"m-rx"];
    MCExpectEqualInt(afterRemove.count, 1);
    MCExpectEqualStr(afterRemove[0].emoji, @"🔥");

    [db revokeMessageInChat:jid msgID:@"m-rx"];
    NSArray<WAMessage *> *reloaded = [db loadMessagesForChat:jid limit:10];
    MCExpectEqualInt(reloaded.count, 1);
    MCExpectEqualInt(reloaded[0].kind, WAMessageKindRevoked);
    MCExpect(reloaded[0].text.length == 0, @"Revoked message text should be cleared");

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 6. Store Top-50 Boot & Bounded LRU Cache

MC_TEST(Foundation_StoreBootTop50AndLRUCache) {
    NSURL *dir = MCTestMakeTempDir(@"store-lru");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"store.sqlite"];
    WADatabase *db = [WADatabase databaseAtURL:dbURL];

    NSMutableArray<WAChat *> *chats = [NSMutableArray arrayWithCapacity:70];
    NSMutableArray<WAMessage *> *msgs = [NSMutableArray arrayWithCapacity:6];
    for (NSUInteger i = 0; i < 70; i++) {
        NSString *jid = [NSString stringWithFormat:@"1555000%04lu@s.whatsapp.net", (unsigned long)i];
        BOOL pinned = (i < 3);
        BOOL archived = (i >= 65);
        int64_t ts = 1760000000000LL + (int64_t)(70 - i) * 1000LL;
        [chats addObject:WATestMakeChat(jid, [NSString stringWithFormat:@"Chat %lu", (unsigned long)i],
                                        NO, ts, (i < 5 ? 1 : 0), pinned, NO, archived, nil)];
        if (i < 6) {
            [msgs addObject:WATestMakeMessage([NSString stringWithFormat:@"msg-%lu", (unsigned long)i],
                                              jid, NO, ts,
                                              [NSString stringWithFormat:@"Hello from chat %lu", (unsigned long)i],
                                              WAMessageStatusDelivered)];
        }
    }
    [db upsertChats:chats];
    [db upsertMessages:msgs isHistorySync:YES];
    [db close];

    WADatabase *bootDB = [WADatabase databaseAtURL:dbURL];
    WAStore *store = [[WAStore alloc] initWithDatabase:bootDB];
    MCExpectEqualInt(store.chats.count, 50);
    MCExpect(store.chats[0].pinned && store.chats[1].pinned && store.chats[2].pinned, @"Top 3 should be pinned");
    MCExpect(!store.chats[3].pinned, @"4th chat should not be pinned");

    // Visit 6 chats (> active+2 LRU cap) and verify seamless SQLite reload when returning to chat 0.
    for (NSUInteger i = 0; i < 6; i++) {
        NSString *jid = [NSString stringWithFormat:@"1555000%04lu@s.whatsapp.net", (unsigned long)i];
        [store selectChatWithJID:jid];
        MCExpectEqualInt(store.activeMessages.count, 1);
    }
    [store selectChatWithJID:@"15550000000@s.whatsapp.net"];
    MCExpectEqualInt(store.activeMessages.count, 1);
    MCExpectEqualStr(store.activeMessages[0].msgID, @"msg-0");

    [bootDB close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 7. Store +40 History Pagination & Coalesced Delivery

MC_TEST(Foundation_StorePaginationAndCoalescing) {
    NSURL *dir = MCTestMakeTempDir(@"store-page");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"page.sqlite"];
    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    NSString *jid = @"15559998888@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Long Thread", NO, 1760000095000LL, 0, NO, NO, NO, nil) ]];

    NSMutableArray<WAMessage *> *seed = [NSMutableArray arrayWithCapacity:95];
    for (NSUInteger i = 0; i < 95; i++) {
        [seed addObject:WATestMakeMessage([NSString stringWithFormat:@"p-%03lu", (unsigned long)i],
                                          jid, (i % 2 == 0),
                                          1760000000000LL + (int64_t)i * 1000LL,
                                          [NSString stringWithFormat:@"Message #%lu", (unsigned long)i],
                                          WAMessageStatusDelivered)];
    }
    [db upsertMessages:seed isHistorySync:YES];
    [db setKV:jid forKey:@"last_active_chat_jid"];
    [db close];

    WADatabase *bootDB = [WADatabase databaseAtURL:dbURL];
    WAStore *store = [[WAStore alloc] initWithDatabase:bootDB];
    MCExpectEqualInt(store.activeMessages.count, 40);
    MCExpect(store.hasMoreOlderMessagesForActiveChat, @"Should have older history pages");
    MCExpectEqualStr(store.activeMessages.firstObject.msgID, @"p-055");
    MCExpectEqualStr(store.activeMessages.lastObject.msgID, @"p-094");

    NSUInteger added1 = [store loadOlderMessagesForActiveChat];
    MCExpectEqualInt(added1, 40);
    MCExpectEqualInt(store.activeMessages.count, 80);
    MCExpectEqualStr(store.activeMessages.firstObject.msgID, @"p-015");

    NSUInteger added2 = [store loadOlderMessagesForActiveChat];
    MCExpectEqualInt(added2, 15);
    MCExpectEqualInt(store.activeMessages.count, 95);
    MCExpectEqualStr(store.activeMessages.firstObject.msgID, @"p-000");
    MCExpect(!store.hasMoreOlderMessagesForActiveChat, @"History should be exhausted now");

    // Verify ascending chronological order across all 95 messages
    for (NSUInteger i = 1; i < store.activeMessages.count; i++) {
        MCExpect(store.activeMessages[i - 1].timestampMs <= store.activeMessages[i].timestampMs,
                 @"Messages must remain strictly ascending");
    }

    // Coalescing: 10 rapid mutations must collapse into 1 observer delivery on WAFlushStoreChanges()
    WATestStoreObserver *obs = [WATestStoreObserver new];
    [store addObserver:obs];
    WAFlushStoreChanges();
    obs.deliveryCount = 0;

    for (int i = 0; i < 10; i++) {
        [store setPresence:(i % 2 == 0 ? @"typing..." : nil) forChatJID:jid];
    }
    WAFlushStoreChanges();
    MCExpectEqualInt(obs.deliveryCount, 1);
    MCExpect(obs.lastChange.presenceChanged, @"Coalesced change should report presenceChanged");

    [store removeObserver:obs];
    [bootDB close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 8. Store Memory Trim

MC_TEST(Foundation_StoreTrimMemory) {
    NSURL *dir = MCTestMakeTempDir(@"store-trim");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"trim.sqlite"]];
    NSString *jidA = @"15551110001@s.whatsapp.net";
    NSString *jidB = @"15551110002@s.whatsapp.net";
    [db upsertChats:@[
        WATestMakeChat(jidA, @"Alpha", NO, 1760000100000LL, 0, NO, NO, NO, nil),
        WATestMakeChat(jidB, @"Beta", NO, 1760000090000LL, 0, NO, NO, NO, nil),
    ]];
    NSMutableArray<WAMessage *> *msgs = [NSMutableArray arrayWithCapacity:65];
    for (NSUInteger i = 0; i < 60; i++) {
        [msgs addObject:WATestMakeMessage([NSString stringWithFormat:@"a-%lu", (unsigned long)i],
                                          jidA, NO, 1760000000000LL + (int64_t)i * 1000LL, @"A msg", WAMessageStatusDelivered)];
    }
    [msgs addObject:WATestMakeMessage(@"b-0", jidB, NO, 1760000080000LL, @"B msg", WAMessageStatusDelivered)];
    [db upsertMessages:msgs isHistorySync:YES];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    [store selectChatWithJID:jidB];
    [store selectChatWithJID:jidA];
    [store loadOlderMessagesForActiveChat];
    MCExpectEqualInt(store.activeMessages.count, 60);

    // Trim keeping active trims active back to 40 and drops other chats' buffers.
    [store trimMemoryKeepingActiveChat:YES];
    MCExpectEqualInt(store.activeMessages.count, 40);

    // Trim keeping none clears active cache, then re-selecting restores seamlessly from SQLite.
    [store trimMemoryKeepingActiveChat:NO];
    MCExpectEqualInt(store.activeMessages.count, 0);
    [store selectChatWithJID:jidA];
    MCExpectEqualInt(store.activeMessages.count, 40);

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 9. Model: @lid JIDs & Document Caption Preview

MC_TEST(Foundation_R1ModelLIDAndDocumentCaption) {
    MCExpect(WAFormatPhoneFromJID(@"123456789012345@lid") == nil, @"@lid JID must return nil phone");
    MCExpect(WAFormatPhoneFromJID(@"999888777666555@LID") == nil, @"Uppercase @LID JID must return nil phone");
    MCExpect(WAFormatPhoneFromJID(nil) == nil, @"nil JID must return nil");

    WAChat *lidChat = WAParseChatFromDict(@{
        @"jid": @"123456789012345@lid",
        @"name": @"",
    });
    MCExpect(lidChat != nil, @"Parsed @lid chat should be non-nil");
    MCExpect(lidChat.phoneNumber == nil, @"@lid chat must not synthesize fake phoneNumber");
    MCExpectEqualStr(lidChat.displayTitle, @"123456789012345@lid");

    WAMediaDescriptor *docMedia = [[WAMediaDescriptor alloc] initWithMediaType:@"document"
                                                                      mimeType:@"application/pdf"
                                                                    directPath:nil
                                                                   mediaKeyB64:nil
                                                              fileEncSha256B64:nil
                                                                 fileSha256B64:nil
                                                                    fileLength:1024
                                                                         width:0
                                                                        height:0
                                                                   durationSec:0
                                                                      fileName:@"quarterly.pdf"
                                                                     localPath:nil
                                                                  waveformData:nil];
    WAMessage *docWithCaption = [[WAMessage alloc] initWithMsgID:@"d1"
                                                         chatJID:@"15550001111@s.whatsapp.net"
                                                       senderJID:nil
                                                      senderName:nil
                                                          fromMe:NO
                                                     timestampMs:1760000001000LL
                                                            kind:WAMessageKindDocument
                                                          status:WAMessageStatusDelivered
                                                            text:@"quarterly.pdf"
                                                         caption:@"Q4 Financial Report"
                                                       replyToID:nil
                                                 replySenderName:nil
                                                    replyPreview:nil
                                                           media:docMedia
                                                       reactions:nil
                                                          edited:NO
                                                      localReqID:nil];
    MCExpectEqualStr(docWithCaption.displayPreviewText, @"📎 Q4 Financial Report");

    WAMessage *docNoCaption = [[WAMessage alloc] initWithMsgID:@"d2"
                                                       chatJID:@"15550001111@s.whatsapp.net"
                                                     senderJID:nil
                                                    senderName:nil
                                                        fromMe:NO
                                                   timestampMs:1760000002000LL
                                                          kind:WAMessageKindDocument
                                                        status:WAMessageStatusDelivered
                                                          text:@"quarterly.pdf"
                                                       caption:nil
                                                     replyToID:nil
                                               replySenderName:nil
                                                  replyPreview:nil
                                                         media:docMedia
                                                     reactions:nil
                                                        edited:NO
                                                    localReqID:nil];
    MCExpectEqualStr(docNoCaption.displayPreviewText, @"quarterly.pdf");
}

#pragma mark - 10. Database Permissions, Schema Safety & Secure Clear

MC_TEST(Foundation_R1DatabasePermissionsAndSchemaSafety) {
    NSURL *dir = MCTestMakeTempDir(@"r1-db-perms");
    NSURL *subDir = [dir URLByAppendingPathComponent:@"protected" isDirectory:YES];
    NSURL *dbURL = [subDir URLByAppendingPathComponent:@"whatsapp.sqlite"];

    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    MCExpect(db != nil, @"Failed to open DB");

    struct stat dirSt;
    MCExpect(stat(subDir.fileSystemRepresentation, &dirSt) == 0, @"stat folder failed");
    MCExpectEqualInt((dirSt.st_mode & 0777), 0700);

    struct stat dbSt;
    MCExpect(stat(dbURL.fileSystemRepresentation, &dbSt) == 0, @"stat sqlite failed");
    MCExpectEqualInt((dbSt.st_mode & 0777), 0600);

    // Media files/avatars cleanup on clearAllData
    NSURL *mediaFiles = [subDir URLByAppendingPathComponent:@"media/files" isDirectory:YES];
    NSURL *mediaAvatars = [subDir URLByAppendingPathComponent:@"media/avatars" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:mediaFiles withIntermediateDirectories:YES attributes:nil error:nil];
    [NSFileManager.defaultManager createDirectoryAtURL:mediaAvatars withIntermediateDirectories:YES attributes:nil error:nil];
    [@"x" writeToURL:[mediaFiles URLByAppendingPathComponent:@"a.jpg"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"y" writeToURL:[mediaAvatars URLByAppendingPathComponent:@"b.jpg"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [db clearAllData];
    MCExpect(![NSFileManager.defaultManager fileExistsAtPath:mediaFiles.path], @"media/files should be wiped on clearAllData");
    MCExpect(![NSFileManager.defaultManager fileExistsAtPath:mediaAvatars.path], @"media/avatars should be wiped on clearAllData");
    [db close];

    // Newer schema version must NOT be wiped by databaseAtURL:
    sqlite3 *raw = NULL;
    MCExpectEqualInt(sqlite3_open(dbURL.fileSystemRepresentation, &raw), SQLITE_OK);
    MCExpectEqualInt(sqlite3_exec(raw, "PRAGMA user_version = 99;", NULL, NULL, NULL), SQLITE_OK);
    sqlite3_close(raw);

    WADatabase *futureOpen = [WADatabase databaseAtURL:dbURL];
    MCExpect(futureOpen == nil, @"Opening newer schema version must fail safely");
    MCExpectEqualInt(sqlite3_open(dbURL.fileSystemRepresentation, &raw), SQLITE_OK);
    sqlite3_stmt *st = NULL;
    int persistedVer = 0;
    if (sqlite3_prepare_v2(raw, "PRAGMA user_version;", -1, &st, NULL) == SQLITE_OK && sqlite3_step(st) == SQLITE_ROW) {
        persistedVer = sqlite3_column_int(st, 0);
    }
    sqlite3_finalize(st);
    sqlite3_close(raw);
    MCExpectEqualInt(persistedVer, 99);

    // Corrupt file (SQLITE_NOTADB) MUST recover by recreating DB cleanly.
    NSURL *corruptURL = [dir URLByAppendingPathComponent:@"corrupt.sqlite"];
    [@"definitely not a sqlite database header!" writeToURL:corruptURL atomically:YES encoding:NSUTF8StringEncoding error:nil];
    WADatabase *recovered = [WADatabase databaseAtURL:corruptURL];
    MCExpect(recovered != nil, @"Corrupt DB should auto-recover");
    [recovered close];

    MCTestRemoveTempDir(dir);
}

#pragma mark - 11. Status Rank Monotonicity, Same-Second Unread & Edit Timestamp Preservation

MC_TEST(Foundation_R1StatusRankUnreadAndEdits) {
    NSURL *dir = MCTestMakeTempDir(@"r1-status-unread");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"test.sqlite"]];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];

    NSString *jid = @"15558880001@s.whatsapp.net";
    [store upsertChats:@[ WATestMakeChat(jid, @"Alice", NO, 1760000000000LL, 0, NO, NO, NO, nil) ]];

    // Same-millisecond incoming messages must BOTH increment unread_count (not blocked by ts > prevLastTs).
    WAMessage *m1 = WATestMakeMessage(@"same-ts-1", jid, NO, 1760000005000LL, @"First burst", WAMessageStatusDelivered);
    WAMessage *m2 = WATestMakeMessage(@"same-ts-2", jid, NO, 1760000005000LL, @"Second burst", WAMessageStatusDelivered);
    [store upsertMessages:@[ m1, m2 ] isHistorySync:NO];
    MCExpectEqualInt([store chatWithJID:jid].unreadCount, 2);
    MCExpectEqualInt([db chatWithJID:jid].unreadCount, 2);

    // Re-upserting an existing message must NOT double-increment unread_count.
    [store upsertMessages:@[ m2 ] isHistorySync:NO];
    MCExpectEqualInt([store chatWithJID:jid].unreadCount, 2);
    MCExpectEqualInt([db chatWithJID:jid].unreadCount, 2);

    // Editing an older message preserves original timestamp and does NOT clobber latest chat preview.
    WAMessage *m3 = WATestMakeMessage(@"newer-3", jid, NO, 1760000010000LL, @"Newest msg", WAMessageStatusDelivered);
    [store upsertMessages:@[ m3 ] isHistorySync:NO];
    [store selectChatWithJID:jid];

    WAMessage *m1Edited = [[WAMessage alloc] initWithMsgID:@"same-ts-1"
                                                   chatJID:jid
                                                 senderJID:jid
                                                senderName:@"Alice"
                                                    fromMe:NO
                                               timestampMs:1760000099000LL
                                                      kind:WAMessageKindText
                                                    status:WAMessageStatusDelivered
                                                      text:@"First burst (edited)"
                                                   caption:nil
                                                 replyToID:nil
                                           replySenderName:nil
                                              replyPreview:nil
                                                     media:nil
                                                 reactions:nil
                                                    edited:YES
                                                localReqID:nil];
    [store upsertMessages:@[ m1Edited ] isHistorySync:NO];
    NSArray<WAMessage *> *dbMsgs = [db loadMessagesForChat:jid limit:10];
    MCExpectEqualInt(dbMsgs.count, 3);
    MCExpectEqualStr(dbMsgs[0].msgID, @"same-ts-1");
    MCExpectEqualInt(dbMsgs[0].timestampMs, 1760000005000LL);
    MCExpectEqualStr(dbMsgs[0].text, @"First burst (edited)");
    MCExpectEqualStr([db chatWithJID:jid].lastMessagePreview, @"Newest msg");

    // Status rank monotonicity: Pending -> Failed -> Sent -> Delivered -> Read; Failed MUST NOT overwrite Delivered/Read!
    WAMessage *outMsg = WATestMakeMessage(@"out-1", jid, YES, 1760000020000LL, @"Hi", WAMessageStatusPending);
    [store upsertMessages:@[ outMsg ] isHistorySync:NO];
    [store applyReceiptForChat:jid msgIDs:@[ @"out-1" ] status:WAMessageStatusFailed];
    MCExpectEqualInt([db loadMessagesForChat:jid limit:10].lastObject.status, WAMessageStatusFailed);

    [store applyReceiptForChat:jid msgIDs:@[ @"out-1" ] status:WAMessageStatusSent];
    MCExpectEqualInt([db loadMessagesForChat:jid limit:10].lastObject.status, WAMessageStatusSent);

    [store applyReceiptForChat:jid msgIDs:@[ @"out-1" ] status:WAMessageStatusDelivered];
    [store applyReceiptForChat:jid msgIDs:@[ @"out-1" ] status:WAMessageStatusFailed];
    MCExpectEqualInt([db loadMessagesForChat:jid limit:10].lastObject.status, WAMessageStatusDelivered);
    MCExpectEqualInt([store chatWithJID:jid].lastMessageStatus, WAMessageStatusDelivered);

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 12. Composite Keyset Pagination & Jump-To-Message

MC_TEST(Foundation_R1CompositePaginationAndLoadUntilMessage) {
    NSURL *dir = MCTestMakeTempDir(@"r1-keyset-jump");
    WADatabase *db = [WADatabase databaseAtURL:[dir URLByAppendingPathComponent:@"page.sqlite"]];
    NSString *jid = @"15559990001@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid, @"Burst Chat", NO, 1760000000000LL, 0, NO, NO, NO, nil) ]];

    // 100 messages with IDENTICAL timestamp to prove composite (ts_ms, msg_id) pagination drops zero rows.
    NSMutableArray<WAMessage *> *sameTs = [NSMutableArray arrayWithCapacity:100];
    for (NSUInteger i = 0; i < 100; i++) {
        [sameTs addObject:WATestMakeMessage([NSString stringWithFormat:@"s-%03lu", (unsigned long)i],
                                            jid, NO, 1760000000000LL,
                                            [NSString stringWithFormat:@"Same-ts #%lu", (unsigned long)i],
                                            WAMessageStatusDelivered)];
    }
    [db upsertMessages:sameTs isHistorySync:YES];

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    [store selectChatWithJID:jid];
    MCExpectEqualInt(store.activeMessages.count, 40);
    MCExpectEqualInt([store loadOlderMessagesForActiveChat], 40);
    MCExpectEqualInt([store loadOlderMessagesForActiveChat], 20);
    MCExpectEqualInt(store.activeMessages.count, 100);
    MCExpectEqualStr(store.activeMessages.firstObject.msgID, @"s-000");
    MCExpectEqualStr(store.activeMessages.lastObject.msgID, @"s-099");

    // Jump-to-message on a separate 150-message chat where target is far older than the initial 40-message window.
    NSString *jid2 = @"15559990002@s.whatsapp.net";
    [db upsertChats:@[ WATestMakeChat(jid2, @"Deep Thread", NO, 1760000150000LL, 0, NO, NO, NO, nil) ]];
    NSMutableArray<WAMessage *> *deep = [NSMutableArray arrayWithCapacity:150];
    for (NSUInteger i = 0; i < 150; i++) {
        [deep addObject:WATestMakeMessage([NSString stringWithFormat:@"j-%03lu", (unsigned long)i],
                                          jid2, (i % 2 == 0), 1760000000000LL + (int64_t)i * 1000LL,
                                          [NSString stringWithFormat:@"Deep #%lu", (unsigned long)i],
                                          WAMessageStatusDelivered)];
    }
    [db upsertMessages:deep isHistorySync:YES];

    [store selectChatWithJID:jid2];
    MCExpectEqualInt(store.activeMessages.count, 40);
    MCExpect([store loadMessagesUntilMessageID:@"j-025" inChat:jid2], @"loadMessagesUntilMessageID should succeed");
    // 10 context messages (j-015..j-024) + j-025..j-149 = 135 messages
    MCExpectEqualInt(store.activeMessages.count, 135);
    MCExpectEqualStr(store.activeMessages.firstObject.msgID, @"j-015");
    MCExpectEqualStr(store.activeMessages.lastObject.msgID, @"j-149");
    MCExpect(store.hasMoreOlderMessagesForActiveChat, @"Should still have messages j-000..j-014");

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 13. FTS5 Hardening, Emoji Fallback, Revoke & Delete-For-Me Media Cleanup

MC_TEST(Foundation_R1FTSHardeningAndMediaCleanup) {
    NSURL *dir = MCTestMakeTempDir(@"r1-fts-media");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"fts.sqlite"];
    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];

    NSString *jid = @"15557771111@s.whatsapp.net";
    [store upsertChats:@[ WATestMakeChat(jid, @"Media Chat", NO, 1760000000000LL, 0, NO, NO, NO, nil) ]];

    NSURL *managedDir = [dir URLByAppendingPathComponent:@"media/files" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:managedDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *dl1 = [managedDir.path stringByAppendingPathComponent:@"dl1.jpg"];
    NSString *dl2 = [managedDir.path stringByAppendingPathComponent:@"dl2.jpg"];
    NSString *outside = [dir.path stringByAppendingPathComponent:@"user_original.jpg"];
    [@"1" writeToFile:dl1 atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"2" writeToFile:dl2 atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"3" writeToFile:outside atomically:YES encoding:NSUTF8StringEncoding error:nil];

    WAMediaDescriptor *med1 = [[WAMediaDescriptor alloc] initWithMediaType:@"image" mimeType:@"image/jpeg"
                                                                directPath:@"/p1" mediaKeyB64:@"k1"
                                                          fileEncSha256B64:@"e1" fileSha256B64:@"s1"
                                                                fileLength:100 width:10 height:10 durationSec:0
                                                                  fileName:@"dl1.jpg" localPath:dl1 waveformData:nil];
    WAMediaDescriptor *med2 = [med1 mediaByUpdatingLocalPath:dl2];
    WAMediaDescriptor *med3 = [med1 mediaByUpdatingLocalPath:outside];

    WAMessage *mEmoji = WATestMakeMessage(@"m-emoji", jid, NO, 1760000001000LL, @"Ship it 🔥 100% ready", WAMessageStatusDelivered);
    WAMessage *mRev = [[WAMessage alloc] initWithMsgID:@"m-rev" chatJID:jid senderJID:jid senderName:@"A"
                                                fromMe:NO timestampMs:1760000002000LL kind:WAMessageKindImage
                                                status:WAMessageStatusDelivered text:nil caption:@"pic1"
                                             replyToID:@"m-emoji" replySenderName:@"A" replyPreview:@"prev"
                                                 media:med1 reactions:nil edited:NO localReqID:nil];
    WAMessage *mDel = [[WAMessage alloc] initWithMsgID:@"m-del" chatJID:jid senderJID:jid senderName:@"A"
                                                fromMe:NO timestampMs:1760000003000LL kind:WAMessageKindImage
                                                status:WAMessageStatusDelivered text:nil caption:@"pic2"
                                             replyToID:nil replySenderName:nil replyPreview:nil
                                                 media:med2 reactions:nil edited:NO localReqID:nil];
    WAMessage *mOut = [[WAMessage alloc] initWithMsgID:@"m-out" chatJID:jid senderJID:jid senderName:@"Me"
                                                fromMe:YES timestampMs:1760000004000LL kind:WAMessageKindImage
                                                status:WAMessageStatusSent text:nil caption:@"keepfile"
                                             replyToID:nil replySenderName:nil replyPreview:nil
                                                 media:med3 reactions:nil edited:NO localReqID:nil];

    [store upsertMessages:@[ mEmoji, mRev, mDel, mOut ] isHistorySync:NO];

    // Emoji-only fallback search & literal % escaping
    NSArray<WASearchHit *> *fireHits = [db searchFTS:@"🔥" limit:10];
    MCExpectEqualInt(fireHits.count, 1);
    MCExpectEqualStr(fireHits[0].msgID, @"m-emoji");

    NSArray<WASearchHit *> *pctHits = [db searchFTS:@"100%" limit:10];
    MCExpectEqualInt(pctHits.count, 1);

    // Embedded NUL byte stripped safely
    NSString *withNul = [[NSString alloc] initWithBytes:"Sh\0ip" length:5 encoding:NSUTF8StringEncoding];
    NSArray<WASearchHit *> *nulHits = [db searchFTS:withNul limit:10];
    MCExpectEqualInt(nulHits.count, 1);

    // Revoke clears all media/reply columns AND unlinks dl1 inside media/files
    [store revokeMessageInChat:jid msgID:@"m-rev"];
    MCExpect(![NSFileManager.defaultManager fileExistsAtPath:dl1], @"Revoke should unlink managed media/files file");
    NSArray<WAMessage *> *afterRev = [db loadMessagesForChat:jid limit:10];
    WAMessage *revRow = nil;
    for (WAMessage *m in afterRev) {
        if ([m.msgID isEqualToString:@"m-rev"]) revRow = m;
    }
    MCExpect(revRow != nil && revRow.media == nil && revRow.replyToID == nil, @"Revoke must NULL all media and reply columns");

    // Delete locally removes row, unlinks dl2 inside media/files, and leaves outside file intact
    [store deleteMessageLocallyInChat:jid msgID:@"m-out"];
    MCExpect([NSFileManager.defaultManager fileExistsAtPath:outside], @"Outside user file must NEVER be unlinked");
    MCExpectEqualStr([store chatWithJID:jid].lastMessageID, @"m-del");

    [store deleteMessageLocallyInChat:jid msgID:@"m-del"];
    MCExpect(![NSFileManager.defaultManager fileExistsAtPath:dl2], @"Delete-for-me should unlink managed media/files file");
    MCExpectEqualStr([store chatWithJID:jid].lastMessageID, @"m-rev");

    [db close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 14. Deep SQLite Search, Total Unread, Change Flags & Echo-Before-Ack

MC_TEST(Foundation_R1StoreSearchUnreadChangeFlagsAndReconcile) {
    NSURL *dir = MCTestMakeTempDir(@"r1-store-search");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"store.sqlite"];
    WADatabase *db = [WADatabase databaseAtURL:dbURL];

    NSMutableArray<WAChat *> *chats = [NSMutableArray arrayWithCapacity:70];
    for (NSUInteger i = 0; i < 70; i++) {
        NSString *jid = [NSString stringWithFormat:@"1555200%04lu@s.whatsapp.net", (unsigned long)i];
        BOOL archived = (i >= 60);
        BOOL muted = (i == 56);
        NSInteger unread = (i == 55 || i == 56 || i == 62) ? 3 : 0; // chat 55 is below top-50 boot window!
        int64_t ts = 1760000000000LL + (int64_t)(70 - i) * 1000LL;
        [chats addObject:WATestMakeChat(jid, [NSString stringWithFormat:@"Person %02lu", (unsigned long)i],
                                        NO, ts, unread, NO, muted, archived, nil)];
    }
    [db upsertChats:chats];
    [db close];

    WADatabase *bootDB = [WADatabase databaseAtURL:dbURL];
    WAStore *store = [[WAStore alloc] initWithDatabase:bootDB];
    MCExpectEqualInt(store.chats.count, 50);
    // Total unread comes from SQLite: includes chat #55 (3), excludes muted #56 and archived #62!
    MCExpectEqualInt(store.totalUnreadCount, 3);

    NSArray<WAChat *> *deepSearch = [store filteredChatsForFilter:WAChatFilterAll query:@"Person 58"];
    MCExpectEqualInt(deepSearch.count, 1);
    MCExpectEqualStr(deepSearch[0].name, @"Person 58");

    NSArray<WAChat *> *unreadList = [store filteredChatsForFilter:WAChatFilterUnread query:nil];
    MCExpectEqualInt(unreadList.count, 2); // #55 and #56

    NSArray<WAChat *> *archivedList = [store filteredChatsForFilter:WAChatFilterArchived query:nil];
    MCExpectEqualInt(archivedList.count, 10);

    // Change flags: draft must NOT set messagesChanged; history sync sets fromHistorySync; live clears fromHistorySync.
    WATestStoreObserver *obs = [WATestStoreObserver new];
    [store addObserver:obs];
    WAFlushStoreChanges();

    NSString *c0 = @"15552000000@s.whatsapp.net";
    [store setChat:c0 draftText:@"typing draft"];
    WAFlushStoreChanges();
    MCExpect(obs.lastChange.chatsChanged && !obs.lastChange.messagesChanged, @"Draft update must not set messagesChanged");

    [store upsertMessages:@[ WATestMakeMessage(@"hs-1", c0, NO, 1760000100000LL, @"Old sync", WAMessageStatusDelivered) ]
            isHistorySync:YES];
    WAFlushStoreChanges();
    MCExpect(obs.lastChange.messagesChanged && obs.lastChange.fromHistorySync, @"History sync must set fromHistorySync");

    [store upsertMessages:@[ WATestMakeMessage(@"hs-2", c0, NO, 1760000100500LL, @"Sync", WAMessageStatusDelivered) ]
            isHistorySync:YES];
    [store upsertMessages:@[ WATestMakeMessage(@"live-1", c0, NO, 1760000101000LL, @"Live", WAMessageStatusDelivered) ]
            isHistorySync:NO];
    WAFlushStoreChanges();
    MCExpect(obs.lastChange.messagesChanged && !obs.lastChange.fromHistorySync, @"Mixed live+sync batch must have fromHistorySync=NO");

    // Echo-before-ack preserves optimistic media.localPath and never regresses Delivered back to Sent.
    [store selectChatWithJID:c0];
    WAMediaDescriptor *optMed = [[WAMediaDescriptor alloc] initWithMediaType:@"image" mimeType:@"image/jpeg"
                                                                  directPath:nil mediaKeyB64:nil
                                                            fileEncSha256B64:nil fileSha256B64:nil
                                                                  fileLength:12 width:0 height:0 durationSec:0
                                                                    fileName:@"p.jpg" localPath:@"/tmp/local_p.jpg"
                                                                waveformData:nil];
    WAMessage *optMsg = [[WAMessage alloc] initWithMsgID:@"local-r-echo" chatJID:c0 senderJID:@"me@s.whatsapp.net"
                                              senderName:@"Me" fromMe:YES timestampMs:1760000200000LL
                                                    kind:WAMessageKindImage status:WAMessageStatusPending
                                                    text:nil caption:@"pic" replyToID:nil replySenderName:nil
                                            replyPreview:nil media:optMed reactions:nil edited:NO localReqID:@"r-echo"];
    [store insertOptimisticMessage:optMsg];

    // Server echo arrives BEFORE ack with Delivered status and nil localPath.
    WAMessage *srvEcho = [[WAMessage alloc] initWithMsgID:@"srv-echo-1" chatJID:c0 senderJID:@"me@s.whatsapp.net"
                                               senderName:@"Me" fromMe:YES timestampMs:1760000200100LL
                                                     kind:WAMessageKindImage status:WAMessageStatusDelivered
                                                     text:nil caption:@"pic" replyToID:nil replySenderName:nil
                                             replyPreview:nil media:[optMed mediaByUpdatingLocalPath:nil]
                                                reactions:nil edited:NO localReqID:nil];
    [store upsertMessages:@[ srvEcho ] isHistorySync:NO];

    // Late ack arrives with Sent status.
    [store reconcileOptimisticRequestID:@"r-echo" withServerMsgID:@"srv-echo-1" timestampMs:1760000200100LL status:WAMessageStatusSent];
    WAMessage *finalMsg = nil;
    for (WAMessage *m in store.activeMessages) {
        if ([m.msgID isEqualToString:@"srv-echo-1"]) finalMsg = m;
    }
    MCExpect(finalMsg != nil, @"Reconciled server echo missing");
    MCExpectEqualStr(finalMsg.media.localPath, @"/tmp/local_p.jpg");
    MCExpectEqualInt(finalMsg.status, WAMessageStatusDelivered);

    [store removeObserver:obs];
    [bootDB close];
    MCTestRemoveTempDir(dir);
}

#pragma mark - 15. Schema v1/v2 -> v3 Migration, External-Content FTS5 & Unread Index

static void WACreateLegacyV1OrV2Database(NSURL *dbURL, int legacyVersion) {
    sqlite3 *raw = NULL;
    MCExpectEqualInt(sqlite3_open(dbURL.fileSystemRepresentation, &raw), SQLITE_OK);

    static const char *kLegacyDDL =
        "CREATE TABLE chats ("
        "  jid TEXT PRIMARY KEY,"
        "  name TEXT NOT NULL DEFAULT '',"
        "  phone_number TEXT,"
        "  is_group INTEGER NOT NULL DEFAULT 0,"
        "  avatar_path TEXT,"
        "  last_msg_id TEXT,"
        "  last_msg_preview TEXT,"
        "  last_msg_ts INTEGER NOT NULL DEFAULT 0,"
        "  last_msg_from_me INTEGER NOT NULL DEFAULT 0,"
        "  last_msg_status INTEGER NOT NULL DEFAULT 0,"
        "  unread_count INTEGER NOT NULL DEFAULT 0,"
        "  pinned INTEGER NOT NULL DEFAULT 0,"
        "  muted INTEGER NOT NULL DEFAULT 0,"
        "  archived INTEGER NOT NULL DEFAULT 0,"
        "  draft_text TEXT"
        ");"
        "CREATE INDEX idx_chats_sort ON chats (archived, pinned DESC, last_msg_ts DESC);"
        "CREATE TABLE messages ("
        "  chat_jid TEXT NOT NULL,"
        "  msg_id TEXT NOT NULL,"
        "  sender_jid TEXT,"
        "  sender_name TEXT,"
        "  from_me INTEGER NOT NULL DEFAULT 0,"
        "  ts_ms INTEGER NOT NULL DEFAULT 0,"
        "  kind INTEGER NOT NULL DEFAULT 0,"
        "  status INTEGER NOT NULL DEFAULT 0,"
        "  text TEXT,"
        "  caption TEXT,"
        "  reply_to_id TEXT,"
        "  reply_sender_name TEXT,"
        "  reply_preview TEXT,"
        "  media_type TEXT,"
        "  media_mime TEXT,"
        "  media_direct_path TEXT,"
        "  media_key_b64 TEXT,"
        "  media_file_enc_sha256_b64 TEXT,"
        "  media_file_sha256_b64 TEXT,"
        "  media_file_length INTEGER NOT NULL DEFAULT 0,"
        "  media_width INTEGER NOT NULL DEFAULT 0,"
        "  media_height INTEGER NOT NULL DEFAULT 0,"
        "  media_duration_sec INTEGER NOT NULL DEFAULT 0,"
        "  media_file_name TEXT,"
        "  media_local_path TEXT,"
        "  media_waveform BLOB,"
        "  edited INTEGER NOT NULL DEFAULT 0,"
        "  local_req_id TEXT,"
        "  PRIMARY KEY (chat_jid, msg_id)"
        ");"
        "CREATE INDEX idx_messages_chat_ts ON messages (chat_jid, ts_ms DESC);"
        "CREATE TABLE reactions ("
        "  chat_jid TEXT NOT NULL,"
        "  target_msg_id TEXT NOT NULL,"
        "  sender_jid TEXT NOT NULL,"
        "  emoji TEXT NOT NULL,"
        "  ts_ms INTEGER NOT NULL DEFAULT 0,"
        "  PRIMARY KEY (chat_jid, target_msg_id, sender_jid)"
        ");"
        "CREATE INDEX idx_reactions_target ON reactions (chat_jid, target_msg_id);"
        // Legacy content-storing FTS5 table (no content='messages').
        "CREATE VIRTUAL TABLE messages_fts USING fts5("
        "  chat_jid UNINDEXED,"
        "  msg_id UNINDEXED,"
        "  text,"
        "  caption,"
        "  media_file_name,"
        "  tokenize='unicode61 remove_diacritics 2'"
        ");"
        "CREATE TRIGGER messages_ai AFTER INSERT ON messages BEGIN"
        "  INSERT INTO messages_fts(rowid, chat_jid, msg_id, text, caption, media_file_name)"
        "  VALUES (new.rowid, new.chat_jid, new.msg_id, new.text, new.caption, new.media_file_name);"
        "END;"
        "CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT NOT NULL);";

    MCExpectEqualInt(sqlite3_exec(raw, kLegacyDDL, NULL, NULL, NULL), SQLITE_OK);

    static const char *kSeedRows =
        "INSERT INTO chats(jid, name, unread_count, pinned, muted, archived, last_msg_ts, last_msg_preview) VALUES"
        "  ('15550100001@s.whatsapp.net', 'Ana Legacy', 4, 1, 0, 0, 1760000030000, 'Café em São Paulo'),"
        "  ('15550100002@s.whatsapp.net', 'Muted Legacy', 7, 0, 1, 0, 1760000020000, 'Muted ping'),"
        "  ('15550100003@s.whatsapp.net', 'Archived Legacy', 5, 0, 0, 1, 1760000010000, 'Archived ping');"
        "INSERT INTO messages(chat_jid, msg_id, sender_jid, sender_name, from_me, ts_ms, kind, status, text, caption, media_file_name) VALUES"
        "  ('15550100001@s.whatsapp.net', 'leg-1', '15550100001@s.whatsapp.net', 'Ana', 0, 1760000010000, 0, 2, 'Café em São Paulo', NULL, NULL),"
        "  ('15550100001@s.whatsapp.net', 'leg-2', '15550100001@s.whatsapp.net', 'Ana', 0, 1760000020000, 6, 2, NULL, 'Relatório trimestral', 'budget_q4.pdf'),"
        "  ('15550100001@s.whatsapp.net', 'leg-rev', '15550100001@s.whatsapp.net', 'Ana', 0, 1760000030000, 8, 2, 'stale_secret_revoked_text', 'stale_cap', 'stale.pdf');"
        "INSERT INTO reactions(chat_jid, target_msg_id, sender_jid, emoji, ts_ms) VALUES"
        "  ('15550100001@s.whatsapp.net', 'leg-1', 'me@s.whatsapp.net', '🎉', 1760000011000);"
        "INSERT INTO kv(k, v) VALUES ('sidebar_width', '332'), ('last_active_chat_jid', '15550100001@s.whatsapp.net');";

    MCExpectEqualInt(sqlite3_exec(raw, kSeedRows, NULL, NULL, NULL), SQLITE_OK);
    NSString *verSQL = [NSString stringWithFormat:@"PRAGMA user_version = %d;", legacyVersion];
    MCExpectEqualInt(sqlite3_exec(raw, verSQL.UTF8String, NULL, NULL, NULL), SQLITE_OK);
    sqlite3_close(raw);
}

MC_TEST(Foundation_SchemaV2ToV3MigrationAndIndexes) {
    NSURL *dir = MCTestMakeTempDir(@"schema-mig");

    // Exercise both v2 -> v3 and v1 -> v3 migrations.
    int versions[2] = { 2, 1 };
    for (int vi = 0; vi < 2; vi++) {
        int startVer = versions[vi];
        NSURL *dbURL = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"legacy_v%d.sqlite", startVer]];
        WACreateLegacyV1OrV2Database(dbURL, startVer);

        WADatabase *db = [WADatabase databaseAtURL:dbURL];
        MCExpect(db != nil, @"Migration from v%d -> v5 failed", startVer);
        MCExpectEqualInt(db.schemaVersion, 5);

        // Zero data loss across chats, messages, reactions, and KV.
        NSArray<WAChat *> *chats = [db loadTopChatsLimit:20 includeArchived:YES];
        MCExpectEqualInt(chats.count, 3);
        MCExpectEqualStr([db kvForKey:@"sidebar_width"], @"332");
        MCExpectEqualStr([db kvForKey:@"last_active_chat_jid"], @"15550100001@s.whatsapp.net");
        MCExpectEqualInt([db totalUnreadCount], 4); // excludes muted(7) and archived(5)

        NSArray<WAMessage *> *msgs = [db loadMessagesForChat:@"15550100001@s.whatsapp.net" limit:20];
        MCExpectEqualInt(msgs.count, 3);
        MCExpectEqualStr(msgs[0].msgID, @"leg-1");
        MCExpectEqualInt(msgs[0].reactions.count, 1);
        MCExpectEqualStr(msgs[0].reactions[0].emoji, @"🎉");
        MCExpectEqualStr(msgs[1].msgID, @"leg-2");
        MCExpectEqualStr(msgs[2].msgID, @"leg-rev");
        MCExpectEqualInt(msgs[2].kind, WAMessageKindRevoked);
        MCExpect(msgs[2].text == nil && msgs[2].caption == nil,
                 @"Migration v%d -> v3 must NULL stale revoked text/caption", startVer);

        // External-content FTS5 search works on migrated text, caption, and filename, and excludes revoked row.
        NSArray<WASearchHit *> *cafeHits = [db searchFTS:@"cafe sao paulo" limit:10];
        MCExpectEqualInt(cafeHits.count, 1);
        MCExpectEqualStr(cafeHits[0].msgID, @"leg-1");

        NSArray<WASearchHit *> *docHits = [db searchFTS:@"budget_q4" limit:10];
        MCExpectEqualInt(docHits.count, 1);
        MCExpectEqualStr(docHits[0].msgID, @"leg-2");

        NSArray<WASearchHit *> *revHits = [db searchFTS:@"stale_secret_revoked_text" limit:10];
        MCExpectEqualInt(revHits.count, 0);

        [db close];

        // Inspect sqlite_master directly to verify user_version == 3, content='messages', and idx_chats_unread.
        sqlite3 *raw = NULL;
        MCExpectEqualInt(sqlite3_open(dbURL.fileSystemRepresentation, &raw), SQLITE_OK);

        sqlite3_stmt *st = NULL;
        int userVer = 0;
        if (sqlite3_prepare_v2(raw, "PRAGMA user_version;", -1, &st, NULL) == SQLITE_OK && sqlite3_step(st) == SQLITE_ROW) {
            userVer = sqlite3_column_int(st, 0);
        }
        sqlite3_finalize(st);
        MCExpectEqualInt(userVer, 5);

        NSString *ftsSQL = nil;
        if (sqlite3_prepare_v2(raw, "SELECT sql FROM sqlite_master WHERE name='messages_fts';", -1, &st, NULL) == SQLITE_OK &&
            sqlite3_step(st) == SQLITE_ROW) {
            const unsigned char *txt = sqlite3_column_text(st, 0);
            if (txt) ftsSQL = [NSString stringWithUTF8String:(const char *)txt];
        }
        sqlite3_finalize(st);
        MCExpect(ftsSQL != nil && [ftsSQL containsString:@"content='messages'"],
                 @"Expected external-content FTS5 table after v%d -> v3 migration, got: %@", startVer, ftsSQL);

        BOOL hasUnreadIdx = NO;
        if (sqlite3_prepare_v2(raw, "SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_chats_unread';", -1, &st, NULL) == SQLITE_OK &&
            sqlite3_step(st) == SQLITE_ROW) {
            hasUnreadIdx = YES;
        }
        sqlite3_finalize(st);
        MCExpect(hasUnreadIdx, @"Expected partial index idx_chats_unread after v%d -> v3 migration", startVer);

        if (startVer == 1) {
            BOOL hasOldRxIdx = NO;
            if (sqlite3_prepare_v2(raw, "SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_reactions_target';", -1, &st, NULL) == SQLITE_OK &&
                sqlite3_step(st) == SQLITE_ROW) {
                hasOldRxIdx = YES;
            }
            sqlite3_finalize(st);
            MCExpect(!hasOldRxIdx, @"v1 -> v3 migration must drop redundant idx_reactions_target");
        }

        sqlite3_close(raw);
    }

    MCTestRemoveTempDir(dir);
}

MC_TEST(Foundation_SchemaV5StickersRichPayloadsAndSync) {
    NSURL *dir = MCTestMakeTempDir(@"schema-v5-stickers");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"v5.sqlite"];
    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    MCExpect(db != nil && db.schemaVersion == 5, @"Expected v5 database");

    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:store];

    // 1. Ingest a sticker message (auto-indexed into stickers table) + rich Contact, Location, Poll, Link Preview + inline thumb_b64.
    NSString *tinyPngB64 = @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
    NSString *batchJSON = [NSString stringWithFormat:
        @"{\"evt\":\"messages_batch\",\"messages\":["
        @"{\"msg_id\":\"st1\",\"chat_jid\":\"15551112222@s.whatsapp.net\",\"from_me\":false,\"ts_ms\":1760000100000,\"kind\":\"sticker\","
        @"\"media\":{\"media_type\":\"sticker\",\"mime\":\"image/webp\",\"direct_path\":\"/v/st1.webp\",\"media_key_b64\":\"a2V5\",\"file_enc_sha256_b64\":\"ZW5jMQ==\",\"file_sha256_b64\":\"c2hhMQ==\",\"file_len\":4096,\"width\":512,\"height\":512,\"is_animated\":true}},"
        @"{\"msg_id\":\"ct1\",\"chat_jid\":\"15551112222@s.whatsapp.net\",\"from_me\":false,\"ts_ms\":1760000101000,\"kind\":\"contact\",\"text\":\"👤 Maria (+1)\","
        @"\"extra_json\":\"{\\\"contacts\\\":[{\\\"display_name\\\":\\\"Maria\\\",\\\"phones\\\":[\\\"+55 11 99999-1111\\\"],\\\"waid\\\":\\\"5511999991111\\\"},{\\\"display_name\\\":\\\"Joao\\\",\\\"phones\\\":[\\\"+55 11 98888-2222\\\"]}]}\"},"
        @"{\"msg_id\":\"loc1\",\"chat_jid\":\"15551112222@s.whatsapp.net\",\"from_me\":false,\"ts_ms\":1760000102000,\"kind\":\"location\",\"text\":\"📍 Av Paulista\",\"thumb_b64\":\"%@\","
        @"\"extra_json\":\"{\\\"lat\\\":-23.5614,\\\"lng\\\":-46.6559,\\\"loc_name\\\":\\\"Av Paulista\\\",\\\"loc_address\\\":\\\"Sao Paulo\\\",\\\"loc_live\\\":true}\"},"
        @"{\"msg_id\":\"poll1\",\"chat_jid\":\"15551112222@s.whatsapp.net\",\"from_me\":false,\"ts_ms\":1760000103000,\"kind\":\"poll\",\"text\":\"📊 Lunch?\","
        @"\"extra_json\":\"{\\\"poll_name\\\":\\\"Lunch?\\\",\\\"poll_options\\\":[\\\"Pizza\\\",\\\"Sushi\\\"],\\\"poll_selectable\\\":1}\"}"
        @"]}", tinyPngB64];
    [bridge ingestNDJSONLine:batchJSON];
    WAFlushStoreChanges();

    NSArray<WAMessage *> *msgs = [db loadMessagesForChat:@"15551112222@s.whatsapp.net" limit:20];
    MCExpectEqualInt(msgs.count, 4);
    MCExpectEqualInt(msgs[0].kind, WAMessageKindSticker);
    MCExpect(msgs[0].media.isAnimated, @"Expected animated sticker flag persisted");
    MCExpectEqualInt(msgs[1].kind, WAMessageKindContact);
    NSArray<WASharedContactItem *> *contacts = WAParseSharedContactsFromExtraJSON(msgs[1].extraJSON);
    MCExpectEqualInt(contacts.count, 2);
    MCExpectEqualStr(contacts[0].displayName, @"Maria");
    MCExpectEqualStr(contacts[0].waid, @"5511999991111");
    MCExpectEqualInt(msgs[2].kind, WAMessageKindLocation);
    MCExpect(msgs[2].effectiveThumbPath.length > 0 && [NSFileManager.defaultManager fileExistsAtPath:msgs[2].effectiveThumbPath],
             @"Expected inline thumb_b64 written to media/thumbs/");
    WALocationPayload *loc = WAParseLocationFromExtraJSON(msgs[2].extraJSON);
    MCExpect(loc != nil && loc.isLive && fabs(loc.latitude - (-23.5614)) < 0.001, @"Expected parsed live location payload");
    MCExpectEqualInt(msgs[3].kind, WAMessageKindPoll);
    WAPollPayload *poll = WAParsePollFromExtraJSON(msgs[3].extraJSON);
    MCExpect(poll != nil && poll.options.count == 2, @"Expected parsed poll payload");

    // 2. Auto-indexed sticker appears in store.stickers; App State stickers_sync toggles favorite cleanly.
    MCExpectEqualInt(store.stickers.count, 1);
    MCExpectEqualStr(store.stickers[0].stickerID, @"ZW5jMQ==");
    MCExpect(!store.stickers[0].favorite, @"Chat backfill sticker should default to favorite=NO");

    [bridge ingestNDJSONLine:@"{\"evt\":\"stickers_sync\",\"stickers\":[{\"sticker_id\":\"ZW5jMQ==\",\"direct_path\":\"/v/st1.webp\",\"media_key_b64\":\"a2V5\",\"file_enc_sha256_b64\":\"ZW5jMQ==\",\"favorite\":true,\"last_used_ms\":1760000200000}]}"];
    WAFlushStoreChanges();
    MCExpect([store isStickerFavoritedWithID:@"ZW5jMQ=="], @"App State sync must favorite sticker");

    // 3. media_ready for __sticker__ populates localPath on sticker item.
    NSString *fakeStickerFile = [dir URLByAppendingPathComponent:@"st1.webp"].path;
    [[@"RIFF" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:fakeStickerFile atomically:YES];
    [bridge ingestNDJSONLine:[NSString stringWithFormat:@"{\"evt\":\"media_ready\",\"chat_jid\":\"__sticker__\",\"msg_id\":\"ZW5jMQ==\",\"path\":\"%@\"}", fakeStickerFile]];
    WAFlushStoreChanges();
    MCExpectEqualStr(store.stickers[0].localPath, fakeStickerFile);

    // 4. App State unfavorite clears favorite flag cleanly.
    [bridge ingestNDJSONLine:@"{\"evt\":\"stickers_sync\",\"stickers\":[{\"sticker_id\":\"ZW5jMQ==\",\"favorite\":false}]}"];
    WAFlushStoreChanges();
    MCExpect(![store isStickerFavoritedWithID:@"ZW5jMQ=="], @"App State unfavorite must clear favorite flag");

    [db close];
    MCTestRemoveTempDir(dir);
}

MC_TEST(Foundation_StickerHashMergeRemoveAndSyncAckV2) {
    NSURL *dir = MCTestMakeTempDir(@"sticker-hash-merge-v2");
    NSURL *dbURL = [dir URLByAppendingPathComponent:@"stickers_v2.sqlite"];
    WADatabase *db = [WADatabase databaseAtURL:dbURL];
    WAStore *store = [[WAStore alloc] initWithDatabase:db];
    WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:store];

    NSString *localSticker = [dir URLByAppendingPathComponent:@"cached.webp"].path;
    [[@"RIFF" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:localSticker atomically:YES];

    // 1. Existing chat-backfilled sticker keyed by file_enc_sha256_b64 with local_path cached.
    WAStickerItem *chatSt = [[WAStickerItem alloc] initWithStickerID:@"ENC_HASH_A"
                                                          directPath:@"/v/t62/a.webp"
                                                         mediaKeyB64:@"bWtleQ=="
                                                    fileEncSha256B64:@"ENC_HASH_A"
                                                       fileSha256B64:@"FILE_SHA_A"
                                                          fileLength:1234
                                                            mimeType:@"image/webp"
                                                               width:512
                                                              height:512
                                                          isAnimated:NO
                                                            favorite:NO
                                                           localPath:localSticker
                                                          lastUsedMs:1760000100000LL];
    [store upsertStickers:@[ chatSt ]];
    MCExpectEqualInt(store.stickers.count, 1);
    MCExpect(![store isStickerFavoritedWithID:@"ENC_HASH_A"], @"Initial chat sticker should not be favorited");

    // 2. App State favoriteSticker arrives keyed by file_sha256_b64 (FILE_SHA_A) with NO localPath.
    // Must merge into the existing row (count stays 1!), flip favorite=YES, and preserve localPath!
    [bridge ingestNDJSONLine:@"{\"evt\":\"stickers_sync\",\"stickers\":[{\"sticker_id\":\"FILE_SHA_A\",\"direct_path\":\"/v/t62/a.webp\",\"media_key_b64\":\"bWtleQ==\",\"file_sha256_b64\":\"FILE_SHA_A\",\"favorite\":true,\"last_used_ms\":1760000500000}]}"];
    WAFlushStoreChanges();
    MCExpectEqualInt(store.stickers.count, 1);
    MCExpect(store.stickers[0].favorite, @"App State favoriteSticker keyed by file_sha256 must favorite existing row");
    MCExpectEqualStr(store.stickers[0].localPath, localSticker);
    MCExpect([store isStickerFavoritedWithID:@"ENC_HASH_A"], @"Lookup by enc hash must report favorited");
    MCExpect([store isStickerFavoritedWithID:@"FILE_SHA_A"], @"Lookup by file hash must report favorited");

    // 3. __sync_stickers_v2__ ACK must persist stickers_synced_v2 ONLY when ok=true.
    MCExpect([db kvForKey:@"stickers_synced_v2"] == nil, @"Marker should start unset");
    [bridge ingestNDJSONLine:@"{\"evt\":\"ack\",\"req_id\":\"__sync_stickers_v2__\",\"ok\":false,\"error\":\"offline\"}"];
    WAFlushStoreChanges();
    MCExpect([db kvForKey:@"stickers_synced_v2"] == nil, @"Failed sync_stickers ack must NOT mark v2 done");
    [bridge ingestNDJSONLine:@"{\"evt\":\"ack\",\"req_id\":\"__sync_stickers_v2__\",\"ok\":true}"];
    WAFlushStoreChanges();
    MCExpectEqualStr([db kvForKey:@"stickers_synced_v2"], @"1");

    // 4. removeStickersWithIDs: removes sticker both in-memory and in SQLite across reopen.
    [store removeStickersWithIDs:@[ store.stickers[0].stickerID ]];
    MCExpectEqualInt(store.stickers.count, 0);
    [db close];

    WADatabase *reopened = [WADatabase databaseAtURL:dbURL];
    WAStore *store2 = [[WAStore alloc] initWithDatabase:reopened];
    MCExpectEqualInt(store2.stickers.count, 0);
    MCExpectEqualStr([reopened kvForKey:@"stickers_synced_v2"], @"1");

    [reopened close];
    MCTestRemoveTempDir(dir);
}

#endif
