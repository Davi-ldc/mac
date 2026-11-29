// State mutations, optimistic reconciliation, sync reload, presence, and logout wipe for WAStore.
#import "data/store_internal.h"

static const int64_t kWAPresenceExpirySeconds = 25;

static WAChat *WAMergePartialChatInMemory(WAChat * _Nullable existing,
                                          WAPartialChat *partial,
                                          NSString * _Nullable presenceOverlay) {
    WAChat *inc = partial.chat;
    WAChatFieldMask m = partial.presentFields;
    if (!existing) {
        NSString *presence = inc.presenceText.length ? inc.presenceText : presenceOverlay;
        return (presence.length && !inc.presenceText.length)
            ? [inc chatByUpdatingPresenceText:presence]
            : inc;
    }

    NSString *name = inc.name.length ? inc.name : existing.name;
    NSString *phone = ((m & WAChatFieldPhoneNumber) && inc.phoneNumber.length)
        ? inc.phoneNumber
        : (existing.phoneNumber ?: inc.phoneNumber);
    BOOL isGroup = (m & WAChatFieldIsGroup) ? inc.isGroup : existing.isGroup;
    NSString *avatar = inc.avatarPath.length ? inc.avatarPath : existing.avatarPath;

    BOOL newerTs = (inc.lastMessageTimestampMs > existing.lastMessageTimestampMs);
    BOOL sameTs = (inc.lastMessageTimestampMs == existing.lastMessageTimestampMs);
    BOOL newerOrSame = (newerTs || sameTs);

    NSString *lastID = (newerOrSame && inc.lastMessageID.length) ? inc.lastMessageID : existing.lastMessageID;
    NSString *lastPreview = (newerOrSame && inc.lastMessagePreview.length) ? inc.lastMessagePreview : existing.lastMessagePreview;
    int64_t lastTs = MAX(existing.lastMessageTimestampMs, inc.lastMessageTimestampMs);

    BOOL hasLastFromMe = (m & WAChatFieldLastFromMe) != 0;
    BOOL differentSameTsID = (sameTs && inc.lastMessageID.length &&
                              ![inc.lastMessageID isEqualToString:(existing.lastMessageID ?: @"")]);
    BOOL takeFromMe = (newerTs && (inc.lastMessageID.length || inc.lastMessagePreview.length || hasLastFromMe)) ||
                      (sameTs && (hasLastFromMe || differentSameTsID));
    BOOL lastFromMe = takeFromMe ? inc.lastMessageFromMe : existing.lastMessageFromMe;

    WAMessageStatus lastStatus = existing.lastMessageStatus;
    if (m & WAChatFieldLastStatus) {
        if (newerTs || differentSameTsID) {
            lastStatus = inc.lastMessageStatus;
        } else if (sameTs && WAStatusRank(inc.lastMessageStatus) > WAStatusRank(existing.lastMessageStatus)) {
            lastStatus = inc.lastMessageStatus;
        }
    }

    NSInteger unread = (m & WAChatFieldUnreadCount) ? inc.unreadCount : existing.unreadCount;
    BOOL pinned = (m & WAChatFieldPinned) ? inc.pinned : existing.pinned;
    BOOL muted = (m & WAChatFieldMuted) ? inc.muted : existing.muted;
    BOOL archived = (m & WAChatFieldArchived) ? inc.archived : existing.archived;
    BOOL favorite = (m & WAChatFieldFavorite) ? inc.favorite : existing.favorite;
    NSString *draft = (m & WAChatFieldDraftText) ? inc.draftText : existing.draftText;
    NSString *presence = inc.presenceText.length ? inc.presenceText : (presenceOverlay ?: existing.presenceText);

    NSString *lastSenderName = existing.lastMessageSenderName;
    if ((m & WAChatFieldLastSenderName) && newerOrSame) {
        lastSenderName = inc.lastMessageSenderName;
    } else if (newerTs && (inc.lastMessageID.length || inc.lastMessagePreview.length)) {
        lastSenderName = inc.lastMessageSenderName;
    }
    WAMessageKind lastKind = existing.lastMessageKind;
    if ((m & WAChatFieldLastMsgKind) && newerOrSame) {
        lastKind = inc.lastMessageKind;
    } else if (newerTs && (inc.lastMessageID.length || inc.lastMessagePreview.length)) {
        lastKind = inc.lastMessageKind;
    }

    NSString *topic = (m & WAChatFieldTopic) ? inc.topic : existing.topic;
    NSArray<WAGroupParticipant *> *participants = (m & WAChatFieldParticipants) ? inc.participants : existing.participants;
    NSString *linkedParentJID = (m & WAChatFieldLinkedParentJID) ? inc.linkedParentJID : existing.linkedParentJID;
    BOOL isCommunity = (m & WAChatFieldIsCommunity) ? inc.isCommunity : existing.isCommunity;

    return [[WAChat alloc] initWithJID:inc.jid
                                  name:name
                           phoneNumber:phone
                               isGroup:isGroup
                            avatarPath:avatar
                         lastMessageID:lastID
                    lastMessagePreview:lastPreview
                lastMessageTimestampMs:lastTs
                     lastMessageFromMe:lastFromMe
                     lastMessageStatus:lastStatus
                 lastMessageSenderName:lastSenderName
                       lastMessageKind:lastKind
                           unreadCount:unread
                                pinned:pinned
                                 muted:muted
                              archived:archived
                              favorite:favorite
                             draftText:draft
                          presenceText:presence
                                 topic:topic
                          participants:participants
                       linkedParentJID:linkedParentJID
                           isCommunity:isCommunity];
}

