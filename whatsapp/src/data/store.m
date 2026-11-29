// Main-thread observable domain store with bounded chat/message LRU caches and coalesced notifications.
#import "data/store_internal.h"

@implementation WAChange

- (BOOL)isEmpty {
    return _flags == WAChangeFlagNone && _chatJIDs.count == 0 && _messageIDs.count == 0;
}

- (BOOL)chatsChanged { return (_flags & WAChangeFlagChats) != 0; }
- (BOOL)connectionChanged { return (_flags & WAChangeFlagConnection) != 0; }
- (BOOL)activeChatChanged { return (_flags & WAChangeFlagActiveChat) != 0; }
- (BOOL)presenceChanged { return (_flags & WAChangeFlagPresence) != 0; }
- (BOOL)messagesChanged { return (_flags & WAChangeFlagMessages) != 0; }
- (BOOL)extrasChanged { return (_flags & WAChangeFlagExtras) != 0; }
- (BOOL)fromHistorySync {
    return ((_flags & WAChangeFlagHistorySync) != 0) && ((_flags & WAChangeFlagLiveMessage) == 0);
}
- (NSSet<NSString *> *)changedChatJIDs { return _chatJIDs; }
- (NSSet<NSString *> *)changedMessageIDs { return _messageIDs; }

- (void)addFlags:(WAChangeFlags)flags {
    _flags |= flags;
}

- (void)addChatJID:(NSString *)chatJID {
    if (!chatJID.length) return;
    if (!_chatJIDs) _chatJIDs = [NSMutableSet new];
    [_chatJIDs addObject:chatJID];
}

- (void)addChatJIDs:(NSSet<NSString *> *)chatJIDs {
    if (!chatJIDs.count) return;
    if (!_chatJIDs) _chatJIDs = [NSMutableSet setWithCapacity:chatJIDs.count];
    [_chatJIDs unionSet:chatJIDs];
}

- (void)addMessageID:(NSString *)msgID {
    if (!msgID.length) return;
    if (!_messageIDs) _messageIDs = [NSMutableSet new];
    [_messageIDs addObject:msgID];
}

- (void)addMessageIDs:(NSSet<NSString *> *)msgIDs {
    if (!msgIDs.count) return;
    if (!_messageIDs) _messageIDs = [NSMutableSet setWithCapacity:msgIDs.count];
    [_messageIDs unionSet:msgIDs];
}

@end

@interface WAWeakStoreObserver : NSObject {
  @public
    __weak id<WAChangeObserver> _observer;
}
@end
@implementation WAWeakStoreObserver
@end

static os_unfair_lock gPendingLock = OS_UNFAIR_LOCK_INIT;
static NSHashTable<WAStore *> *gPendingStores = nil;
static BOOL gFlushScheduled = NO;

void WAFlushStoreChanges(void) {
    for (int round = 0; round < 8; round++) {
        NSArray<WAStore *> *batch = nil;
        os_unfair_lock_lock(&gPendingLock);
        if (gPendingStores.count > 0) {
            batch = gPendingStores.allObjects;
            [gPendingStores removeAllObjects];
        }
        gFlushScheduled = NO;
        os_unfair_lock_unlock(&gPendingLock);

        if (!batch.count) break;
        for (WAStore *store in batch) {
            [store deliverPendingChanges];
        }
    }
}

static void WAScheduleStoreFlush(WAStore *store) {
    BOOL shouldSchedule = NO;
    os_unfair_lock_lock(&gPendingLock);
    if (!gPendingStores) {
        gPendingStores = [NSHashTable weakObjectsHashTable];
    }
    [gPendingStores addObject:store];
    if (!gFlushScheduled) {
        gFlushScheduled = YES;
        shouldSchedule = YES;
    }
    os_unfair_lock_unlock(&gPendingLock);

    if (shouldSchedule) {
        dispatch_async(dispatch_get_main_queue(), ^{
            WAFlushStoreChanges();
        });
    }
}

static NSComparisonResult WACompareChats(WAChat *a, WAChat *b) {
    if (a.pinned != b.pinned) return a.pinned ? NSOrderedAscending : NSOrderedDescending;
    if (a.lastMessageTimestampMs != b.lastMessageTimestampMs) {
        return a.lastMessageTimestampMs > b.lastMessageTimestampMs ? NSOrderedAscending : NSOrderedDescending;
    }
    return [a.jid compare:b.jid];
}

