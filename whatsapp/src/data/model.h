// Immutable WhatsApp domain value types, JID/date helpers, and mc_json dictionary parsers.
// Pure Foundation/C layer: zero AppKit or UI imports.
#import <Foundation/Foundation.h>

#import "data/model_extras.h"

NS_ASSUME_NONNULL_BEGIN

/// Canonical placeholder sender JID used before the account's own JID is known.
extern NSString *const kWASelfPlaceholderJID;

typedef NS_ENUM(NSInteger, WAConnectionState) {
    WAConnectionDisconnected = 0,
    WAConnectionConnecting,
    WAConnectionQR,
    WAConnectionConnected,
    WAConnectionLoggedOut,
    WAConnectionStreamReplaced,
};

typedef NS_ENUM(NSInteger, WAMessageKind) {
    WAMessageKindText = 0,
    WAMessageKindImage,
    WAMessageKindVideo,
    WAMessageKindAudio,
    WAMessageKindPTT,
    WAMessageKindSticker,
    WAMessageKindDocument,
    WAMessageKindSystem,
    WAMessageKindRevoked,
    WAMessageKindContact,
    WAMessageKindLocation,
    WAMessageKindPoll,
};

typedef NS_ENUM(NSInteger, WAMessageStatus) {
    WAMessageStatusPending = 0,
    WAMessageStatusSent,
    WAMessageStatusDelivered,
    WAMessageStatusRead,
    WAMessageStatusPlayed,
    WAMessageStatusFailed,
};

typedef NS_ENUM(NSInteger, WAChatFilter) {
    WAChatFilterAll = 0,
    WAChatFilterUnread,
    WAChatFilterFavorites,
    WAChatFilterGroups,
    WAChatFilterArchived,
};

typedef NS_OPTIONS(uint32_t, WAChatFieldMask) {
    WAChatFieldNone            = 0,
    WAChatFieldName            = 1u << 0,
    WAChatFieldPhoneNumber     = 1u << 1,
    WAChatFieldIsGroup         = 1u << 2,
    WAChatFieldAvatarPath      = 1u << 3,
    WAChatFieldLastMsgID       = 1u << 4,
    WAChatFieldLastPreview     = 1u << 5,
    WAChatFieldLastMsgTs       = 1u << 6,
    WAChatFieldLastFromMe      = 1u << 7,
    WAChatFieldLastStatus      = 1u << 8,
    WAChatFieldUnreadCount     = 1u << 9,
    WAChatFieldPinned          = 1u << 10,
    WAChatFieldMuted           = 1u << 11,
    WAChatFieldArchived        = 1u << 12,
    WAChatFieldDraftText       = 1u << 13,
    WAChatFieldLastSenderName  = 1u << 14,
    WAChatFieldLastMsgKind     = 1u << 15,
    WAChatFieldTopic           = 1u << 16,
    WAChatFieldParticipants    = 1u << 17,
    WAChatFieldFavorite        = 1u << 18,
    WAChatFieldLinkedParentJID = 1u << 19,
    WAChatFieldIsCommunity     = 1u << 20,
    WAChatFieldAll             = 0x1FFFFFu,
};

@interface WAMediaDescriptor : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *mediaType;
@property (nonatomic, readonly, copy, nullable) NSString *mimeType;
@property (nonatomic, readonly, copy, nullable) NSString *directPath;
@property (nonatomic, readonly, copy, nullable) NSString *mediaKeyB64;
@property (nonatomic, readonly, copy, nullable) NSString *fileEncSha256B64;
@property (nonatomic, readonly, copy, nullable) NSString *fileSha256B64;
@property (nonatomic, readonly) uint64_t fileLength;
@property (nonatomic, readonly) int32_t width;
@property (nonatomic, readonly) int32_t height;
@property (nonatomic, readonly) int32_t durationSec;
@property (nonatomic, readonly, copy, nullable) NSString *fileName;
@property (nonatomic, readonly, copy, nullable) NSString *localPath;
@property (nonatomic, readonly, copy, nullable) NSData *waveformData;
@property (nonatomic, readonly) BOOL isAnimated;
@property (nonatomic, readonly, copy, nullable) NSString *thumbPath;