@implementation WAStore (Mutations)

- (void)upsertChats:(NSArray<WAChat *> *)chats {
    if (!chats.count) return;
    NSMutableArray<WAPartialChat *> *partials = [NSMutableArray arrayWithCapacity:chats.count];
    for (WAChat *c in chats) {
        if (!c.jid.length) continue;
        WAChatFieldMask mask = WAChatFieldIsGroup | WAChatFieldUnreadCount | WAChatFieldPinned |
                               WAChatFieldMuted | WAChatFieldArchived | WAChatFieldLastFromMe |
                               WAChatFieldLastStatus;
        if (c.name.length) mask |= WAChatFieldName;
        if (c.phoneNumber.length) mask |= WAChatFieldPhoneNumber;
        if (c.avatarPath.length) mask |= WAChatFieldAvatarPath;
        if (c.lastMessageID.length) mask |= WAChatFieldLastMsgID;
        if (c.lastMessagePreview.length) mask |= WAChatFieldLastPreview;
        if (c.lastMessageTimestampMs > 0) mask |= WAChatFieldLastMsgTs;
        if (c.draftText.length) mask |= WAChatFieldDraftText;
        if (c.lastMessageSenderName.length) mask |= WAChatFieldLastSenderName;
        if (c.lastMessageKind != WAMessageKindText || c.lastMessageID.length) mask |= WAChatFieldLastMsgKind;
        if (c.topic.length) mask |= WAChatFieldTopic;
        if (c.participants.count) mask |= WAChatFieldParticipants;
        if (c.favorite) mask |= WAChatFieldFavorite;
        if (c.linkedParentJID.length) mask |= WAChatFieldLinkedParentJID;
        if (c.isCommunity) mask |= WAChatFieldIsCommunity;
        [partials addObject:[[WAPartialChat alloc] initWithChat:c presentFields:mask]];
    }
    [self upsertPartialChats:partials];
}

- (void)upsertPartialChats:(NSArray<WAPartialChat *> *)partials {
    if (!partials.count) return;
    NSMutableSet<NSString *> *touchedJIDs = [NSMutableSet setWithCapacity:partials.count];
    for (WAPartialChat *p in partials) {
        if (p.jid.length) [touchedJIDs addObject:p.jid];
    }
    if (!touchedJIDs.count) return;

    if (_database) {
        [_database upsertPartialChats:partials];
        [self reloadFromDatabaseAfterSyncChats:touchedJIDs messages:nil isHistorySync:YES];
        return;
    }

    for (WAPartialChat *p in partials) {
        if (!p.jid.length) continue;
        WAChat *existing = _chatsByJID[p.jid] ?: _archivedChatsByJID[p.jid];
        WAChat *merged = WAMergePartialChatInMemory(existing, p, _presenceByChatJID[p.jid]);
        [self storeChatInMemory:merged];
    }
    [self rebuildSortedChats];
    [self noteFlags:(WAChangeFlagChats | WAChangeFlagHistorySync) chatJIDs:touchedJIDs messageIDs:nil];
}

- (WAMessage *)mergeMessageIntoCache:(WAMessage *)message outWasNew:(BOOL * _Nullable)outWasNew {
    if (outWasNew) *outWasNew = YES;
    NSMutableArray<WAMessage *> *list = _messagesByChatJID[message.chatJID];
    if (!list) return message;

    NSUInteger replaceIdx = NSNotFound;
    for (NSUInteger i = 0; i < list.count; i++) {
        WAMessage *cur = list[i];
        if ([cur.msgID isEqualToString:message.msgID] ||
            (message.localReqID.length && [cur.localReqID isEqualToString:message.localReqID])) {
            replaceIdx = i;
            break;
        }
    }
    WAMessage *effective = message;
    if (replaceIdx != NSNotFound) {
        if (outWasNew) *outWasNew = NO;
        WAMessage *existing = list[replaceIdx];
        WAMessage *merged = message;
        int64_t finalTs = (merged.edited && existing.timestampMs > 0) ? existing.timestampMs
            : (merged.timestampMs > 0 ? merged.timestampMs : existing.timestampMs);
        WAMessageStatus finalStatus = (WAStatusRank(merged.status) > WAStatusRank(existing.status))
            ? merged.status : existing.status;
        WAMediaDescriptor *finalMedia = merged.media ?: existing.media;
        if (finalMedia && !finalMedia.localPath.length && existing.media.localPath.length) {
            finalMedia = [finalMedia mediaByUpdatingLocalPath:existing.media.localPath];
        }
        NSArray<WAReaction *> *finalReactions = merged.reactions.count ? merged.reactions : existing.reactions;

        merged = [[WAMessage alloc] initWithMsgID:merged.msgID
                                          chatJID:merged.chatJID
                                        senderJID:merged.senderJID ?: existing.senderJID
                                       senderName:merged.senderName ?: existing.senderName
                                           fromMe:merged.fromMe
                                      timestampMs:finalTs
                                             kind:merged.kind
                                           status:finalStatus
                                             text:merged.text
                                          caption:merged.caption
                                        replyToID:merged.replyToID ?: existing.replyToID
                                  replySenderName:merged.replySenderName ?: existing.replySenderName
                                     replyPreview:merged.replyPreview ?: existing.replyPreview
                                            media:finalMedia
                                        reactions:finalReactions
                                           edited:(merged.edited || existing.edited)
                                       localReqID:merged.localReqID ?: existing.localReqID];
        list[replaceIdx] = merged;
        effective = merged;
    } else {
        [list addObject:message];
    }
    [list sortUsingComparator:^NSComparisonResult(WAMessage *a, WAMessage *b) {
        return WACompareMessagesAsc(a, b);
    }];
    return effective;
}