NSComparisonResult WACompareMessagesAsc(WAMessage *a, WAMessage *b) {
    if (a.timestampMs != b.timestampMs) {
        return a.timestampMs < b.timestampMs ? NSOrderedAscending : NSOrderedDescending;
    }
    return [a.msgID compare:b.msgID];
}

@implementation WAStore

- (instancetype)init {
    return [self initWithDatabase:nil];
}

- (instancetype)initWithDatabase:(WADatabase *)database {
    if (!(self = [super init])) return nil;
    _database = database;
    _observers = [NSMutableArray new];
    _pendingChangeLock = OS_UNFAIR_LOCK_INIT;
    _kvCache = [NSMutableDictionary dictionaryWithCapacity:8];
    _chatsByJID = [NSMutableDictionary dictionaryWithCapacity:kWABootChatLimit];
    _sortedChats = [NSMutableArray arrayWithCapacity:kWABootChatLimit];
    _archivedChatsByJID = [NSMutableDictionary new];
    _messagesByChatJID = [NSMutableDictionary dictionaryWithCapacity:kWAMaxCachedMessageChats];
    _messageCacheLRU = [NSMutableArray arrayWithCapacity:kWAMaxCachedMessageChats];
    _exhaustedHistoryChatJIDs = [NSMutableSet new];
    _presenceByChatJID = [NSMutableDictionary new];
    _presenceGenByChatJID = [NSMutableDictionary new];
    _contacts = @[];
    _callRecords = [NSMutableArray new];
    _statusUpdates = [NSMutableArray new];
    _stickers = [NSMutableArray new];
    _connectionState = WAConnectionDisconnected;
    _activeChatVisible = YES;

    if (_database) {
        // Fast startup preload: top 50 chats + single-pass allKV + last 40 messages of last active chat.
        NSDictionary<NSString *, NSString *> *allKV = [_database allKV];
        if (allKV.count) {
            [_kvCache addEntriesFromDictionary:allKV];
        }
        _selfJID = [_kvCache[@"self_jid"] copy];
        _pushName = [_kvCache[@"push_name"] copy];
        NSString *lastActive = _kvCache[@"last_active_chat_jid"];
        if (lastActive.length) {
            _activeChatJID = [lastActive copy];
        }

        [self reloadTopChatsFromDatabaseWithLimit:kWABootChatLimit];
        if (_activeChatJID.length) {
            [self loadInitialMessagesForChatLocked:_activeChatJID];
        }
        NSArray<WACallRecord *> *savedCalls = [_database loadCallRecordsLimit:100];
        if (savedCalls.count) {
            [_callRecords addObjectsFromArray:savedCalls];
        }
        NSArray<WAStatusUpdate *> *savedStatuses = [_database loadStatusUpdatesLimit:100];
        if (savedStatuses.count) {
            [_statusUpdates addObjectsFromArray:savedStatuses];
        }
        NSArray<WAStickerItem *> *savedStickers = [_database loadStickersLimit:500];
        if (savedStickers.count) {
            [_stickers addObjectsFromArray:savedStickers];
        }
    }
    return self;
}

#pragma mark - Observers & Coalescing

- (void)addObserver:(id<WAChangeObserver>)observer {
    if (!observer) return;
    for (WAWeakStoreObserver *w in _observers) {
        if (w->_observer == observer) return;
    }
    WAWeakStoreObserver *w = [WAWeakStoreObserver new];
    w->_observer = observer;
    [_observers addObject:w];
}

- (void)removeObserver:(id<WAChangeObserver>)observer {
    if (!observer) return;
    NSMutableIndexSet *toRemove = [NSMutableIndexSet new];
    for (NSUInteger i = 0; i < _observers.count; i++) {
        id<WAChangeObserver> obs = _observers[i]->_observer;
        if (!obs || obs == observer) [toRemove addIndex:i];
    }
    [_observers removeObjectsAtIndexes:toRemove];
}