- (instancetype)initWithMediaType:(NSString *)mediaType
                         mimeType:(nullable NSString *)mimeType
                       directPath:(nullable NSString *)directPath
                      mediaKeyB64:(nullable NSString *)mediaKeyB64
                 fileEncSha256B64:(nullable NSString *)fileEncSha256B64
                    fileSha256B64:(nullable NSString *)fileSha256B64
                       fileLength:(uint64_t)fileLength
                            width:(int32_t)width
                           height:(int32_t)height
                      durationSec:(int32_t)durationSec
                         fileName:(nullable NSString *)fileName
                        localPath:(nullable NSString *)localPath
                     waveformData:(nullable NSData *)waveformData
                       isAnimated:(BOOL)isAnimated
                        thumbPath:(nullable NSString *)thumbPath NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithMediaType:(NSString *)mediaType
                         mimeType:(nullable NSString *)mimeType
                       directPath:(nullable NSString *)directPath
                      mediaKeyB64:(nullable NSString *)mediaKeyB64
                 fileEncSha256B64:(nullable NSString *)fileEncSha256B64
                    fileSha256B64:(nullable NSString *)fileSha256B64
                       fileLength:(uint64_t)fileLength
                            width:(int32_t)width
                           height:(int32_t)height
                      durationSec:(int32_t)durationSec
                         fileName:(nullable NSString *)fileName
                        localPath:(nullable NSString *)localPath
                     waveformData:(nullable NSData *)waveformData;
- (instancetype)init NS_UNAVAILABLE;

- (instancetype)mediaByUpdatingLocalPath:(nullable NSString *)localPath;
- (instancetype)mediaByUpdatingThumbPath:(nullable NSString *)thumbPath;
- (instancetype)mediaByUpdatingAnimated:(BOOL)isAnimated;
- (instancetype)mediaByUpdatingUploadDirectPath:(nullable NSString *)directPath
                                    mediaKeyB64:(nullable NSString *)mediaKeyB64
                               fileEncSha256B64:(nullable NSString *)fileEncSha256B64
                                  fileSha256B64:(nullable NSString *)fileSha256B64
                                     fileLength:(uint64_t)fileLength;
@end

@interface WAReaction : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *emoji;
@property (nonatomic, readonly, copy) NSString *senderJID;
@property (nonatomic, readonly) int64_t timestampMs;

- (instancetype)initWithEmoji:(NSString *)emoji
                    senderJID:(NSString *)senderJID
                  timestampMs:(int64_t)timestampMs NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface WAMessage : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *msgID;
@property (nonatomic, readonly, copy) NSString *chatJID;
@property (nonatomic, readonly, copy, nullable) NSString *senderJID;
@property (nonatomic, readonly, copy, nullable) NSString *senderName;
@property (nonatomic, readonly) BOOL fromMe;
@property (nonatomic, readonly) int64_t timestampMs;
@property (nonatomic, readonly) WAMessageKind kind;
@property (nonatomic, readonly) WAMessageStatus status;
@property (nonatomic, readonly, copy, nullable) NSString *text;
@property (nonatomic, readonly, copy, nullable) NSString *caption;
@property (nonatomic, readonly, copy, nullable) NSString *replyToID;
@property (nonatomic, readonly, copy, nullable) NSString *replySenderName;
@property (nonatomic, readonly, copy, nullable) NSString *replyPreview;
@property (nonatomic, readonly, nullable) WAMediaDescriptor *media;
@property (nonatomic, readonly, copy) NSArray<WAReaction *> *reactions;
@property (nonatomic, readonly) BOOL edited;
@property (nonatomic, readonly) BOOL starred;
@property (nonatomic, readonly) BOOL forwarded;
@property (nonatomic, readonly) BOOL pinnedInChat;
@property (nonatomic, readonly, copy, nullable) NSString *localReqID;
@property (nonatomic, readonly, copy, nullable) NSString *extraJSON;
@property (nonatomic, readonly, copy, nullable) NSString *thumbPath;
@property (nonatomic, readonly, copy, nullable) NSString *effectiveThumbPath;