- (void)upsertMessages:(NSArray<WAMessage *> *)messages {
    [self upsertMessages:messages isHistorySync:NO];
}

- (void)upsertMessages:(NSArray<WAMessage *> *)messages isHistorySync:(BOOL)isHistorySync {
    if (!messages.count) return;
    if (_database) {
        [_database upsertMessages:messages isHistorySync:isHistorySync];
        NSMutableSet<NSString *> *touchedChats = [NSMutableSet setWithCapacity:messages.count];
        NSMutableSet<NSString *> *touchedMsgIDs = [NSMutableSet setWithCapacity:messages.count];
        for (WAMessage *m in messages) {
            if (!m.chatJID.length || !m.msgID.length) continue;
            [touchedChats addObject:m.chatJID];
            [touchedMsgIDs addObject:m.msgID];
        }
        if (touchedChats.count) {
            [self reloadFromDatabaseAfterSyncChats:touchedChats messages:touchedMsgIDs isHistorySync:isHistorySync];
        }
        return;
    }

    // In-memory fallback when running without SQLite.
    NSMutableSet<NSString *> *touchedChats = [NSMutableSet set];
    WAChangeFlags batchFlags = WAChangeFlagChats | WAChangeFlagMessages |
                               (isHistorySync ? WAChangeFlagHistorySync : WAChangeFlagLiveMessage);

    for (WAMessage *m in messages) {
        if (!m.chatJID.length || !m.msgID.length) continue;
        [touchedChats addObject:m.chatJID];

        BOOL newInCache = YES;
        WAMessage *effectiveMsg = [self mergeMessageIntoCache:m outWasNew:&newInCache];

        WAChat *chat = _chatsByJID[m.chatJID] ?: _archivedChatsByJID[m.chatJID];
        if (!chat) {
            BOOL isGroup = WAIsGroupJID(m.chatJID);
            chat = [[WAChat alloc] initWithJID:m.chatJID
                                          name:(!isGroup && !m.fromMe && m.senderName.length) ? m.senderName : @""
                                   phoneNumber:isGroup ? nil : WAFormatPhoneFromJID(m.chatJID)
                                       isGroup:isGroup
                                    avatarPath:nil
                                 lastMessageID:nil
                            lastMessagePreview:nil
                        lastMessageTimestampMs:0
                             lastMessageFromMe:NO
                             lastMessageStatus:WAMessageStatusSent
                                   unreadCount:0
                                        pinned:NO
                                         muted:NO
                                      archived:NO
                                     draftText:nil
                                  presenceText:_presenceByChatJID[m.chatJID]];
        }

        BOOL isActiveAndOpen = ([m.chatJID isEqualToString:_activeChatJID] && _activeChatVisible);
        BOOL incUnread = (!isHistorySync && newInCache && !m.fromMe && !isActiveAndOpen &&
                          m.kind != WAMessageKindSystem && m.kind != WAMessageKindRevoked &&
                          m.status != WAMessageStatusRead && m.status != WAMessageStatusPlayed);
        if (isActiveAndOpen && !isHistorySync && !m.fromMe) {
            chat = [chat chatByUpdatingUnreadCount:0];
        }
        chat = [chat chatByUpdatingLastMessage:effectiveMsg incrementUnread:incUnread];
        [self storeChatInMemory:chat];
        [self noteFlags:batchFlags chatJID:m.chatJID messageID:m.msgID];
    }

    if (touchedChats.count) {
        [self rebuildSortedChats];
    }
    BOOL hasSticker = NO;
    for (WAMessage *m in messages) {
        if (m.kind == WAMessageKindSticker) {
            hasSticker = YES;
            if (!_database) {
                WAStickerItem *item = WAStickerItemFromMessage(m);
                if (item) {
                    BOOL prevFav = [self isStickerFavoritedWithID:item.stickerID];
                    [self upsertStickers:@[ prevFav ? [item stickerByUpdatingFavorite:YES] : item ]];
                }
            }
        }
    }
    if (hasSticker && _database) {
        [self reloadStickersFromDatabase];
    }
}

