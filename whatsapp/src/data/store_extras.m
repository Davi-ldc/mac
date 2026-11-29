// Queries and mutations for favorites, starring, pinning, message edits, media, communities, calls, statuses, and contacts.
#import "data/store_internal.h"

@implementation WAStore (Extras)

#pragma mark - Queries

- (NSArray<WAMessage *> *)loadStarredMessagesLimit:(NSUInteger)limit {
    if (_database) {
        return [_database loadStarredMessagesLimit:limit];
    }
    NSMutableArray<WAMessage *> *found = [NSMutableArray new];
    for (NSArray<WAMessage *> *list in _messagesByChatJID.allValues) {
        for (WAMessage *m in list) {
            if (m.starred) [found addObject:m];
        }
    }
    [found sortUsingComparator:^NSComparisonResult(WAMessage *a, WAMessage *b) {
        return WACompareMessagesAsc(b, a);
    }];
    if (limit > 0 && found.count > limit) {
        return [found subarrayWithRange:NSMakeRange(0, limit)];
    }
    return found;
}

- (NSArray<WAMessage *> *)loadStarredMessagesForChat:(NSString *)chatJID limit:(NSUInteger)limit {
    if (!chatJID.length) return @[];
    if (_database) {
        return [_database loadStarredMessagesForChat:chatJID limit:limit];
    }
    NSMutableArray<WAMessage *> *found = [NSMutableArray new];
    for (WAMessage *m in _messagesByChatJID[chatJID]) {
        if (m.starred) [found addObject:m];
    }
    [found sortUsingComparator:^NSComparisonResult(WAMessage *a, WAMessage *b) {
        return WACompareMessagesAsc(b, a);
    }];
    if (limit > 0 && found.count > limit) {
        return [found subarrayWithRange:NSMakeRange(0, limit)];
    }
    return found;
}

- (NSArray<WAMessage *> *)loadMediaMessagesForChat:(NSString *)chatJID limit:(NSUInteger)limit {
    if (_database) {
        return [_database loadMediaMessagesForChat:chatJID limit:limit];
    }
    NSMutableArray<WAMessage *> *found = [NSMutableArray new];
    NSArray<NSArray<WAMessage *> *> *sources = chatJID.length
        ? (_messagesByChatJID[chatJID] ? @[ _messagesByChatJID[chatJID] ] : @[])
        : _messagesByChatJID.allValues;
    for (NSArray<WAMessage *> *list in sources) {
        for (WAMessage *m in list) {
            if (m.kind == WAMessageKindImage || m.kind == WAMessageKindVideo ||
                m.kind == WAMessageKindAudio || m.kind == WAMessageKindPTT ||
                m.kind == WAMessageKindDocument) {
                [found addObject:m];
            }
        }
    }
    [found sortUsingComparator:^NSComparisonResult(WAMessage *a, WAMessage *b) {
        return WACompareMessagesAsc(b, a);
    }];
    if (limit > 0 && found.count > limit) {
        return [found subarrayWithRange:NSMakeRange(0, limit)];
    }
    return found;
}

- (NSArray<WAChat *> *)loadCommunityGroups {
    if (_database) {
        return [self overlayPresenceOnChats:[_database loadCommunityGroups]];
    }
    NSMutableArray<WAChat *> *groups = [NSMutableArray new];
    for (WAChat *c in _sortedChats) {
        if (c.isCommunity || c.linkedParentJID.length) [groups addObject:c];
    }
    return groups;
}

- (NSArray<WASearchHit *> *)searchMessagesInChat:(NSString *)chatJID
                                           query:(NSString *)query
                                           limit:(NSUInteger)limit {
    if (!_database || !chatJID.length || !query.length) return @[];
    return [_database searchMessagesInChat:chatJID query:query limit:limit];
}

- (NSString *)avatarPathForJID:(NSString *)jid {
    if (!jid.length) return nil;
    WAChat *cached = _chatsByJID[jid] ?: _archivedChatsByJID[jid];
    if (cached.avatarPath.length) return cached.avatarPath;
    if (_database) {
        return [_database resolveContactAvatarPathForJID:jid];
    }
    return nil;
}