- (void)noteFlags:(WAChangeFlags)flags chatJID:(NSString * _Nullable)chatJID messageID:(NSString * _Nullable)msgID {
    if (_observers.count == 0) return;
    os_unfair_lock_lock(&_pendingChangeLock);
    if (!_pending) _pending = [WAChange new];
    [_pending addFlags:flags];
    [_pending addChatJID:chatJID];
    [_pending addMessageID:msgID];
    os_unfair_lock_unlock(&_pendingChangeLock);
    WAScheduleStoreFlush(self);
}

- (void)noteFlags:(WAChangeFlags)flags
         chatJIDs:(NSSet<NSString *> * _Nullable)chatJIDs
       messageIDs:(NSSet<NSString *> * _Nullable)msgIDs {
    if (_observers.count == 0) return;
    os_unfair_lock_lock(&_pendingChangeLock);
    if (!_pending) _pending = [WAChange new];
    [_pending addFlags:flags];
    [_pending addChatJIDs:chatJIDs];
    [_pending addMessageIDs:msgIDs];
    os_unfair_lock_unlock(&_pendingChangeLock);
    WAScheduleStoreFlush(self);
}

- (void)deliverPendingChanges {
    os_unfair_lock_lock(&_pendingChangeLock);
    WAChange *change = _pending;
    _pending = nil;
    os_unfair_lock_unlock(&_pendingChangeLock);

    if (!change || change.isEmpty) return;

    NSMutableIndexSet *dead = [NSMutableIndexSet new];
    for (NSUInteger i = 0; i < _observers.count; i++) {
        if (!_observers[i]->_observer) [dead addIndex:i];
    }
    if (dead.count) [_observers removeObjectsAtIndexes:dead];

    NSArray<WAWeakStoreObserver *> *snapshot = [_observers copy];
    for (WAWeakStoreObserver *w in snapshot) {
        id<WAChangeObserver> obs = w->_observer;
        if (obs) [obs storeChanged:change];
    }
}

#pragma mark - Cached KV Access

- (NSString *)kvForKey:(NSString *)key {
    if (!key.length) return nil;
    return _kvCache[key];
}

- (void)setKV:(NSString *)value forKey:(NSString *)key {
    if (!key.length) return;
    if (value) {
        _kvCache[key] = [value copy];
    } else {
        [_kvCache removeObjectForKey:key];
    }
    [_database setKV:value forKey:key];
}

#pragma mark - Accessors

- (NSArray<WAChat *> *)chats {
    return [_sortedChats copy];
}

- (WAChat *)activeChat {
    return _activeChatJID.length ? [self chatWithJID:_activeChatJID] : nil;
}

- (NSArray<WAMessage *> *)activeMessages {
    if (!_activeChatJID.length) return @[];
    NSMutableArray<WAMessage *> *msgs = _messagesByChatJID[_activeChatJID];
    return msgs ? [msgs copy] : @[];
}

- (BOOL)hasMoreOlderMessagesForActiveChat {
    if (!_activeChatJID.length) return NO;
    return ![_exhaustedHistoryChatJIDs containsObject:_activeChatJID];
}

- (NSInteger)totalUnreadCount {
    if (_database) {
        return [_database totalUnreadCount];
    }
    NSInteger total = 0;
    for (WAChat *c in _sortedChats) {
        if (!c.muted && !c.archived) total += c.unreadCount;
    }
    return total;
}

- (NSInteger)archivedChatCount {
    if (_database) {
        return [_database archivedChatCount];
    }
    return (NSInteger)_archivedChatsByJID.count;
}

- (NSInteger)archivedUnreadChatCount {
    if (_database) {
        return [_database archivedUnreadChatCount];
    }
    NSInteger count = 0;
    for (WAChat *c in _archivedChatsByJID.allValues) {
        if (c.unreadCount > 0) count++;
    }
    return count;
}

- (NSInteger)unreadChatCount {
    if (_database) {
        return [_database unreadChatCount];
    }
    NSInteger count = 0;
    for (WAChat *c in _sortedChats) {
        if (!c.archived && c.unreadCount > 0) count++;
    }
    return count;
}

- (NSArray<WAContactItem *> *)contacts {
    return [_contacts copy];
}