- (void)insertOptimisticMessage:(WAMessage *)message {
    if (!message.chatJID.length || !message.msgID.length) return;
    [_database insertOptimisticMessage:message];
    [self mergeMessageIntoCache:message outWasNew:NULL];

    WAChat *chat = [self chatWithJID:message.chatJID];
    if (!chat) {
        BOOL isGroup = WAIsGroupJID(message.chatJID);
        chat = [[WAChat alloc] initWithJID:message.chatJID
                                      name:@""
                               phoneNumber:isGroup ? nil : WAFormatPhoneFromJID(message.chatJID)
                                   isGroup:isGroup
                                avatarPath:nil
                             lastMessageID:nil
                        lastMessagePreview:nil
                    lastMessageTimestampMs:0
                         lastMessageFromMe:YES
                         lastMessageStatus:message.status
                               unreadCount:0
                                    pinned:NO
                                     muted:NO
                                  archived:NO
                                 draftText:nil
                              presenceText:_presenceByChatJID[message.chatJID]];
    }
    chat = [chat chatByUpdatingLastMessage:message incrementUnread:NO];
    [self storeChatInMemory:chat];
    [self rebuildSortedChats];
    [self noteFlags:(WAChangeFlagChats | WAChangeFlagMessages | WAChangeFlagLiveMessage)
            chatJID:message.chatJID
          messageID:message.msgID];
}

- (void)reconcileOptimisticRequestID:(NSString *)reqID
                     withServerMsgID:(NSString *)msgID
                         timestampMs:(int64_t)tsMs
                              status:(WAMessageStatus)status {
    [self reconcileOptimisticRequestID:reqID
                       withServerMsgID:msgID
                           timestampMs:tsMs
                                status:status
                           mediaUpload:nil];
}

