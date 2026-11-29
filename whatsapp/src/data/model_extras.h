// Immutable WhatsApp group participant, contact, call log, and status update value types and JSON parsers.
// Pure Foundation/C layer: zero AppKit or UI imports.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WAGroupParticipant : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *jid;
@property (nonatomic, readonly, copy, nullable) NSString *name;
@property (nonatomic, readonly, copy, nullable) NSString *phone;
@property (nonatomic, readonly) BOOL isAdmin;

- (instancetype)initWithJID:(NSString *)jid
                       name:(nullable NSString *)name
                      phone:(nullable NSString *)phone
                    isAdmin:(BOOL)isAdmin NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface WAContactItem : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *jid;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, copy, nullable) NSString *phone;

- (instancetype)initWithJID:(NSString *)jid
                       name:(NSString *)name
                      phone:(nullable NSString *)phone NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface WACallRecord : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *callID;
@property (nonatomic, readonly, copy) NSString *callerJID;
@property (nonatomic, readonly, copy, nullable) NSString *callerName;
@property (nonatomic, readonly) BOOL isVideo;
@property (nonatomic, readonly) BOOL isGroup;
@property (nonatomic, readonly) int64_t timestampMs;

- (instancetype)initWithCallID:(NSString *)callID
                     callerJID:(NSString *)callerJID
                    callerName:(nullable NSString *)callerName
                       isVideo:(BOOL)isVideo
                       isGroup:(BOOL)isGroup
                   timestampMs:(int64_t)timestampMs NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface WAStatusUpdate : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *statusID;
@property (nonatomic, readonly, copy) NSString *senderJID;
@property (nonatomic, readonly, copy, nullable) NSString *senderName;
@property (nonatomic, readonly, copy, nullable) NSString *text;
@property (nonatomic, readonly) int64_t timestampMs;
@property (nonatomic, readonly) BOOL viewed;

- (instancetype)initWithStatusID:(NSString *)statusID
                       senderJID:(NSString *)senderJID
                      senderName:(nullable NSString *)senderName
                            text:(nullable NSString *)text
                     timestampMs:(int64_t)timestampMs
                          viewed:(BOOL)viewed NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (instancetype)statusByMarkingViewed:(BOOL)viewed;
@end

@interface WAStickerItem : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *stickerID;
@property (nonatomic, readonly, copy, nullable) NSString *directPath;
@property (nonatomic, readonly, copy, nullable) NSString *mediaKeyB64;
@property (nonatomic, readonly, copy, nullable) NSString *fileEncSha256B64;
@property (nonatomic, readonly, copy, nullable) NSString *fileSha256B64;
@property (nonatomic, readonly) uint64_t fileLength;
@property (nonatomic, readonly, copy, nullable) NSString *mimeType;
@property (nonatomic, readonly) int32_t width;
@property (nonatomic, readonly) int32_t height;
@property (nonatomic, readonly) BOOL isAnimated;
@property (nonatomic, readonly) BOOL favorite;
@property (nonatomic, readonly, copy, nullable) NSString *localPath;
@property (nonatomic, readonly) int64_t lastUsedMs;

- (instancetype)initWithStickerID:(NSString *)stickerID
                       directPath:(nullable NSString *)directPath
                      mediaKeyB64:(nullable NSString *)mediaKeyB64
                 fileEncSha256B64:(nullable NSString *)fileEncSha256B64
                    fileSha256B64:(nullable NSString *)fileSha256B64
                       fileLength:(uint64_t)fileLength
                         mimeType:(nullable NSString *)mimeType
                            width:(int32_t)width
                           height:(int32_t)height
                       isAnimated:(BOOL)isAnimated
                         favorite:(BOOL)favorite
                        localPath:(nullable NSString *)localPath
                       lastUsedMs:(int64_t)lastUsedMs NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (instancetype)stickerByUpdatingFavorite:(BOOL)favorite;
- (instancetype)stickerByUpdatingLocalPath:(nullable NSString *)localPath;
- (instancetype)stickerByUpdatingLastUsedMs:(int64_t)lastUsedMs;
@end

@interface WASharedContactItem : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *displayName;
@property (nonatomic, readonly, copy) NSArray<NSString *> *phones;
@property (nonatomic, readonly, copy, nullable) NSString *waid;
@property (nonatomic, readonly, copy, nullable) NSString *email;
@property (nonatomic, readonly, copy, nullable) NSString *organization;
@property (nonatomic, readonly, copy, nullable) NSString *vcard;
@property (nonatomic, readonly, copy, nullable) NSString *primaryPhone;

- (instancetype)initWithDisplayName:(NSString *)displayName
                             phones:(nullable NSArray<NSString *> *)phones
                               waid:(nullable NSString *)waid
                              email:(nullable NSString *)email
                       organization:(nullable NSString *)organization
                              vcard:(nullable NSString *)vcard NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface WALocationPayload : NSObject <NSCopying>
@property (nonatomic, readonly) double latitude;
@property (nonatomic, readonly) double longitude;
@property (nonatomic, readonly, copy, nullable) NSString *name;
@property (nonatomic, readonly, copy, nullable) NSString *address;
@property (nonatomic, readonly, copy, nullable) NSString *url;
@property (nonatomic, readonly) BOOL isLive;

- (instancetype)initWithLatitude:(double)latitude
                       longitude:(double)longitude
                            name:(nullable NSString *)name
                         address:(nullable NSString *)address
                             url:(nullable NSString *)url
                          isLive:(BOOL)isLive NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface WAPollPayload : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *question;
@property (nonatomic, readonly, copy) NSArray<NSString *> *options;
@property (nonatomic, readonly) NSInteger selectableCount;

- (instancetype)initWithQuestion:(NSString *)question
                         options:(nullable NSArray<NSString *> *)options
                 selectableCount:(NSInteger)selectableCount NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface WALinkPreviewPayload : NSObject <NSCopying>
@property (nonatomic, readonly, copy, nullable) NSString *url;
@property (nonatomic, readonly, copy, nullable) NSString *title;
@property (nonatomic, readonly, copy, nullable) NSString *descriptionText;

- (instancetype)initWithURL:(nullable NSString *)url
                      title:(nullable NSString *)title
            descriptionText:(nullable NSString *)descriptionText NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

WAGroupParticipant * _Nullable WAParseGroupParticipantFromDict(NSDictionary *dict);
NSArray<WAGroupParticipant *> *WAParseGroupParticipantsFromArray(NSArray * _Nullable array);
NSString * _Nullable WASerializeGroupParticipantsJSON(NSArray<WAGroupParticipant *> * _Nullable participants);
NSArray<WAGroupParticipant *> *WADeserializeGroupParticipantsJSON(NSString * _Nullable jsonString);

WAContactItem * _Nullable WAParseContactItemFromDict(NSDictionary *dict);
WACallRecord * _Nullable WAParseCallRecordFromDict(NSDictionary *dict);
WAStatusUpdate * _Nullable WAParseStatusUpdateFromDict(NSDictionary *dict);
WAStickerItem * _Nullable WAParseStickerItemFromDict(NSDictionary *dict);

NSArray<WASharedContactItem *> *WAParseSharedContactsFromExtraJSON(NSString * _Nullable extraJSON);
WALocationPayload * _Nullable WAParseLocationFromExtraJSON(NSString * _Nullable extraJSON);
WAPollPayload * _Nullable WAParsePollFromExtraJSON(NSString * _Nullable extraJSON);
WALinkPreviewPayload * _Nullable WAParseLinkPreviewFromExtraJSON(NSString * _Nullable extraJSON);

NS_ASSUME_NONNULL_END