#pragma mark - Mutations

- (void)setChat:(NSString *)chatJID favorite:(BOOL)favorite {
    if (!chatJID.length) return;
    [_database setChat:chatJID favorite:favorite];
    WAChat *chat = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    if (chat) {
        WAChat *updated = [chat chatByUpdatingFavorite:favorite];
        [self storeChatInMemory:updated];
        if (!updated.archived) {
            [self replaceChatInSortedList:updated];
        }
    }
    [self noteFlags:WAChangeFlagChats chatJID:chatJID messageID:nil];
}

- (void)setMessageStarred:(BOOL)starred forChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    [_database setMessageStarred:starred forChat:chatJID msgID:msgID];
    NSMutableArray<WAMessage *> *list = _messagesByChatJID[chatJID];
    if (list) {
        for (NSUInteger i = 0; i < list.count; i++) {
            if ([list[i].msgID isEqualToString:msgID]) {
                list[i] = [list[i] messageByUpdatingStarred:starred];
                break;
            }
        }
    }
    [self noteFlags:WAChangeFlagMessages chatJID:chatJID messageID:msgID];
}

- (void)setMessagePinned:(BOOL)pinned forChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length) return;
    [_database setMessagePinned:pinned forChat:chatJID msgID:msgID];
    NSMutableArray<WAMessage *> *list = _messagesByChatJID[chatJID];
    if (list) {
        for (NSUInteger i = 0; i < list.count; i++) {
            if ([list[i].msgID isEqualToString:msgID]) {
                list[i] = [list[i] messageByUpdatingPinnedInChat:pinned];
                break;
            }
        }
    }
    [self noteFlags:WAChangeFlagMessages chatJID:chatJID messageID:msgID];
}

- (void)applyEditText:(NSString *)newText forChat:(NSString *)chatJID msgID:(NSString *)msgID {
    if (!chatJID.length || !msgID.length || !newText) return;
    [_database editMessageText:newText forChat:chatJID msgID:msgID];

    NSMutableArray<WAMessage *> *list = _messagesByChatJID[chatJID];
    if (list) {
        for (NSUInteger i = 0; i < list.count; i++) {
            if ([list[i].msgID isEqualToString:msgID]) {
                list[i] = [list[i] messageByEditingText:newText];
                break;
            }
        }
    }

    WAChangeFlags flags = WAChangeFlagMessages;
    WAChat *chat = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    if (chat && [chat.lastMessageID isEqualToString:msgID]) {
        WAChat *updated = [chat chatByUpdatingLastMessagePreview:newText
                                                            kind:chat.lastMessageKind
                                                        forMsgID:msgID];
        [self storeChatInMemory:updated];
        if (!updated.archived) {
            [self replaceChatInSortedList:updated];
        }
        flags |= WAChangeFlagChats;
    }
    [self noteFlags:flags chatJID:chatJID messageID:msgID];
}