- (void)reconcileOptimisticRequestID:(NSString *)reqID
                     withServerMsgID:(NSString *)msgID
                         timestampMs:(int64_t)tsMs
                              status:(WAMessageStatus)status
                         mediaUpload:(WAMediaDescriptor *)mediaUpload {
    if (!reqID.length || !msgID.length) return;
    NSString *dbOldMsgID = nil;
    WAMessage *reconciled = [_database reconcileOptimisticRequestID:reqID
                                                    withServerMsgID:msgID
                                                        timestampMs:tsMs
                                                             status:status
                                                        mediaUpload:mediaUpload
                                                        outOldMsgID:&dbOldMsgID];
    NSString *targetChatJID = reconciled.chatJID;
    NSString *oldOptMsgID = dbOldMsgID;
    WAMessage *finalReconciledMessage = reconciled;

    for (NSString *chatJID in _messagesByChatJID) {
        NSMutableArray<WAMessage *> *list = _messagesByChatJID[chatJID];
        NSUInteger optIdx = NSNotFound;
        NSUInteger existingSrvIdx = NSNotFound;
        for (NSUInteger i = 0; i < list.count; i++) {
            WAMessage *m = list[i];
            if ([m.localReqID isEqualToString:reqID]) optIdx = i;
            if ([m.msgID isEqualToString:msgID]) existingSrvIdx = i;
        }
        if (optIdx != NSNotFound) {
            WAMessage *opt = list[optIdx];
            if (!oldOptMsgID.length) oldOptMsgID = opt.msgID;
            targetChatJID = chatJID;
            if (existingSrvIdx != NSNotFound && existingSrvIdx != optIdx) {
                WAMessage *srv = list[existingSrvIdx];
                WAMessage *mergedSrv = srv;
                WAMediaDescriptor *sm = mergedSrv.media;
                WAMediaDescriptor *om = opt.media;
                if (sm || om) {
                    WAMediaDescriptor *base = sm ?: om;
                    WAMediaDescriptor *combined = [[WAMediaDescriptor alloc]
                        initWithMediaType:base.mediaType
                                 mimeType:sm.mimeType.length ? sm.mimeType : om.mimeType
                               directPath:mediaUpload.directPath.length ? mediaUpload.directPath : (sm.directPath.length ? sm.directPath : om.directPath)
                              mediaKeyB64:mediaUpload.mediaKeyB64.length ? mediaUpload.mediaKeyB64 : (sm.mediaKeyB64.length ? sm.mediaKeyB64 : om.mediaKeyB64)
                         fileEncSha256B64:mediaUpload.fileEncSha256B64.length ? mediaUpload.fileEncSha256B64 : (sm.fileEncSha256B64.length ? sm.fileEncSha256B64 : om.fileEncSha256B64)
                            fileSha256B64:mediaUpload.fileSha256B64.length ? mediaUpload.fileSha256B64 : (sm.fileSha256B64.length ? sm.fileSha256B64 : om.fileSha256B64)
                               fileLength:mediaUpload.fileLength > 0 ? mediaUpload.fileLength : (sm.fileLength > 0 ? sm.fileLength : om.fileLength)
                                    width:sm.width > 0 ? sm.width : om.width
                                   height:sm.height > 0 ? sm.height : om.height
                              durationSec:sm.durationSec > 0 ? sm.durationSec : om.durationSec
                                 fileName:sm.fileName.length ? sm.fileName : om.fileName
                                localPath:sm.localPath.length ? sm.localPath : om.localPath
                             waveformData:sm.waveformData.length ? sm.waveformData : om.waveformData
                               isAnimated:(sm.isAnimated || om.isAnimated)
                                thumbPath:sm.thumbPath.length ? sm.thumbPath : om.thumbPath];
                    mergedSrv = [mergedSrv messageByUpdatingMedia:combined];
                }
                if (WAStatusRank(status) > WAStatusRank(mergedSrv.status)) {
                    mergedSrv = [mergedSrv messageByUpdatingStatus:status];
                }
                list[existingSrvIdx] = mergedSrv;
                finalReconciledMessage = mergedSrv;
                [list removeObjectAtIndex:optIdx];
            } else {
                WAMessageStatus nextStatus = (WAStatusRank(status) > WAStatusRank(opt.status))
                    ? status : opt.status;
                WAMessage *replacement = reconciled ?: [opt messageByReconcilingServerMsgID:msgID
                                                                                timestampMs:tsMs
                                                                                     status:nextStatus];
                if (!replacement.media.localPath.length && opt.media.localPath.length) {
                    replacement = [replacement messageByUpdatingMediaLocalPath:opt.media.localPath];
                }
                if (!reconciled && mediaUpload && replacement.media) {
                    WAMediaDescriptor *upMedia = [replacement.media mediaByUpdatingUploadDirectPath:mediaUpload.directPath
                                                                                        mediaKeyB64:mediaUpload.mediaKeyB64
                                                                                   fileEncSha256B64:mediaUpload.fileEncSha256B64
                                                                                      fileSha256B64:mediaUpload.fileSha256B64
                                                                                         fileLength:mediaUpload.fileLength];
                    replacement = [replacement messageByUpdatingMedia:upMedia];
                }
                list[optIdx] = replacement;
                finalReconciledMessage = replacement;
            }
            [list sortUsingComparator:^NSComparisonResult(WAMessage *a, WAMessage *b) {
                return WACompareMessagesAsc(a, b);
            }];
            break;
        }
    }

    if (finalReconciledMessage && finalReconciledMessage.kind == WAMessageKindSticker) {
        WAStickerItem *stickerItem = WAStickerItemFromMessage(finalReconciledMessage);
        if (stickerItem) {
            BOOL prevFav = [self isStickerFavoritedWithID:stickerItem.stickerID] ||
                           (stickerItem.fileSha256B64.length > 0 && [self isStickerFavoritedWithID:stickerItem.fileSha256B64]);
            [self upsertStickers:@[ prevFav ? [stickerItem stickerByUpdatingFavorite:YES] : stickerItem ]];
        }
    }

    if (targetChatJID.length) {
        NSString *localPrefixed = [@"local-" stringByAppendingString:reqID];
        WAChat *chat = _chatsByJID[targetChatJID] ?: _archivedChatsByJID[targetChatJID];
        if (chat && ((oldOptMsgID.length && [chat.lastMessageID isEqualToString:oldOptMsgID]) ||
                     [chat.lastMessageID isEqualToString:localPrefixed] ||
                     [chat.lastMessageID isEqualToString:msgID] ||
                     [chat.lastMessageID isEqualToString:reqID])) {
            WAMessageStatus finalStatus = (WAStatusRank(status) > WAStatusRank(chat.lastMessageStatus))
                ? status : chat.lastMessageStatus;
            WAChat *updated = [[WAChat alloc] initWithJID:chat.jid
                                                     name:chat.name
                                              phoneNumber:chat.phoneNumber
                                                  isGroup:chat.isGroup
                                               avatarPath:chat.avatarPath
                                            lastMessageID:msgID
                                       lastMessagePreview:chat.lastMessagePreview
                                   lastMessageTimestampMs:MAX(chat.lastMessageTimestampMs, tsMs)
                                        lastMessageFromMe:chat.lastMessageFromMe
                                        lastMessageStatus:finalStatus
                                    lastMessageSenderName:chat.lastMessageSenderName
                                          lastMessageKind:chat.lastMessageKind
                                              unreadCount:chat.unreadCount
                                                   pinned:chat.pinned
                                                    muted:chat.muted
                                                 archived:chat.archived
                                                 favorite:chat.favorite
                                                draftText:chat.draftText
                                             presenceText:chat.presenceText
                                                    topic:chat.topic
                                             participants:chat.participants
                                          linkedParentJID:chat.linkedParentJID
                                              isCommunity:chat.isCommunity];
            [self storeChatInMemory:updated];
            [self rebuildSortedChats];
        }
        [self noteFlags:(WAChangeFlagChats | WAChangeFlagMessages | WAChangeFlagLiveMessage)
                chatJID:targetChatJID
              messageID:msgID];
    }
}

- (void)applyReceiptForChat:(NSString *)chatJID
                     msgIDs:(NSArray<NSString *> *)msgIDs
                     status:(WAMessageStatus)status {
    if (!chatJID.length || !msgIDs.count) return;
    [_database applyReceiptForChat:chatJID msgIDs:msgIDs status:status];

    NSSet<NSString *> *idSet = [NSSet setWithArray:msgIDs];
    int newRank = WAStatusRank(status);

    NSMutableArray<WAMessage *> *list = _messagesByChatJID[chatJID];
    if (list) {
        for (NSUInteger i = 0; i < list.count; i++) {
            WAMessage *m = list[i];
            if ([idSet containsObject:m.msgID] && WAStatusRank(m.status) < newRank) {
                list[i] = [m messageByUpdatingStatus:status];
            }
        }
    }

    WAChat *chat = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    if (chat && chat.lastMessageID.length && [idSet containsObject:chat.lastMessageID]) {
        if (WAStatusRank(chat.lastMessageStatus) < newRank) {
            WAChat *updated = [chat chatByUpdatingLastMessageStatus:status forMsgID:chat.lastMessageID];
            [self storeChatInMemory:updated];
            if (!updated.archived) {
                [self replaceChatInSortedList:updated];
            }
        }
    }

    [self noteFlags:(WAChangeFlagChats | WAChangeFlagMessages)
           chatJIDs:[NSSet setWithObject:chatJID]
         messageIDs:idSet];
}