- (instancetype)initWithMsgID:(NSString *)msgID
                      chatJID:(NSString *)chatJID
                    senderJID:(nullable NSString *)senderJID
                   senderName:(nullable NSString *)senderName
                       fromMe:(BOOL)fromMe
                  timestampMs:(int64_t)timestampMs
                         kind:(WAMessageKind)kind
                       status:(WAMessageStatus)status
                         text:(nullable NSString *)text
                      caption:(nullable NSString *)caption
                    replyToID:(nullable NSString *)replyToID
              replySenderName:(nullable NSString *)replySenderName
                 replyPreview:(nullable NSString *)replyPreview
                        media:(nullable WAMediaDescriptor *)media
                    reactions:(nullable NSArray<WAReaction *> *)reactions
                       edited:(BOOL)edited
                      starred:(BOOL)starred
                    forwarded:(BOOL)forwarded
                 pinnedInChat:(BOOL)pinnedInChat
                   localReqID:(nullable NSString *)localReqID
                    extraJSON:(nullable NSString *)extraJSON
                    thumbPath:(nullable NSString *)thumbPath NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithMsgID:(NSString *)msgID
                      chatJID:(NSString *)chatJID
                    senderJID:(nullable NSString *)senderJID
                   senderName:(nullable NSString *)senderName
                       fromMe:(BOOL)fromMe
                  timestampMs:(int64_t)timestampMs
                         kind:(WAMessageKind)kind
                       status:(WAMessageStatus)status
                         text:(nullable NSString *)text
                      caption:(nullable NSString *)caption
                    replyToID:(nullable NSString *)replyToID
              replySenderName:(nullable NSString *)replySenderName
                 replyPreview:(nullable NSString *)replyPreview
                        media:(nullable WAMediaDescriptor *)media
                    reactions:(nullable NSArray<WAReaction *> *)reactions
                       edited:(BOOL)edited
                      starred:(BOOL)starred
                    forwarded:(BOOL)forwarded
                 pinnedInChat:(BOOL)pinnedInChat
                   localReqID:(nullable NSString *)localReqID;
- (instancetype)initWithMsgID:(NSString *)msgID
                      chatJID:(NSString *)chatJID
                    senderJID:(nullable NSString *)senderJID
                   senderName:(nullable NSString *)senderName
                       fromMe:(BOOL)fromMe
                  timestampMs:(int64_t)timestampMs
                         kind:(WAMessageKind)kind
                       status:(WAMessageStatus)status
                         text:(nullable NSString *)text
                      caption:(nullable NSString *)caption
                    replyToID:(nullable NSString *)replyToID
              replySenderName:(nullable NSString *)replySenderName
                 replyPreview:(nullable NSString *)replyPreview
                        media:(nullable WAMediaDescriptor *)media
                    reactions:(nullable NSArray<WAReaction *> *)reactions
                       edited:(BOOL)edited
                   localReqID:(nullable NSString *)localReqID;
- (instancetype)init NS_UNAVAILABLE;

/// Single-line preview suitable for chat list subtitles and reply quotes.
@property (nonatomic, readonly, copy) NSString *displayPreviewText;

- (instancetype)messageByUpdatingStatus:(WAMessageStatus)status;
- (instancetype)messageByUpdatingReactions:(NSArray<WAReaction *> *)reactions;
- (instancetype)messageByUpdatingMediaLocalPath:(nullable NSString *)localPath;
- (instancetype)messageByUpdatingMedia:(nullable WAMediaDescriptor *)media;
- (instancetype)messageByUpdatingThumbPath:(nullable NSString *)thumbPath;
- (instancetype)messageByUpdatingExtraJSON:(nullable NSString *)extraJSON;
- (instancetype)messageByUpdatingStarred:(BOOL)starred;
- (instancetype)messageByUpdatingPinnedInChat:(BOOL)pinnedInChat;
- (instancetype)messageByEditingText:(NSString *)newText;
- (instancetype)messageByReconcilingServerMsgID:(NSString *)serverMsgID
                                    timestampMs:(int64_t)timestampMs
                                         status:(WAMessageStatus)status;