- (NSArray<WACallRecord *> *)callRecords {
    return [_callRecords copy];
}

- (NSArray<WAStatusUpdate *> *)statusUpdates {
    return [_statusUpdates copy];
}

- (NSArray<WAStickerItem *> *)stickers {
    return [_stickers copy];
}

- (NSDictionary<NSString *, NSString *> *)presenceByChatJID {
    return [_presenceByChatJID copy];
}

- (WAChat *)chatWithJID:(NSString *)chatJID {
    if (!chatJID.length) return nil;
    WAChat *c = _chatsByJID[chatJID] ?: _archivedChatsByJID[chatJID];
    if (!c && _database) {
        c = [_database chatWithJID:chatJID];
        if (c) {
            NSString *presence = _presenceByChatJID[chatJID];
            if (presence.length && !c.presenceText.length) {
                c = [c chatByUpdatingPresenceText:presence];
            }
        }
    }
    return c;
}

- (NSArray<WAMessage *> *)messagesForChatJID:(NSString *)chatJID {
    if (!chatJID.length) return @[];
    NSMutableArray<WAMessage *> *msgs = _messagesByChatJID[chatJID];
    if (msgs) return [msgs copy];
    if (_database) {
        return [_database loadMessagesForChat:chatJID limit:kWAMessagePageSize];
    }
    return @[];
}

#pragma mark - Bounded Chat & Message Cache Helpers

- (void)touchLRUForChat:(NSString *)chatJID {
    if (!chatJID.length) return;
    [_messageCacheLRU removeObject:chatJID];
    [_messageCacheLRU addObject:chatJID];
    while (_messageCacheLRU.count > kWAMaxCachedMessageChats) {
        NSString *victim = nil;
        for (NSString *candidate in _messageCacheLRU) {
            if (![_activeChatJID isEqualToString:candidate]) {
                victim = candidate;
                break;
            }
        }
        if (!victim) break;
        [_messageCacheLRU removeObject:victim];
        [_messagesByChatJID removeObjectForKey:victim];
        [_exhaustedHistoryChatJIDs removeObject:victim];
    }
}

- (void)loadInitialMessagesForChatLocked:(NSString *)chatJID {
    if (!chatJID.length) return;
    if (_messagesByChatJID[chatJID]) {
        [self touchLRUForChat:chatJID];
        return;
    }
    NSArray<WAMessage *> *loaded = _database
        ? [_database loadMessagesForChat:chatJID limit:kWAMessagePageSize]
        : @[];
    _messagesByChatJID[chatJID] = [loaded mutableCopy];
    if (loaded.count < kWAMessagePageSize) {
        [_exhaustedHistoryChatJIDs addObject:chatJID];
    } else {
        [_exhaustedHistoryChatJIDs removeObject:chatJID];
    }
    [self touchLRUForChat:chatJID];
}

- (void)trimChatsToLimit:(NSUInteger)limit keepActive:(BOOL)keepActive {
    if (_sortedChats.count <= limit) return;
    // Evict lowest-ranked non-active chats from the tail so RAM stays strictly bounded.
    for (NSInteger i = (NSInteger)_sortedChats.count - 1; i >= 0 && _sortedChats.count > limit; i--) {
        WAChat *candidate = _sortedChats[(NSUInteger)i];
        if (keepActive && _activeChatJID.length && [candidate.jid isEqualToString:_activeChatJID]) {
            continue;
        }
        [_chatsByJID removeObjectForKey:candidate.jid];
        [_sortedChats removeObjectAtIndex:(NSUInteger)i];
    }
}

- (void)rebuildSortedChats {
    [_sortedChats removeAllObjects];
    [_sortedChats addObjectsFromArray:_chatsByJID.allValues];
    [_sortedChats sortUsingComparator:^NSComparisonResult(WAChat *a, WAChat *b) {
        return WACompareChats(a, b);
    }];
    [self trimChatsToLimit:kWAMaxCachedChats keepActive:YES];
}

- (void)replaceChatInSortedList:(WAChat * _Nullable)updated {
    if (!updated.jid.length) return;
    for (NSUInteger i = 0; i < _sortedChats.count; i++) {
        if ([_sortedChats[i].jid isEqualToString:updated.jid]) {
            _sortedChats[i] = updated;
            return;
        }
    }
}