- (void)applyReaction:(WAReaction *)reaction
              chatJID:(NSString *)chatJID
          targetMsgID:(NSString *)targetMsgID {
    if (!chatJID.length || !targetMsgID.length) return;
    NSArray<WAReaction *> *updatedReactions = _database
        ? [_database applyReaction:reaction chatJID:chatJID targetMsgID:targetMsgID]
        : nil;

    NSMutableArray<WAMessage *> *list = _messagesByChatJID[chatJID];
    if (list) {
        for (NSUInteger i = 0; i < list.count; i++) {
            WAMessage *m = list[i];
            if ([m.msgID isEqualToString:targetMsgID]) {
                NSArray<WAReaction *> *nextRx = updatedReactions;
                if (!nextRx) {
                    NSMutableArray<WAReaction *> *mut = [NSMutableArray arrayWithCapacity:m.reactions.count + 1];
                    for (WAReaction *existing in m.reactions) {
                        if (![existing.senderJID isEqualToString:reaction.senderJID]) {
                            [mut addObject:existing];
                        }
                    }
                    if (reaction.emoji.length) [mut addObject:reaction];
                    nextRx = mut;
                }
                list[i] = [m messageByUpdatingReactions:nextRx];
                break;
            }
        }
    }
    [self noteFlags:WAChangeFlagMessages chatJID:chatJID messageID:targetMsgID];
}

- (void)revokeMessageInChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    [_database revokeMessageInChat:chatJID msgID:msgID];

    NSMutableArray<WAMessage *> *list = _messagesByChatJID[chatJID];
    if (list) {
        for (NSUInteger i = 0; i < list.count; i++) {
            if ([list[i].msgID isEqualToString:msgID]) {
                list[i] = [list[i] messageByRevoking];
                break;
            }
        }
    }
    WAChat *chat = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    if (chat && [chat.lastMessageID isEqualToString:msgID]) {
        WAChat *updated = [chat chatByUpdatingLastMessagePreview:@"This message was deleted"
                                                            kind:WAMessageKindRevoked
                                                        forMsgID:msgID];
        [self storeChatInMemory:updated];
        if (!updated.archived) {
            [self replaceChatInSortedList:updated];
        }
    }
    [self noteFlags:(WAChangeFlagChats | WAChangeFlagMessages) chatJID:chatJID messageID:msgID];
}

- (void)deleteMessageLocallyInChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    [_database deleteMessageLocallyInChat:chatJID msgID:msgID];

    NSMutableArray<WAMessage *> *list = _messagesByChatJID[chatJID];
    if (list) {
        for (NSUInteger i = 0; i < list.count; i++) {
            if ([list[i].msgID isEqualToString:msgID]) {
                [list removeObjectAtIndex:i];
                break;
            }
        }
    }

    WAChat *existing = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    if (_database) {
        WAChat *reloaded = [_database chatWithJID:chatJID];
        if (reloaded) {
            if (existing.presenceText.length && !reloaded.presenceText.length) {
                reloaded = [reloaded chatByUpdatingPresenceText:existing.presenceText];
            }
            [self storeChatInMemory:reloaded];
            [self rebuildSortedChats];
        }
    } else if (existing && [existing.lastMessageID isEqualToString:msgID]) {
        WAMessage *newest = list.lastObject;
        NSString *lastSenderName = (newest && !newest.fromMe && existing.isGroup && newest.senderName.length)
            ? newest.senderName
            : nil;
        WAChat *updated = [[WAChat alloc] initWithJID:existing.jid
                                                 name:existing.name
                                          phoneNumber:existing.phoneNumber
                                              isGroup:existing.isGroup
                                           avatarPath:existing.avatarPath
                                        lastMessageID:newest.msgID
                                   lastMessagePreview:newest.displayPreviewText
                               lastMessageTimestampMs:newest.timestampMs
                                    lastMessageFromMe:newest.fromMe
                                    lastMessageStatus:newest ? newest.status : WAMessageStatusPending
                                lastMessageSenderName:lastSenderName
                                      lastMessageKind:newest ? newest.kind : WAMessageKindText
                                          unreadCount:existing.unreadCount
                                               pinned:existing.pinned
                                                muted:existing.muted
                                             archived:existing.archived
                                             favorite:existing.favorite
                                            draftText:existing.draftText
                                         presenceText:existing.presenceText
                                                topic:existing.topic
                                         participants:existing.participants
                                      linkedParentJID:existing.linkedParentJID
                                          isCommunity:existing.isCommunity];
        [self storeChatInMemory:updated];
        [self rebuildSortedChats];
    }

    [self noteFlags:(WAChangeFlagChats | WAChangeFlagMessages) chatJID:chatJID messageID:msgID];
}