- (instancetype)messageByRevoking;
@end

@interface WAChat : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *jid;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, copy, nullable) NSString *phoneNumber;
@property (nonatomic, readonly) BOOL isGroup;
@property (nonatomic, readonly, copy, nullable) NSString *avatarPath;
@property (nonatomic, readonly, copy, nullable) NSString *lastMessageID;
@property (nonatomic, readonly, copy, nullable) NSString *lastMessagePreview;
@property (nonatomic, readonly) int64_t lastMessageTimestampMs;
@property (nonatomic, readonly) BOOL lastMessageFromMe;
@property (nonatomic, readonly) WAMessageStatus lastMessageStatus;
@property (nonatomic, readonly, copy, nullable) NSString *lastMessageSenderName;
@property (nonatomic, readonly) WAMessageKind lastMessageKind;
@property (nonatomic, readonly) NSInteger unreadCount;
@property (nonatomic, readonly) BOOL pinned;
@property (nonatomic, readonly) BOOL muted;
@property (nonatomic, readonly) BOOL archived;
@property (nonatomic, readonly) BOOL favorite;
@property (nonatomic, readonly, copy, nullable) NSString *draftText;
@property (nonatomic, readonly, copy, nullable) NSString *presenceText;
@property (nonatomic, readonly, copy, nullable) NSString *topic;
@property (nonatomic, readonly, copy) NSArray<WAGroupParticipant *> *participants;
@property (nonatomic, readonly, copy, nullable) NSString *linkedParentJID;
@property (nonatomic, readonly) BOOL isCommunity;

- (instancetype)initWithJID:(NSString *)jid
                       name:(NSString *)name
                phoneNumber:(nullable NSString *)phoneNumber
                    isGroup:(BOOL)isGroup
                 avatarPath:(nullable NSString *)avatarPath
              lastMessageID:(nullable NSString *)lastMessageID
         lastMessagePreview:(nullable NSString *)lastMessagePreview
     lastMessageTimestampMs:(int64_t)lastMessageTimestampMs
          lastMessageFromMe:(BOOL)lastMessageFromMe
          lastMessageStatus:(WAMessageStatus)lastMessageStatus
      lastMessageSenderName:(nullable NSString *)lastMessageSenderName
            lastMessageKind:(WAMessageKind)lastMessageKind
                unreadCount:(NSInteger)unreadCount
                     pinned:(BOOL)pinned
                      muted:(BOOL)muted
                   archived:(BOOL)archived
                   favorite:(BOOL)favorite
                  draftText:(nullable NSString *)draftText
               presenceText:(nullable NSString *)presenceText
                      topic:(nullable NSString *)topic
               participants:(nullable NSArray<WAGroupParticipant *> *)participants
            linkedParentJID:(nullable NSString *)linkedParentJID
                isCommunity:(BOOL)isCommunity NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithJID:(NSString *)jid
                       name:(NSString *)name
                phoneNumber:(nullable NSString *)phoneNumber
                    isGroup:(BOOL)isGroup
                 avatarPath:(nullable NSString *)avatarPath
              lastMessageID:(nullable NSString *)lastMessageID
         lastMessagePreview:(nullable NSString *)lastMessagePreview
     lastMessageTimestampMs:(int64_t)lastMessageTimestampMs
          lastMessageFromMe:(BOOL)lastMessageFromMe
          lastMessageStatus:(WAMessageStatus)lastMessageStatus
                unreadCount:(NSInteger)unreadCount
                     pinned:(BOOL)pinned
                      muted:(BOOL)muted
                   archived:(BOOL)archived
                  draftText:(nullable NSString *)draftText
               presenceText:(nullable NSString *)presenceText;
- (instancetype)init NS_UNAVAILABLE;