- (void)upsertCallRecord:(WACallRecord *)record {
    if (!record.callID.length || !record.callerJID.length) return;
    [_database upsertCallRecord:record];

    NSUInteger existingIdx = NSNotFound;
    for (NSUInteger i = 0; i < _callRecords.count; i++) {
        if ([_callRecords[i].callID isEqualToString:record.callID]) {
            existingIdx = i;
            break;
        }
    }
    if (existingIdx != NSNotFound) {
        _callRecords[existingIdx] = record;
    } else {
        [_callRecords addObject:record];
    }
    [_callRecords sortUsingComparator:^NSComparisonResult(WACallRecord *a, WACallRecord *b) {
        if (a.timestampMs != b.timestampMs) {
            return a.timestampMs > b.timestampMs ? NSOrderedAscending : NSOrderedDescending;
        }
        return [b.callID compare:a.callID];
    }];
    if (_callRecords.count > 200) {
        [_callRecords removeObjectsInRange:NSMakeRange(200, _callRecords.count - 200)];
    }
    [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
}

- (void)upsertStatusUpdate:(WAStatusUpdate *)update {
    if (!update.statusID.length || !update.senderJID.length) return;
    [_database upsertStatusUpdate:update];

    NSUInteger existingIdx = NSNotFound;
    for (NSUInteger i = 0; i < _statusUpdates.count; i++) {
        if ([_statusUpdates[i].statusID isEqualToString:update.statusID]) {
            existingIdx = i;
            break;
        }
    }
    if (existingIdx != NSNotFound) {
        WAStatusUpdate *existing = _statusUpdates[existingIdx];
        BOOL mergedViewed = existing.viewed || update.viewed;
        WAStatusUpdate *merged = mergedViewed ? [update statusByMarkingViewed:YES] : update;
        _statusUpdates[existingIdx] = merged;
    } else {
        [_statusUpdates addObject:update];
    }
    [_statusUpdates sortUsingComparator:^NSComparisonResult(WAStatusUpdate *a, WAStatusUpdate *b) {
        if (a.timestampMs != b.timestampMs) {
            return a.timestampMs > b.timestampMs ? NSOrderedAscending : NSOrderedDescending;
        }
        return [b.statusID compare:a.statusID];
    }];
    if (_statusUpdates.count > 200) {
        [_statusUpdates removeObjectsInRange:NSMakeRange(200, _statusUpdates.count - 200)];
    }
    [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
}

- (void)markStatusViewed:(NSString *)statusID {
    if (!statusID.length) return;
    [_database markStatusViewed:statusID];
    for (NSUInteger i = 0; i < _statusUpdates.count; i++) {
        if ([_statusUpdates[i].statusID isEqualToString:statusID]) {
            _statusUpdates[i] = [_statusUpdates[i] statusByMarkingViewed:YES];
            break;
        }
    }
    [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
}

- (void)setContacts:(NSArray<WAContactItem *> *)contacts {
    _contacts = contacts ? [contacts copy] : @[];
    [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
}

#pragma mark - Stickers

static BOOL WAStickerMatchesIdentifier(WAStickerItem *item, NSString *ident) {
    if (!item || !ident.length) return NO;
    return [item.stickerID isEqualToString:ident] ||
           (item.fileSha256B64.length && [item.fileSha256B64 isEqualToString:ident]) ||
           (item.fileEncSha256B64.length && [item.fileEncSha256B64 isEqualToString:ident]);
}

static BOOL WAStickersShareIdentity(WAStickerItem *a, WAStickerItem *b) {
    if (!a || !b) return NO;
    if (WAStickerMatchesIdentifier(a, b.stickerID)) return YES;
    if (b.fileSha256B64.length && WAStickerMatchesIdentifier(a, b.fileSha256B64)) return YES;
    if (b.fileEncSha256B64.length && WAStickerMatchesIdentifier(a, b.fileEncSha256B64)) return YES;
    return NO;
}

static void WASortAndCapStickers(NSMutableArray<WAStickerItem *> *stickers) {
    [stickers sortUsingComparator:^NSComparisonResult(WAStickerItem *a, WAStickerItem *b) {
        if (a.favorite != b.favorite) return a.favorite ? NSOrderedAscending : NSOrderedDescending;
        if (a.lastUsedMs != b.lastUsedMs) {
            return a.lastUsedMs > b.lastUsedMs ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a.stickerID compare:b.stickerID];
    }];
    if (stickers.count > 500) {
        [stickers removeObjectsInRange:NSMakeRange(500, stickers.count - 500)];
    }
}

- (void)upsertStickers:(NSArray<WAStickerItem *> *)stickers {
    if (!stickers.count) return;
    [_database upsertStickers:stickers];
    if (_database) {
        [self reloadStickersFromDatabase];
        return;
    }
    for (WAStickerItem *item in stickers) {
        if (!item.stickerID.length) continue;
        NSUInteger idx = NSNotFound;
        for (NSUInteger i = 0; i < _stickers.count; i++) {
            if (WAStickersShareIdentity(_stickers[i], item)) {
                idx = i;
                break;
            }
        }
        if (idx != NSNotFound) {
            WAStickerItem *old = _stickers[idx];
            WAStickerItem *merged = [[WAStickerItem alloc]
                initWithStickerID:old.stickerID.length ? old.stickerID : item.stickerID
                       directPath:item.directPath.length ? item.directPath : old.directPath
                      mediaKeyB64:item.mediaKeyB64.length ? item.mediaKeyB64 : old.mediaKeyB64
                 fileEncSha256B64:item.fileEncSha256B64.length ? item.fileEncSha256B64 : old.fileEncSha256B64
                    fileSha256B64:item.fileSha256B64.length ? item.fileSha256B64 : old.fileSha256B64
                       fileLength:item.fileLength > 0 ? item.fileLength : old.fileLength
                         mimeType:item.mimeType.length ? item.mimeType : old.mimeType
                            width:item.width > 0 ? item.width : old.width
                           height:item.height > 0 ? item.height : old.height
                       isAnimated:(old.isAnimated || item.isAnimated)
                         favorite:item.favorite
                        localPath:item.localPath.length ? item.localPath : old.localPath
                       lastUsedMs:MAX(old.lastUsedMs, item.lastUsedMs)];
            _stickers[idx] = merged;
        } else {
            [_stickers addObject:item];
        }
    }
    WASortAndCapStickers(_stickers);
    [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
}

- (void)setStickerFavorite:(BOOL)favorite forStickerID:(NSString *)stickerID {
    if (!stickerID.length) return;
    [_database setStickerFavorite:favorite forStickerID:stickerID];
    for (NSUInteger i = 0; i < _stickers.count; i++) {
        if (WAStickerMatchesIdentifier(_stickers[i], stickerID)) {
            _stickers[i] = [_stickers[i] stickerByUpdatingFavorite:favorite];
            break;
        }
    }
    WASortAndCapStickers(_stickers);
    [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
}

- (void)setStickerLocalPath:(NSString *)localPath forStickerID:(NSString *)stickerID {
    if (!stickerID.length) return;
    [_database setStickerLocalPath:localPath forStickerID:stickerID];
    for (NSUInteger i = 0; i < _stickers.count; i++) {
        if (WAStickerMatchesIdentifier(_stickers[i], stickerID)) {
            _stickers[i] = [_stickers[i] stickerByUpdatingLocalPath:localPath];
            break;
        }
    }
    [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
}

- (void)touchStickerUsed:(NSString *)stickerID timestampMs:(int64_t)timestampMs {
    if (!stickerID.length || timestampMs <= 0) return;
    [_database touchStickerUsed:stickerID timestampMs:timestampMs];
    for (NSUInteger i = 0; i < _stickers.count; i++) {
        if (WAStickerMatchesIdentifier(_stickers[i], stickerID)) {
            if (timestampMs > _stickers[i].lastUsedMs) {
                _stickers[i] = [_stickers[i] stickerByUpdatingLastUsedMs:timestampMs];
            }
            break;
        }
    }
    WASortAndCapStickers(_stickers);
    [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
}

- (void)removeStickersWithIDs:(NSArray<NSString *> *)stickerIDs {
    if (!stickerIDs.count) return;
    [_database deleteStickersWithIDs:stickerIDs];
    NSSet<NSString *> *idSet = [NSSet setWithArray:stickerIDs];
    NSMutableIndexSet *toRemove = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < _stickers.count; i++) {
        WAStickerItem *st = _stickers[i];
        if ([idSet containsObject:st.stickerID] ||
            (st.fileSha256B64.length && [idSet containsObject:st.fileSha256B64]) ||
            (st.fileEncSha256B64.length && [idSet containsObject:st.fileEncSha256B64])) {
            [toRemove addIndex:i];
        }
    }
    if (toRemove.count) {
        [_stickers removeObjectsAtIndexes:toRemove];
        [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
    }
}

- (void)reloadStickersFromDatabase {
    if (!_database) return;
    NSArray<WAStickerItem *> *loaded = [_database loadStickersLimit:500];
    [_stickers setArray:loaded];
    [self noteFlags:WAChangeFlagExtras chatJID:nil messageID:nil];
}

- (BOOL)isStickerFavoritedWithID:(NSString *)stickerID {
    if (!stickerID.length) return NO;
    for (WAStickerItem *item in _stickers) {
        if (WAStickerMatchesIdentifier(item, stickerID)) {
            return item.favorite;
        }
    }
    return NO;
}

@end