- (void)markChatRead:(NSString *)chatJID {
    if (!chatJID.length) return;
    BOOL dbChanged = _database ? [_database markChatRead:chatJID] : NO;
    WAChat *chat = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    BOOL memChanged = (chat != nil && chat.unreadCount > 0);
    if (memChanged) {
        WAChat *updated = [chat chatByUpdatingUnreadCount:0];
        [self storeChatInMemory:updated];
        if (!updated.archived) {
            [self replaceChatInSortedList:updated];
        }
    }
    if (dbChanged || memChanged) {
        [self noteFlags:WAChangeFlagChats chatJID:chatJID messageID:nil];
    }
}

- (void)setChat:(NSString *)chatJID pinned:(BOOL)pinned {
    if (!chatJID.length) return;
    [_database setChat:chatJID pinned:pinned];
    WAChat *chat = [self chatWithJID:chatJID];
    if (chat) {
        [self storeChatInMemory:[chat chatByUpdatingPinned:pinned]];
        [self rebuildSortedChats];
        [self noteFlags:WAChangeFlagChats chatJID:chatJID messageID:nil];
    }
}

- (void)setChat:(NSString *)chatJID muted:(BOOL)muted {
    if (!chatJID.length) return;
    [_database setChat:chatJID muted:muted];
    WAChat *chat = [self chatWithJID:chatJID];
    if (chat) {
        WAChat *updated = [chat chatByUpdatingMuted:muted];
        if (_chatsByJID[chatJID] || _archivedChatsByJID[chatJID]) {
            [self storeChatInMemory:updated];
            if (!updated.archived) {
                [self replaceChatInSortedList:updated];
            }
        }
        [self noteFlags:WAChangeFlagChats chatJID:chatJID messageID:nil];
    }
}

- (void)setChat:(NSString *)chatJID archived:(BOOL)archived {
    if (!chatJID.length) return;
    [_database setChat:chatJID archived:archived];
    if (_database) {
        _archivedLoaded = NO;
        [self reloadTopChatsFromDatabaseWithLimit:kWAMaxCachedChats];
        [self noteFlags:WAChangeFlagChats chatJID:chatJID messageID:nil];
        return;
    }
    WAChat *chat = [self chatWithJID:chatJID];
    if (chat) {
        [self storeChatInMemory:[chat chatByUpdatingArchived:archived]];
        [self rebuildSortedChats];
        [self noteFlags:WAChangeFlagChats chatJID:chatJID messageID:nil];
    }
}

- (void)setChat:(NSString *)chatJID avatarPath:(NSString *)avatarPath {
    if (!chatJID.length) return;
    [_database setChat:chatJID avatarPath:avatarPath];
    WAChat *chat = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    if (chat) {
        WAChat *updated = [chat chatByUpdatingAvatarPath:avatarPath];
        [self storeChatInMemory:updated];
        if (!updated.archived) {
            [self replaceChatInSortedList:updated];
        }
        [self noteFlags:WAChangeFlagChats chatJID:chatJID messageID:nil];
    }
}

- (void)setChat:(NSString *)chatJID draftText:(NSString *)draftText {
    if (!chatJID.length) return;
    [_database setChat:chatJID draftText:draftText];
    WAChat *chat = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    if (chat) {
        WAChat *updated = [chat chatByUpdatingDraftText:draftText];
        [self storeChatInMemory:updated];
        if (!updated.archived) {
            [self replaceChatInSortedList:updated];
        }
        [self noteFlags:WAChangeFlagChats chatJID:chatJID messageID:nil];
    }
}

- (void)setMessageMediaLocalPath:(NSString *)localPath forChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    [_database setMessageMediaLocalPath:localPath forChat:chatJID msgID:msgID];
    NSString *syncedStickerID = nil;
    NSMutableArray<WAMessage *> *list = _messagesByChatJID[chatJID];
    if (list) {
        for (NSUInteger i = 0; i < list.count; i++) {
            if ([list[i].msgID isEqualToString:msgID]) {
                list[i] = [list[i] messageByUpdatingMediaLocalPath:localPath];
                if (list[i].kind == WAMessageKindSticker && localPath.length) {
                    WAStickerItem *st = WAStickerItemFromMessage(list[i]);
                    syncedStickerID = st.stickerID;
                }
                break;
            }
        }
    }
    if (syncedStickerID.length) {
        for (NSUInteger i = 0; i < _stickers.count; i++) {
            if ([_stickers[i].stickerID isEqualToString:syncedStickerID]) {
                _stickers[i] = [_stickers[i] stickerByUpdatingLocalPath:localPath];
                break;
            }
        }
        [self noteFlags:(WAChangeFlagMessages | WAChangeFlagExtras) chatJID:chatJID messageID:msgID];
        return;
    }
    [self noteFlags:WAChangeFlagMessages chatJID:chatJID messageID:msgID];
}

- (void)setConnectionState:(WAConnectionState)state
                    qrCode:(NSString *)qrCode
                  pairCode:(NSString *)pairCode
                   selfJID:(NSString *)selfJID
                  pushName:(NSString *)pushName
             statusMessage:(NSString *)statusMessage {
    _connectionState = state;
    BOOL clearPairing = (state == WAConnectionConnected ||
                         state == WAConnectionLoggedOut ||
                         state == WAConnectionStreamReplaced);
    _qrCode = clearPairing ? nil : [qrCode copy];
    _pairCode = clearPairing ? nil : [pairCode copy];
    if (selfJID.length) {
        _selfJID = [selfJID copy];
        [self setKV:_selfJID forKey:@"self_jid"];
    }
    if (pushName.length) {
        _pushName = [pushName copy];
        [self setKV:_pushName forKey:@"push_name"];
    }
    _statusMessage = [statusMessage copy];
    [self noteFlags:WAChangeFlagConnection chatJID:nil messageID:nil];
}