/// Non-empty display title falling back from name -> formatted phone -> JID.
@property (nonatomic, readonly, copy) NSString *displayTitle;
/// Comma-separated participant summary for group headers (e.g. "Carinha, O, Palmito, ~Rafael, You").
- (nullable NSString *)participantSummaryText;

- (instancetype)chatByUpdatingUnreadCount:(NSInteger)unreadCount;
- (instancetype)chatByUpdatingPinned:(BOOL)pinned;
- (instancetype)chatByUpdatingMuted:(BOOL)muted;
- (instancetype)chatByUpdatingArchived:(BOOL)archived;
- (instancetype)chatByUpdatingFavorite:(BOOL)favorite;
- (instancetype)chatByUpdatingAvatarPath:(nullable NSString *)avatarPath;
- (instancetype)chatByUpdatingDraftText:(nullable NSString *)draftText;
- (instancetype)chatByUpdatingPresenceText:(nullable NSString *)presenceText;
- (instancetype)chatByUpdatingLastMessage:(WAMessage *)message incrementUnread:(BOOL)incrementUnread;
- (instancetype)chatByUpdatingLastMessageStatus:(WAMessageStatus)status forMsgID:(NSString *)msgID;
- (instancetype)chatByUpdatingLastMessagePreview:(nullable NSString *)preview
                                            kind:(WAMessageKind)kind
                                        forMsgID:(NSString *)msgID;
@end

/// Partial chat payload with an explicit field presence bitmask for single-pass SQL upsert merging.
@interface WAPartialChat : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *jid;
@property (nonatomic, readonly) WAChat *chat;
@property (nonatomic, readonly) WAChatFieldMask presentFields;

- (instancetype)initWithChat:(WAChat *)chat
               presentFields:(WAChatFieldMask)presentFields NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface WASearchHit : NSObject <NSCopying>
@property (nonatomic, readonly, copy) NSString *chatJID;
@property (nonatomic, readonly, copy) NSString *chatName;
@property (nonatomic, readonly, copy) NSString *msgID;
@property (nonatomic, readonly, copy) NSString *snippet;
@property (nonatomic, readonly) int64_t timestampMs;

- (instancetype)initWithChatJID:(NSString *)chatJID
                       chatName:(NSString *)chatName
                          msgID:(NSString *)msgID
                        snippet:(NSString *)snippet
                    timestampMs:(int64_t)timestampMs NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

// JID, rank & display helpers (pure C time formatting to avoid NSDateFormatter/ICU memory overhead).
BOOL WAIsGroupJID(NSString * _Nullable jid);
NSString * _Nullable WAFormatPhoneFromJID(NSString * _Nullable jid);
NSString *WAInitialsForName(NSString * _Nullable name);
NSString *WAFormatChatTimestampMs(int64_t timestampMs);
NSString *WAFormatMessageTimeMs(int64_t timestampMs);
NSString *WAFormatDateSeparatorMs(int64_t timestampMs);
int WAStatusRank(WAMessageStatus status);

// Enum conversions & mc_json dictionary parsers (discard raw dicts immediately).
WAMessageKind WAMessageKindFromString(NSString * _Nullable str);
NSString *WAMessageKindToString(WAMessageKind kind);
WAMessageStatus WAMessageStatusFromString(NSString * _Nullable str);
NSString *WAMessageStatusToString(WAMessageStatus status);
WAConnectionState WAConnectionStateFromString(NSString * _Nullable str);
NSString *WAConnectionStateToString(WAConnectionState state);

WAMediaDescriptor * _Nullable WAParseMediaFromDict(NSDictionary *dict);
WAReaction * _Nullable WAParseReactionFromDict(NSDictionary *dict);
WAPartialChat * _Nullable WAParsePartialChatFromDict(NSDictionary *dict);
WAChat * _Nullable WAParseChatFromDict(NSDictionary *dict);
WAMessage * _Nullable WAParseMessageFromDict(NSDictionary *dict);
WAStickerItem * _Nullable WAStickerItemFromMessage(WAMessage *message);

NS_ASSUME_NONNULL_END
