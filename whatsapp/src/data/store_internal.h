// Internal shared declarations for WAStore translation units.
#import "data/store.h"

#include <os/lock.h>

NS_ASSUME_NONNULL_BEGIN

enum : NSUInteger {
    kWABootChatLimit = 50,
    kWAMaxCachedChats = 100,
    kWAMessagePageSize = 40,
    kWAMaxCachedMessageChats = 3, // active + 2 recently visited
    kWAMaxJumpMessages = 2000,
    kWAMaxJumpContextBefore = 10,
};

typedef NS_OPTIONS(NSUInteger, WAChangeFlags) {
    WAChangeFlagNone        = 0,
    WAChangeFlagChats       = 1u << 0,
    WAChangeFlagConnection  = 1u << 1,
    WAChangeFlagActiveChat  = 1u << 2,
    WAChangeFlagPresence    = 1u << 3,
    WAChangeFlagMessages    = 1u << 4,
    WAChangeFlagHistorySync = 1u << 5,
    WAChangeFlagLiveMessage = 1u << 6,
    WAChangeFlagExtras      = 1u << 7,
};

NSComparisonResult WACompareMessagesAsc(WAMessage *a, WAMessage *b);

@interface WAChange () {
  @package
    WAChangeFlags _flags;
    NSMutableSet<NSString *> *_chatJIDs;
    NSMutableSet<NSString *> *_messageIDs;
}
- (void)addFlags:(WAChangeFlags)flags;
- (void)addChatJID:(nullable NSString *)chatJID;
- (void)addChatJIDs:(nullable NSSet<NSString *> *)chatJIDs;
- (void)addMessageID:(nullable NSString *)msgID;
- (void)addMessageIDs:(nullable NSSet<NSString *> *)msgIDs;
@end

@class WAWeakStoreObserver;

@interface WAStore () {
  @package
    WADatabase *_database;
    NSMutableArray<WAWeakStoreObserver *> *_observers;
    os_unfair_lock _pendingChangeLock;
    WAChange *_pending;

    NSMutableDictionary<NSString *, NSString *> *_kvCache;
    NSMutableDictionary<NSString *, WAChat *> *_chatsByJID;
    NSMutableArray<WAChat *> *_sortedChats;
    NSMutableDictionary<NSString *, WAChat *> *_archivedChatsByJID;
    BOOL _archivedLoaded;

    NSString *_activeChatJID;
    BOOL _activeChatVisible;
    NSMutableDictionary<NSString *, NSMutableArray<WAMessage *> *> *_messagesByChatJID;
    NSMutableArray<NSString *> *_messageCacheLRU;
    NSMutableSet<NSString *> *_exhaustedHistoryChatJIDs;

    WAConnectionState _connectionState;
    NSString *_qrCode;
    NSString *_pairCode;
    NSString *_selfJID;
    NSString *_pushName;
    NSString *_statusMessage;
    NSMutableDictionary<NSString *, NSString *> *_presenceByChatJID;
    NSMutableDictionary<NSString *, NSNumber *> *_presenceGenByChatJID;

    NSArray<WAContactItem *> *_contacts;
    NSMutableArray<WACallRecord *> *_callRecords;
    NSMutableArray<WAStatusUpdate *> *_statusUpdates;
    NSMutableArray<WAStickerItem *> *_stickers;
}
- (void)deliverPendingChanges;
- (void)noteFlags:(WAChangeFlags)flags chatJID:(nullable NSString *)chatJID messageID:(nullable NSString *)msgID;
- (void)noteFlags:(WAChangeFlags)flags
         chatJIDs:(nullable NSSet<NSString *> *)chatJIDs
       messageIDs:(nullable NSSet<NSString *> *)msgIDs;
- (void)touchLRUForChat:(NSString *)chatJID;
- (void)loadInitialMessagesForChatLocked:(NSString *)chatJID;
- (void)trimChatsToLimit:(NSUInteger)limit keepActive:(BOOL)keepActive;
- (void)rebuildSortedChats;
- (void)replaceChatInSortedList:(nullable WAChat *)updated;
- (void)storeChatInMemory:(WAChat *)chat;
- (NSArray<WAChat *> *)overlayPresenceOnChats:(NSArray<WAChat *> *)chats;
- (void)reloadTopChatsFromDatabaseWithLimit:(NSUInteger)limit;
@end

NS_ASSUME_NONNULL_END