- (void)storeChatInMemory:(WAChat *)chat {
    NSString *presence = _presenceByChatJID[chat.jid];
    if (presence.length && !chat.presenceText.length) {
        chat = [chat chatByUpdatingPresenceText:presence];
    }
    if (chat.archived) {
        [_chatsByJID removeObjectForKey:chat.jid];
        _archivedChatsByJID[chat.jid] = chat;
    } else {
        [_archivedChatsByJID removeObjectForKey:chat.jid];
        _chatsByJID[chat.jid] = chat;
    }
}

- (NSArray<WAChat *> *)overlayPresenceOnChats:(NSArray<WAChat *> *)chats {
    if (!_presenceByChatJID.count || !chats.count) return chats;
    NSMutableArray<WAChat *> *out = [NSMutableArray arrayWithCapacity:chats.count];
    for (WAChat *c in chats) {
        NSString *p = _presenceByChatJID[c.jid];
        [out addObject:(p.length && !c.presenceText.length) ? [c chatByUpdatingPresenceText:p] : c];
    }
    return out;
}

- (void)reloadTopChatsFromDatabaseWithLimit:(NSUInteger)limit {
    if (!_database) return;
    NSArray<WAChat *> *top = [_database loadTopChatsLimit:limit includeArchived:NO];
    [_chatsByJID removeAllObjects];
    [_sortedChats removeAllObjects];
    for (WAChat *c in top) {
        NSString *presence = _presenceByChatJID[c.jid];
        WAChat *withPresence = (presence.length && !c.presenceText.length)
            ? [c chatByUpdatingPresenceText:presence]
            : c;
        _chatsByJID[withPresence.jid] = withPresence;
        [_sortedChats addObject:withPresence];
    }
    if (_activeChatJID.length && !_chatsByJID[_activeChatJID]) {
        WAChat *active = [_database chatWithJID:_activeChatJID];
        if (active) {
            NSString *presence = _presenceByChatJID[active.jid];
            if (presence.length && !active.presenceText.length) {
                active = [active chatByUpdatingPresenceText:presence];
            }
            if (active.archived) {
                _archivedChatsByJID[active.jid] = active;
            } else {
                _chatsByJID[active.jid] = active;
                [_sortedChats addObject:active];
                [_sortedChats sortUsingComparator:^NSComparisonResult(WAChat *a, WAChat *b) {
                    return WACompareChats(a, b);
                }];
                [self trimChatsToLimit:limit keepActive:YES];
            }
        }
    }
}

#pragma mark - Selection & Pagination

- (void)selectChatWithJID:(NSString *)chatJID {
    if ([_activeChatJID isEqualToString:chatJID] || (!_activeChatJID && !chatJID)) {
        if (_activeChatJID.length && !_messagesByChatJID[_activeChatJID]) {
            [self loadInitialMessagesForChatLocked:_activeChatJID];
            [self noteFlags:WAChangeFlagActiveChat chatJID:_activeChatJID messageID:nil];
        }
        return;
    }
    _activeChatJID = [chatJID copy];
    [self setKV:_activeChatJID forKey:@"last_active_chat_jid"];
    if (_activeChatJID.length) {
        if (!_chatsByJID[_activeChatJID] && !_archivedChatsByJID[_activeChatJID] && _database) {
            WAChat *loaded = [_database chatWithJID:_activeChatJID];
            if (loaded) {
                [self storeChatInMemory:loaded];
                if (!loaded.archived) {
                    [self rebuildSortedChats];
                }
            }
        }
        [self loadInitialMessagesForChatLocked:_activeChatJID];
    }
    [self noteFlags:WAChangeFlagActiveChat chatJID:_activeChatJID messageID:nil];
}