- (void)setPresence:(NSString *)presenceText forChatJID:(NSString *)chatJID {
    if (!chatJID.length) return;
    uint64_t nextGen = _presenceGenByChatJID[chatJID].unsignedLongLongValue + 1ULL;
    _presenceGenByChatJID[chatJID] = @(nextGen);

    if (presenceText.length) {
        _presenceByChatJID[chatJID] = [presenceText copy];
    } else {
        [_presenceByChatJID removeObjectForKey:chatJID];
    }
    // Presence never affects pinned/timestamp sort order: update cached chat pointer in place without sorting.
    WAChat *chat = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    if (chat) {
        WAChat *updated = [chat chatByUpdatingPresenceText:presenceText];
        [self storeChatInMemory:updated];
        if (!updated.archived) {
            [self replaceChatInSortedList:updated];
        }
    }
    [self noteFlags:WAChangeFlagPresence chatJID:chatJID messageID:nil];

    if ([presenceText isEqualToString:@"typing..."] ||
        [presenceText isEqualToString:@"recording audio..."]) {
        NSString *jidCopy = [chatJID copy];
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kWAPresenceExpirySeconds * NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            if (s->_presenceGenByChatJID[jidCopy].unsignedLongLongValue != nextGen) return;
            [s setPresence:nil forChatJID:jidCopy];
        });
    }
}

- (void)reloadFromDatabaseAfterSyncChats:(NSSet<NSString *> *)chatJIDs
                                messages:(NSSet<NSString *> *)msgIDs
                           isHistorySync:(BOOL)isHistorySync {
    if (!_database) return;
    if (!chatJIDs.count && !msgIDs.count) return;

    // Live incoming messages for the open, visible active chat should stay read immediately.
    if (!isHistorySync && msgIDs.count > 0 && _activeChatVisible && _activeChatJID.length &&
        [chatJIDs containsObject:_activeChatJID]) {
        [_database markChatRead:_activeChatJID];
    }

    // Refresh bounded top-N chats directly from SQLite (never accumulate unbounded chats in RAM).
    [self reloadTopChatsFromDatabaseWithLimit:kWAMaxCachedChats];

    // Refresh or invalidate cached archived chats if any touched chat lives there.
    if (_archivedLoaded && chatJIDs.count) {
        _archivedLoaded = NO;
        [_archivedChatsByJID removeAllObjects];
    }

    // Reload only the bounded cached message lists (at most 3 chats) affected by this batch.
    if (msgIDs.count > 0 && chatJIDs.count > 0 && _messagesByChatJID.count > 0) {
        NSArray<NSString *> *cachedChatJIDs = [_messagesByChatJID.allKeys copy];
        for (NSString *jid in cachedChatJIDs) {
            if (![chatJIDs containsObject:jid]) continue;
            NSMutableArray<WAMessage *> *existing = _messagesByChatJID[jid];
            NSUInteger targetLimit = MIN(kWAMaxJumpMessages, MAX(existing.count + 10, kWAMessagePageSize));
            NSArray<WAMessage *> *reloaded = [_database loadMessagesForChat:jid limit:targetLimit];
            _messagesByChatJID[jid] = [reloaded mutableCopy];
            if (reloaded.count < targetLimit) {
                [_exhaustedHistoryChatJIDs addObject:jid];
            } else {
                [_exhaustedHistoryChatJIDs removeObject:jid];
            }
        }
    }

    WAChangeFlags flags = WAChangeFlagNone;
    if (chatJIDs.count > 0) flags |= WAChangeFlagChats;
    if (msgIDs.count > 0) flags |= WAChangeFlagMessages;
    flags |= (isHistorySync ? WAChangeFlagHistorySync : WAChangeFlagLiveMessage);
    [self noteFlags:flags chatJIDs:chatJIDs messageIDs:msgIDs];
}

- (void)clearAllDataForLogout {
    [_database clearAllData];
    [_kvCache removeAllObjects];
    [_chatsByJID removeAllObjects];
    [_sortedChats removeAllObjects];
    [_archivedChatsByJID removeAllObjects];
    _archivedLoaded = NO;
    _activeChatJID = nil;
    [_messagesByChatJID removeAllObjects];
    [_messageCacheLRU removeAllObjects];
    [_exhaustedHistoryChatJIDs removeAllObjects];
    [_presenceByChatJID removeAllObjects];
    [_presenceGenByChatJID removeAllObjects];
    _contacts = @[];
    [_callRecords removeAllObjects];
    [_statusUpdates removeAllObjects];
    [_stickers removeAllObjects];
    _selfJID = nil;
    _pushName = nil;
    _qrCode = nil;
    _pairCode = nil;
    _connectionState = WAConnectionLoggedOut;
    _statusMessage = @"Logged out";
    [self noteFlags:(WAChangeFlagChats | WAChangeFlagMessages | WAChangeFlagConnection |
                     WAChangeFlagActiveChat | WAChangeFlagPresence | WAChangeFlagExtras)
            chatJID:nil
          messageID:nil];
}

@end
