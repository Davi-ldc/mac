// Off-main-thread NDJSON event parsing, ack handling, stream_replaced state handling, and direct WADatabase ingestion.
#import "data/sync_internal.h"

#import "mc_json.h"

#include <sys/stat.h>

static NSString * _Nullable WASaveInlineThumbnailB64(NSString * _Nullable baseDir,
                                                     NSString *msgID,
                                                     NSString * _Nullable thumbB64) {
    if (!baseDir.length || !msgID.length || !thumbB64.length) return nil;
    if (thumbB64.length > 131072) return nil;
    NSData *raw = [[NSData alloc] initWithBase64EncodedString:thumbB64
                                                      options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!raw.length || raw.length > 98304) return nil;

    // Sanitize msgID into a safe single filename token (no path separators or traversal).
    NSMutableString *safe = [NSMutableString stringWithCapacity:MIN(msgID.length, (NSUInteger)64)];
    for (NSUInteger i = 0; i < msgID.length && safe.length < 64; i++) {
        unichar ch = [msgID characterAtIndex:i];
        BOOL ok = ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
                   (ch >= '0' && ch <= '9') || ch == '_' || ch == '-');
        [safe appendFormat:@"%C", (unichar)(ok ? ch : '_')];
    }
    if (!safe.length) [safe appendString:@"thumb"];

    NSString *thumbsDir = [baseDir stringByAppendingPathComponent:@"media/thumbs"];
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:thumbsDir]) {
        [fm createDirectoryAtPath:thumbsDir
      withIntermediateDirectories:YES
                       attributes:@{ NSFilePosixPermissions: @(0700) }
                            error:nil];
    }
    // Sniff PNG magic bytes (89 50 4E 47) vs JPEG default.
    const uint8_t *b = (const uint8_t *)raw.bytes;
    NSString *ext = (raw.length >= 4 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47)
        ? @"png" : @"jpg";
    NSString *dstPath = [thumbsDir stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"%@.%@", safe, ext]];
    if ([fm fileExistsAtPath:dstPath]) return dstPath;

    if ([raw writeToFile:dstPath atomically:YES]) {
        chmod(dstPath.fileSystemRepresentation, 0600);
        return dstPath;
    }
    return nil;
}

static NSString * _Nullable WAPresenceDisplayText(NSString * _Nullable state) {
    if (!state.length) return nil;
    NSString *lower = state.lowercaseString;
    if ([lower isEqualToString:@"composing"] || [lower isEqualToString:@"typing"]) return @"typing...";
    if ([lower isEqualToString:@"recording"]) return @"recording audio...";
    if ([lower isEqualToString:@"online"] || [lower isEqualToString:@"available"]) return @"online";
    return nil; // paused / offline clears presence indicator
}

static inline void WADispatchToMain(dispatch_block_t block) {
    if (NSThread.isMainThread) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

@implementation WASyncBridge (Ingest)

- (void)ingestNDJSONLine:(NSString *)line {
    if (!line.length) return;
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length) {
        [self handleEventLineData:data];
    }
}