- (NSUInteger)loadOlderMessagesForActiveChat {
    if (!_activeChatJID.length || !_database) return 0;
    if ([_exhaustedHistoryChatJIDs containsObject:_activeChatJID]) return 0;

    NSMutableArray<WAMessage *> *existing = _messagesByChatJID[_activeChatJID];
    if (!existing) {
        [self loadInitialMessagesForChatLocked:_activeChatJID];
        existing = _messagesByChatJID[_activeChatJID];
        return existing.count;
    }

    WAMessage *oldest = existing.firstObject;
    int64_t oldestTs = oldest ? oldest.timestampMs : 0;
    NSString *oldestID = oldest ? oldest.msgID : nil;
    NSArray<WAMessage *> *older = [_database loadOlderMessagesForChat:_activeChatJID
                                                           beforeTsMs:oldestTs
                                                          beforeMsgID:oldestID
                                                                limit:kWAMessagePageSize];
    if (older.count < kWAMessagePageSize) {
        [_exhaustedHistoryChatJIDs addObject:_activeChatJID];
    }
    if (!older.count) return 0;

    NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:existing.count];
    for (WAMessage *m in existing) [seen addObject:m.msgID];

    NSMutableArray<WAMessage *> *toPrepend = [NSMutableArray arrayWithCapacity:older.count];
    for (WAMessage *m in older) {
        if (![seen containsObject:m.msgID]) [toPrepend addObject:m];
    }
    if (!toPrepend.count) return 0;

    NSIndexSet *indexes = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, toPrepend.count)];
    [existing insertObjects:toPrepend atIndexes:indexes];
    [self noteFlags:WAChangeFlagMessages chatJID:_activeChatJID messageID:nil];
    return toPrepend.count;
}

- (BOOL)loadMessagesUntilMessageID:(NSString *)msgID inChat:(NSString *)chatJID {
    if (!msgID.length || !chatJID.length) return NO;

    if (![_activeChatJID isEqualToString:chatJID]) {
        [self selectChatWithJID:chatJID];
    } else if (!_messagesByChatJID[chatJID]) {
        [self loadInitialMessagesForChatLocked:chatJID];
    }

    NSMutableArray<WAMessage *> *cached = _messagesByChatJID[chatJID];
    for (WAMessage *m in cached) {
        if ([m.msgID isEqualToString:msgID]) {
            return YES;
        }
    }

    if (!_database) return NO;
    NSArray<WAMessage *> *loaded = [_database loadMessagesUntilMessageID:msgID
                                                                  inChat:chatJID
                                                           contextBefore:kWAMaxJumpContextBefore];
    if (!loaded.count) return NO;

    NSUInteger targetIdxInLoaded = NSNotFound;
    for (NSUInteger i = 0; i < loaded.count; i++) {
        if ([loaded[i].msgID isEqualToString:msgID]) {
            targetIdxInLoaded = i;
            break;
        }
    }
    if (targetIdxInLoaded == NSNotFound) return NO;

    NSMutableDictionary<NSString *, WAMessage *> *byID =
        [NSMutableDictionary dictionaryWithCapacity:loaded.count + cached.count];
    for (WAMessage *m in loaded) {
        byID[m.msgID] = m;
    }
    for (WAMessage *m in cached) {
        if (!byID[m.msgID]) {
            byID[m.msgID] = m;
        }
    }
    NSMutableArray<WAMessage *> *merged = [[byID allValues] mutableCopy];
    [merged sortUsingComparator:^NSComparisonResult(WAMessage *a, WAMessage *b) {
        return WACompareMessagesAsc(a, b);
    }];
    _messagesByChatJID[chatJID] = merged;

    if (targetIdxInLoaded < kWAMaxJumpContextBefore) {
        [_exhaustedHistoryChatJIDs addObject:chatJID];
    } else {
        [_exhaustedHistoryChatJIDs removeObject:chatJID];
    }
    [self touchLRUForChat:chatJID];
    [self noteFlags:WAChangeFlagMessages chatJID:chatJID messageID:msgID];
    return YES;
}

#pragma mark - Filtering & FTS5 Search

- (NSArray<WAChat *> *)filteredChatsForFilter:(WAChatFilter)filter query:(NSString *)query {
    NSString *q = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];

    if (_database) {
        if (filter == WAChatFilterArchived) {
            if (!q.length) {
                if (!_archivedLoaded) {
                    NSArray<WAChat *> *archived = [_database filteredChatsForFilter:WAChatFilterArchived
                                                                              query:nil
                                                                              limit:kWAMaxCachedChats];
                    [_archivedChatsByJID removeAllObjects];
                    for (WAChat *c in archived) {
                        NSString *presence = _presenceByChatJID[c.jid];
                        _archivedChatsByJID[c.jid] = presence.length ? [c chatByUpdatingPresenceText:presence] : c;
                    }
                    _archivedLoaded = YES;
                }
                return [_archivedChatsByJID.allValues sortedArrayUsingComparator:^NSComparisonResult(WAChat *a, WAChat *b) {
                    return WACompareChats(a, b);
                }];
            }
            NSArray<WAChat *> *found = [_database filteredChatsForFilter:WAChatFilterArchived query:q limit:200];
            return [self overlayPresenceOnChats:found];
        }

        if (q.length > 0 || filter == WAChatFilterUnread || filter == WAChatFilterFavorites ||
            filter == WAChatFilterGroups) {
            NSArray<WAChat *> *found = [_database filteredChatsForFilter:filter query:q limit:200];
            return [self overlayPresenceOnChats:found];
        }
        return [_sortedChats copy];
    }

    // In-memory fallback when running without SQLite.
    NSArray<WAChat *> *source = (filter == WAChatFilterArchived)
        ? [_archivedChatsByJID.allValues sortedArrayUsingComparator:^NSComparisonResult(WAChat *a, WAChat *b) {
              return WACompareChats(a, b);
          }]
        : _sortedChats;

    NSStringCompareOptions opts = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch;
    NSMutableArray<WAChat *> *result = [NSMutableArray arrayWithCapacity:source.count];
    for (WAChat *c in source) {
        if (filter == WAChatFilterUnread && c.unreadCount <= 0) continue;
        if (filter == WAChatFilterFavorites && !c.favorite) continue;
        if (filter == WAChatFilterGroups && !c.isGroup) continue;
        if (q.length) {
            BOOL match = (c.name.length && [c.name rangeOfString:q options:opts].location != NSNotFound) ||
                         (c.phoneNumber.length && [c.phoneNumber rangeOfString:q options:opts].location != NSNotFound) ||
                         ([c.jid rangeOfString:q options:opts].location != NSNotFound) ||
                         (c.lastMessagePreview.length && [c.lastMessagePreview rangeOfString:q options:opts].location != NSNotFound);
            if (!match) continue;
        }
        [result addObject:c];
    }
    return result;
}

- (NSArray<WASearchHit *> *)searchMessagesFTS:(NSString *)query limit:(NSUInteger)limit {
    if (!_database || !query.length) return @[];
    return [_database searchFTS:query limit:limit];
}

#pragma mark - Memory Reclaim

- (void)trimMemoryKeepingActiveChat:(BOOL)keepActive {
    if (keepActive && _activeChatJID.length) {
        NSMutableArray<WAMessage *> *activeList = _messagesByChatJID[_activeChatJID];
        BOOL activeExhausted = [_exhaustedHistoryChatJIDs containsObject:_activeChatJID];
        [_messagesByChatJID removeAllObjects];
        [_messageCacheLRU removeAllObjects];
        [_exhaustedHistoryChatJIDs removeAllObjects];
        if (activeList) {
            if (activeList.count > kWAMessagePageSize) {
                NSRange keepRange = NSMakeRange(activeList.count - kWAMessagePageSize, kWAMessagePageSize);
                activeList = [[activeList subarrayWithRange:keepRange] mutableCopy];
                activeExhausted = NO;
            }
            _messagesByChatJID[_activeChatJID] = activeList;
            [_messageCacheLRU addObject:_activeChatJID];
            if (activeExhausted) [_exhaustedHistoryChatJIDs addObject:_activeChatJID];
        }
    } else {
        [_messagesByChatJID removeAllObjects];
        [_messageCacheLRU removeAllObjects];
        [_exhaustedHistoryChatJIDs removeAllObjects];
    }

    [self trimChatsToLimit:kWABootChatLimit keepActive:keepActive];
    [_archivedChatsByJID removeAllObjects];
    _archivedLoaded = NO;

    if (keepActive) {
        [_database trimMemory];
    } else {
        [_database checkpointTruncate];
    }
}

@end