- (void)handleEventLineData:(NSData *)lineData {
    if (!lineData.length) return;
    id parsed = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:nil];
    NSDictionary *dict = MCJSONDict(parsed);
    if (!dict) return;
    NSString *evt = MCJSONNonEmptyStringForKey(dict, @"evt");
    if (!evt.length) return;

    if ([evt isEqualToString:@"pong"] || [evt isEqualToString:@"history_sync_progress"]) {
        return;
    }

    if ([evt isEqualToString:@"state"]) {
        NSString *stateStr = MCJSONNonEmptyStringForKey(dict, @"state") ?: @"disconnected";
        WAConnectionState state = WAConnectionStateFromString(stateStr);
        NSString *selfJID = MCJSONNonEmptyStringForKey(dict, @"self_jid");
        NSString *pushName = MCJSONNonEmptyStringForKey(dict, @"push_name");
        NSString *reason = MCJSONNonEmptyStringForKey(dict, @"reason");
        BOOL rolledBack = MCJSONBoolForKey(dict, @"rolled_back", NO);
        if (!rolledBack && state == WAConnectionDisconnected && reason.length) {
            if ([reason hasPrefix:@"connect"] || [reason isEqualToString:@"qr_timeout"]) {
                rolledBack = YES;
            }
        }

        __block BOOL suppressFollowingDisconnect = NO;
        [self runOnIOQueueSync:^{
            if (state == WAConnectionConnected) {
                self->_restartAttempt = 0;
                self->_connectRetryAttempt = 0;
                self->_connectRetryGen++;
                self->_sessionRolledBack = NO;
                self->_awaitingManualRetry = NO;
                self->_streamReplaced = NO;
            } else if (state == WAConnectionStreamReplaced) {
                // Another WhatsApp session replaced this stream: never auto-reconnect into a loop.
                self->_streamReplaced = YES;
                self->_awaitingManualRetry = YES;
                self->_sessionRolledBack = NO;
                self->_connectRetryGen++;
            } else if (state == WAConnectionLoggedOut) {
                self->_streamReplaced = NO;
                self->_sessionRolledBack = NO;
                self->_awaitingManualRetry = NO;
                self->_connectRetryAttempt = 0;
                self->_connectRetryGen++;
            } else if (state == WAConnectionQR) {
                self->_streamReplaced = NO;
            } else if (self->_streamReplaced && state == WAConnectionDisconnected) {
                // Preserve WAConnectionStreamReplaced if whatsmeow follows StreamReplaced with Disconnected.
                suppressFollowingDisconnect = YES;
            } else if (rolledBack) {
                BOOL manualOnly = ([reason isEqualToString:@"qr_timeout"] ||
                                   [reason isEqualToString:@"qr_client_outdated"]);
                self->_sessionRolledBack = YES;
                self->_awaitingManualRetry = manualOnly;
                if (!manualOnly) {
                    [self scheduleConnectRetryLocked];
                }
            }
        }];

        if (suppressFollowingDisconnect) {
            return;
        }

        if (state == WAConnectionLoggedOut) {
            WADispatchToMain(^{
                [self->_store clearAllDataForLogout];
                void (^logoutCb)(void) = self.onExternalLogout;
                if (logoutCb) logoutCb();
                dispatch_async(self->_ioQueue, ^{
                    if (self->_shouldRun && self->_dataDir.length) {
                        if (self->_running) {
                            [self sendCommandLocked:@{ @"cmd": @"start", @"data_dir": self->_dataDir }];
                        } else {
                            [self spawnProcessLocked];
                        }
                    }
                });
            });
            return;
        }

        NSString *statusMsg = reason;
        if (state == WAConnectionStreamReplaced && !statusMsg.length) {
            statusMsg = @"Connected in another WhatsApp session";
        }
        WADispatchToMain(^{
            NSString *keepQR = (state == WAConnectionQR) ? self->_store.qrCode : nil;
            NSString *keepPair = (state == WAConnectionQR) ? self->_store.pairCode : nil;
            [self->_store setConnectionState:state
                                      qrCode:keepQR
                                    pairCode:keepPair
                                     selfJID:selfJID
                                    pushName:pushName
                               statusMessage:statusMsg];
            if (state == WAConnectionConnected && ![self->_store kvForKey:@"stickers_synced_v2"].length) {
                [self syncStickers];
            }
        });
        return;
    }

    if ([evt isEqualToString:@"qr"]) {
        NSString *code = MCJSONNonEmptyStringForKey(dict, @"code");
        [self runOnIOQueueSync:^{
            self->_connectRetryAttempt = 0;
            self->_connectRetryGen++;
            self->_sessionRolledBack = NO;
            self->_awaitingManualRetry = NO;
            self->_streamReplaced = NO;
        }];
        WADispatchToMain(^{
            [self->_store setConnectionState:WAConnectionQR
                                      qrCode:code
                                    pairCode:self->_store.pairCode
                                     selfJID:nil
                                    pushName:nil
                               statusMessage:@"Scan QR code with WhatsApp"];
        });
        return;
    }

    if ([evt isEqualToString:@"pair_code"]) {
        NSString *code = MCJSONNonEmptyStringForKey(dict, @"code");
        NSString *err = MCJSONNonEmptyStringForKey(dict, @"error");
        WADispatchToMain(^{
            [self->_store setConnectionState:code.length ? WAConnectionQR : self->_store.connectionState
                                      qrCode:self->_store.qrCode
                                    pairCode:code.length ? code : self->_store.pairCode
                                     selfJID:nil
                                    pushName:nil
                               statusMessage:err ?: (code.length ? @"Enter pairing code on your phone" : nil)];
        });
        return;
    }

    if ([evt isEqualToString:@"error"]) {
        NSString *errMsg = MCJSONNonEmptyStringForKey(dict, @"error");
        NSString *reqID = MCJSONNonEmptyStringForKey(dict, @"req_id");
        if (reqID.length) {
            __block BOOL isStartChatReq = NO;
            [self runOnIOQueueSync:^{
                if ([self->_pendingStartChatReqIDs containsObject:reqID]) {
                    [self->_pendingStartChatReqIDs removeObject:reqID];
                    isStartChatReq = YES;
                }
            }];
            if (isStartChatReq) {
                WADispatchToMain(^{
                    void (^cb)(NSString *, NSString * _Nullable, NSString * _Nullable) = self.onStartChatResolved;
                    if (cb) cb(reqID, nil, errMsg ?: @"Failed to start chat");
                });
                return;
            }
        }
        if (errMsg.length || reqID.length) {
            WADispatchToMain(^{
                if (reqID.length) {
                    [self->_store reconcileOptimisticRequestID:reqID
                                               withServerMsgID:reqID
                                                   timestampMs:0
                                                        status:WAMessageStatusFailed];
                }
                if (errMsg.length) {
                    [self->_store setConnectionState:self->_store.connectionState
                                              qrCode:self->_store.qrCode
                                            pairCode:self->_store.pairCode
                                             selfJID:nil
                                            pushName:nil
                                       statusMessage:errMsg];
                }
            });
        }
        return;
    }

    if ([evt isEqualToString:@"message_edit"]) {
        NSString *chatJID = MCJSONNonEmptyStringForKey(dict, @"chat_jid");
        NSString *targetMsgID = MCJSONNonEmptyStringForKey(dict, @"target_msg_id")
            ?: MCJSONNonEmptyStringForKey(dict, @"msg_id")
            ?: MCJSONNonEmptyStringForKey(dict, @"target_id");
        NSString *text = MCJSONStringForKey(dict, @"text");
        if (chatJID.length && targetMsgID.length && text != nil) {
            WADispatchToMain(^{
                [self->_store applyEditText:text forChat:chatJID msgID:targetMsgID];
            });
        }
        return;
    }

    if ([evt isEqualToString:@"star"]) {
        NSString *chatJID = MCJSONNonEmptyStringForKey(dict, @"chat_jid");
        NSString *msgID = MCJSONNonEmptyStringForKey(dict, @"msg_id")
            ?: MCJSONNonEmptyStringForKey(dict, @"target_id");
        BOOL starred = MCJSONBoolForKey(dict, @"starred", NO);
        if (chatJID.length && msgID.length) {
            WADispatchToMain(^{
                [self->_store setMessageStarred:starred forChat:chatJID msgID:msgID];
            });
        }
        return;
    }

    if ([evt isEqualToString:@"contacts_list"]) {
        NSArray<WAContactItem *> *contacts = MCJSONMapForKey(dict, @"contacts", ^id(NSDictionary *item) {
            return WAParseContactItemFromDict(item);
        });
        WADispatchToMain(^{
            [self->_store setContacts:contacts ?: @[]];
        });
        return;
    }

    if ([evt isEqualToString:@"call_log"]) {
        WACallRecord *record = WAParseCallRecordFromDict(dict);
        if (record) {
            WADispatchToMain(^{
                [self->_store upsertCallRecord:record];
            });
        }
        return;
    }

    if ([evt isEqualToString:@"status_update"]) {
        WAStatusUpdate *update = WAParseStatusUpdateFromDict(dict);
        if (update) {
            WADispatchToMain(^{
                [self->_store upsertStatusUpdate:update];
            });
        }
        return;
    }

    if ([evt isEqualToString:@"stickers_sync"]) {
        NSArray<WAStickerItem *> *stickers = MCJSONMapForKey(dict, @"stickers", ^id(NSDictionary *item) {
            return WAParseStickerItemFromDict(item);
        });
        if (!stickers.count) return;
        WADatabase *db = _store.database;
        if (db) {
            [db upsertStickers:stickers];
            WADispatchToMain(^{
                [self->_store reloadStickersFromDatabase];
            });
        } else {
            WADispatchToMain(^{
                [self->_store upsertStickers:stickers];
            });
        }
        return;
    }

    if ([evt isEqualToString:@"delete_for_me"]) {
        NSString *chatJID = MCJSONNonEmptyStringForKey(dict, @"chat_jid");
        NSString *msgID = MCJSONNonEmptyStringForKey(dict, @"msg_id")
            ?: MCJSONNonEmptyStringForKey(dict, @"target_id")
            ?: MCJSONNonEmptyStringForKey(dict, @"id");
        if (chatJID.length && msgID.length) {
            WADispatchToMain(^{
                [self->_store deleteMessageLocallyInChat:chatJID msgID:msgID];
            });
        }
        return;
    }

    if ([evt isEqualToString:@"read_self"]) {
        NSString *chatJID = MCJSONNonEmptyStringForKey(dict, @"chat_jid") ?: MCJSONNonEmptyStringForKey(dict, @"jid");
        if (chatJID.length) {
            WADispatchToMain(^{
                [self->_store markChatRead:chatJID];
            });
        }
        return;
    }

    if ([evt isEqualToString:@"chats_batch"]) {
        NSArray *rawChats = MCJSONArrayForKey(dict, @"chats");
        if (!rawChats.count) return;

        NSMutableArray<WAPartialChat *> *partials = [NSMutableArray arrayWithCapacity:rawChats.count];
        NSMutableSet<NSString *> *touchedJIDs = [NSMutableSet setWithCapacity:rawChats.count];
        for (id item in rawChats) {
            NSDictionary *cd = MCJSONDict(item);
            if (!cd) continue;
            WAPartialChat *partial = WAParsePartialChatFromDict(cd);
            if (!partial) continue;
            [partials addObject:partial];
            [touchedJIDs addObject:partial.jid];
        }
        if (!partials.count) return;

        // Single-merge off-main-thread ingestion: write partial chats in ONE SQL transaction on _ioQueue.
        WADatabase *db = _store.database;
        if (db) {
            [db upsertPartialChats:partials];
            WADispatchToMain(^{
                [self->_store reloadFromDatabaseAfterSyncChats:touchedJIDs
                                                      messages:nil
                                                 isHistorySync:YES];
            });
        } else {
            WADispatchToMain(^{
                [self->_store upsertPartialChats:partials];
            });
        }
        return;
    }

    if ([evt isEqualToString:@"messages_batch"] || [evt isEqualToString:@"message"]) {
        BOOL isHistory = [evt isEqualToString:@"messages_batch"];
        NSArray *rawList = nil;
        if (isHistory) {
            rawList = MCJSONArrayForKey(dict, @"messages");
        } else {
            NSDictionary *single = MCJSONDictForKey(dict, @"message");
            if (single) rawList = @[ single ];
        }
        if (!rawList.count) return;

        NSMutableArray<WAMessage *> *normalMsgs = [NSMutableArray arrayWithCapacity:rawList.count];
        NSMutableArray<NSDictionary<NSString *, NSString *> *> *revokes = [NSMutableArray new];
        NSMutableArray<NSDictionary<NSString *, id> *> *inlineReactions = [NSMutableArray new];
        NSMutableSet<NSString *> *touchedChats = [NSMutableSet setWithCapacity:rawList.count];
        NSMutableSet<NSString *> *touchedMsgIDs = [NSMutableSet setWithCapacity:rawList.count];
        BOOL batchHasSticker = NO;
        NSString *thumbBaseDir = _dataDir.length
            ? _dataDir
            : _store.database.url.URLByDeletingLastPathComponent.path;

        for (id item in rawList) {
            NSDictionary *md = MCJSONDict(item);
            if (!md) continue;
            NSString *kindStr = [MCJSONNonEmptyStringForKey(md, @"kind") lowercaseString];
            NSString *targetID = MCJSONNonEmptyStringForKey(md, @"target_id");
            NSString *chatJID = MCJSONNonEmptyStringForKey(md, @"chat_jid");

            if ([kindStr isEqualToString:@"revoked"] && targetID.length && chatJID.length) {
                [revokes addObject:@{ @"chat_jid": chatJID, @"target_id": targetID }];
                [touchedChats addObject:chatJID];
                [touchedMsgIDs addObject:targetID];
                continue;
            }
            if ([kindStr isEqualToString:@"reaction"] && targetID.length && chatJID.length) {
                NSString *sender = MCJSONNonEmptyStringForKey(md, @"sender_jid") ?: @"";
                NSString *emoji = MCJSONStringForKey(md, @"text") ?: @"";
                int64_t ts = MCJSONInt64ForKey(md, @"ts_ms", 0);
                [inlineReactions addObject:@{
                    @"chat_jid": chatJID,
                    @"target_id": targetID,
                    @"sender_jid": sender,
                    @"emoji": emoji,
                    @"ts_ms": @(ts),
                }];
                [touchedChats addObject:chatJID];
                [touchedMsgIDs addObject:targetID];
                continue;
            }
            WAMessage *msg = WAParseMessageFromDict(md);
            if (msg) {
                NSString *thumbB64 = MCJSONNonEmptyStringForKey(md, @"thumb_b64");
                if (thumbB64.length && !msg.effectiveThumbPath.length) {
                    NSString *thumbPath = WASaveInlineThumbnailB64(thumbBaseDir, msg.msgID, thumbB64);
                    if (thumbPath.length) {
                        msg = [msg messageByUpdatingThumbPath:thumbPath];
                    }
                }
                if (msg.kind == WAMessageKindSticker) {
                    batchHasSticker = YES;
                }
                [normalMsgs addObject:msg];
                [touchedChats addObject:msg.chatJID];
                [touchedMsgIDs addObject:msg.msgID];
            }
        }
        if (!touchedChats.count) return;

        // Off-main-thread SQLite batch write followed by lightweight main-thread cache reload.
        WADatabase *db = _store.database;
        if (db) {
            if (normalMsgs.count) {
                [db upsertMessages:normalMsgs isHistorySync:isHistory];
            }
            for (NSDictionary<NSString *, NSString *> *rev in revokes) {
                [db revokeMessageInChat:rev[@"chat_jid"] msgID:rev[@"target_id"]];
            }
            for (NSDictionary<NSString *, id> *rx in inlineReactions) {
                WAReaction *r = [[WAReaction alloc] initWithEmoji:rx[@"emoji"]
                                                        senderJID:rx[@"sender_jid"]
                                                      timestampMs:[rx[@"ts_ms"] longLongValue]];
                [db applyReaction:r chatJID:rx[@"chat_jid"] targetMsgID:rx[@"target_id"]];
            }
            WADispatchToMain(^{
                [self->_store reloadFromDatabaseAfterSyncChats:touchedChats
                                                      messages:touchedMsgIDs
                                                 isHistorySync:isHistory];
                if (batchHasSticker) {
                    [self->_store reloadStickersFromDatabase];
                }
            });
        } else {
            WADispatchToMain(^{
                if (normalMsgs.count) {
                    [self->_store upsertMessages:normalMsgs isHistorySync:isHistory];
                }
                for (NSDictionary<NSString *, NSString *> *rev in revokes) {
                    [self->_store revokeMessageInChat:rev[@"chat_jid"] msgID:rev[@"target_id"]];
                }
                for (NSDictionary<NSString *, id> *rx in inlineReactions) {
                    WAReaction *r = [[WAReaction alloc] initWithEmoji:rx[@"emoji"]
                                                            senderJID:rx[@"sender_jid"]
                                                          timestampMs:[rx[@"ts_ms"] longLongValue]];
                    [self->_store applyReaction:r chatJID:rx[@"chat_jid"] targetMsgID:rx[@"target_id"]];
                }
            });
        }
        return;
    }

    if ([evt isEqualToString:@"reaction"]) {
        NSString *chatJID = MCJSONNonEmptyStringForKey(dict, @"chat_jid");
        NSString *targetID = MCJSONNonEmptyStringForKey(dict, @"target_id");
        NSString *senderJID = MCJSONNonEmptyStringForKey(dict, @"sender_jid") ?: @"";
        NSString *emoji = MCJSONStringForKey(dict, @"emoji") ?: @"";
        int64_t ts = MCJSONInt64ForKey(dict, @"ts_ms", 0);
        if (!chatJID.length || !targetID.length) return;
        WAReaction *rx = [[WAReaction alloc] initWithEmoji:emoji senderJID:senderJID timestampMs:ts];
        WADispatchToMain(^{
            [self->_store applyReaction:rx chatJID:chatJID targetMsgID:targetID];
        });
        return;
    }

    if ([evt isEqualToString:@"receipt"]) {
        NSString *chatJID = MCJSONNonEmptyStringForKey(dict, @"chat_jid");
        NSArray<NSString *> *rawIDs = MCJSONStringArrayForKey(dict, @"msg_ids");
        WAMessageStatus status = WAMessageStatusFromString(MCJSONNonEmptyStringForKey(dict, @"status"));
        if (!chatJID.length || !rawIDs.count) return;
        NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithCapacity:rawIDs.count];
        for (NSString *mid in rawIDs) {
            if (mid.length) [ids addObject:mid];
        }
        if (!ids.count) return;
        WADispatchToMain(^{
            [self->_store applyReceiptForChat:chatJID msgIDs:ids status:status];
        });
        return;
    }

    if ([evt isEqualToString:@"presence"]) {
        NSString *chatJID = MCJSONNonEmptyStringForKey(dict, @"chat_jid") ?: MCJSONNonEmptyStringForKey(dict, @"sender_jid");
        if (!chatJID.length) return;
        NSString *display = WAPresenceDisplayText(MCJSONNonEmptyStringForKey(dict, @"state"));
        WADispatchToMain(^{
            [self->_store setPresence:display forChatJID:chatJID];
        });
        return;
    }

    if ([evt isEqualToString:@"ack"]) {
        NSString *reqID = MCJSONNonEmptyStringForKey(dict, @"req_id");
        if (!reqID.length) return;
        BOOL ok = MCJSONBoolForKey(dict, @"ok", NO);
        if ([reqID isEqualToString:@"__sync_stickers_v2__"]) {
            if (ok) {
                WADispatchToMain(^{
                    [self->_store setKV:@"1" forKey:@"stickers_synced_v2"];
                });
            }
            return;
        }
        NSString *msgID = MCJSONNonEmptyStringForKey(dict, @"msg_id");
        NSString *ackJID = MCJSONNonEmptyStringForKey(dict, @"jid");
        int64_t tsMs = MCJSONInt64ForKey(dict, @"ts_ms", 0);
        NSString *err = MCJSONNonEmptyStringForKey(dict, @"error");

        __block BOOL isStartChatReq = NO;
        [self runOnIOQueueSync:^{
            if ([self->_pendingStartChatReqIDs containsObject:reqID]) {
                [self->_pendingStartChatReqIDs removeObject:reqID];
                isStartChatReq = YES;
            }
        }];
        if (isStartChatReq || ackJID.length) {
            NSString *resolvedJID = ok ? (ackJID ?: msgID) : nil;
            NSString *resolvedErr = ok ? nil : (err ?: @"Failed to start chat");
            WADispatchToMain(^{
                void (^cb)(NSString *, NSString * _Nullable, NSString * _Nullable) = self.onStartChatResolved;
                if (cb) cb(reqID, resolvedJID, resolvedErr);
            });
            return;
        }

        // Propagate send_media upload encryption metadata returned by wa-core into the reconciled message.
        NSString *directPath = MCJSONNonEmptyStringForKey(dict, @"direct_path");
        NSString *mediaKey = MCJSONNonEmptyStringForKey(dict, @"media_key_b64");
        NSString *fileEncSha = MCJSONNonEmptyStringForKey(dict, @"file_enc_sha256_b64");
        NSString *fileSha = MCJSONNonEmptyStringForKey(dict, @"file_sha256_b64");
        int64_t rawFileLen = MCJSONInt64ForKey(dict, @"file_length", 0);
        if (rawFileLen <= 0) rawFileLen = MCJSONInt64ForKey(dict, @"file_len", 0);
        uint64_t fileLength = (uint64_t)MAX((int64_t)0, rawFileLen);

        WAMediaDescriptor *mediaUpload = nil;
        if (ok && (directPath.length || mediaKey.length || fileEncSha.length || fileSha.length || fileLength > 0)) {
            mediaUpload = [[WAMediaDescriptor alloc] initWithMediaType:@""
                                                              mimeType:nil
                                                            directPath:directPath
                                                           mediaKeyB64:mediaKey
                                                      fileEncSha256B64:fileEncSha
                                                         fileSha256B64:fileSha
                                                            fileLength:fileLength
                                                                 width:0
                                                                height:0
                                                           durationSec:0
                                                              fileName:nil
                                                             localPath:nil
                                                          waveformData:nil];
        }

        WADispatchToMain(^{
            if (ok && msgID.length) {
                [self->_store reconcileOptimisticRequestID:reqID
                                           withServerMsgID:msgID
                                               timestampMs:tsMs
                                                    status:WAMessageStatusSent
                                               mediaUpload:mediaUpload];
            } else if (!ok) {
                [self->_store reconcileOptimisticRequestID:reqID
                                           withServerMsgID:msgID.length ? msgID : reqID
                                               timestampMs:tsMs
                                                    status:WAMessageStatusFailed];
                if (err.length) {
                    [self->_store setConnectionState:self->_store.connectionState
                                              qrCode:self->_store.qrCode
                                            pairCode:self->_store.pairCode
                                             selfJID:nil
                                            pushName:nil
                                       statusMessage:err];
                }
            }
        });
        return;
    }

    if ([evt isEqualToString:@"avatar_ready"]) {
        NSString *jid = MCJSONNonEmptyStringForKey(dict, @"jid");
        NSString *path = MCJSONNonEmptyStringForKey(dict, @"path");
        NSString *err = MCJSONNonEmptyStringForKey(dict, @"error");
        if (jid.length && path.length && !err.length) {
            WADispatchToMain(^{
                [self->_store setChat:jid avatarPath:path];
            });
        } else if (jid.length) {
            WADispatchToMain(^{
                void (^failCb)(NSString *) = self.onAvatarFetchFailed;
                if (failCb) failCb(jid);
            });
        }
        return;
    }

    if ([evt isEqualToString:@"media_ready"]) {
        NSString *chatJID = MCJSONNonEmptyStringForKey(dict, @"chat_jid");
        NSString *msgID = MCJSONNonEmptyStringForKey(dict, @"msg_id");
        NSString *path = MCJSONNonEmptyStringForKey(dict, @"path");
        NSString *err = MCJSONNonEmptyStringForKey(dict, @"error");
        if ([chatJID isEqualToString:@"__sticker__"]) {
            if (msgID.length && path.length && !err.length) {
                WADispatchToMain(^{
                    [self->_store setStickerLocalPath:path forStickerID:msgID];
                });
            }
            return;
        }
        if (chatJID.length && msgID.length && path.length && !err.length) {
            WADispatchToMain(^{
                [self->_store setMessageMediaLocalPath:path forChat:chatJID msgID:msgID];
            });
        } else if (err.length) {
            NSString *status = [NSString stringWithFormat:@"Media download failed: %@", err];
            WADispatchToMain(^{
                [self->_store setConnectionState:self->_store.connectionState
                                          qrCode:self->_store.qrCode
                                        pairCode:self->_store.pairCode
                                         selfJID:nil
                                        pushName:nil
                                   statusMessage:status];
            });
        }
        return;
    }
}

@end
