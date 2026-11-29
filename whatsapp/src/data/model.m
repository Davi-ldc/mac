// Immutable WhatsApp domain models, pure-C date formatting, and enum converters.
#import "data/model.h"

#include <ctype.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

NSString *const kWASelfPlaceholderJID = @"me@s.whatsapp.net";

#pragma mark - WAMediaDescriptor

@implementation WAMediaDescriptor

- (instancetype)initWithMediaType:(NSString *)mediaType
                         mimeType:(NSString *)mimeType
                       directPath:(NSString *)directPath
                      mediaKeyB64:(NSString *)mediaKeyB64
                 fileEncSha256B64:(NSString *)fileEncSha256B64
                    fileSha256B64:(NSString *)fileSha256B64
                       fileLength:(uint64_t)fileLength
                            width:(int32_t)width
                           height:(int32_t)height
                      durationSec:(int32_t)durationSec
                         fileName:(NSString *)fileName
                        localPath:(NSString *)localPath
                     waveformData:(NSData *)waveformData
                       isAnimated:(BOOL)isAnimated
                        thumbPath:(NSString *)thumbPath {
    if (!(self = [super init])) return nil;
    _mediaType = [mediaType ?: @"" copy];
    _mimeType = [mimeType copy];
    _directPath = [directPath copy];
    _mediaKeyB64 = [mediaKeyB64 copy];
    _fileEncSha256B64 = [fileEncSha256B64 copy];
    _fileSha256B64 = [fileSha256B64 copy];
    _fileLength = fileLength;
    _width = width;
    _height = height;
    _durationSec = durationSec;
    _fileName = [fileName copy];
    _localPath = [localPath copy];
    _waveformData = [waveformData copy];
    _isAnimated = isAnimated;
    _thumbPath = [thumbPath copy];
    return self;
}

- (instancetype)initWithMediaType:(NSString *)mediaType
                         mimeType:(NSString *)mimeType
                       directPath:(NSString *)directPath
                      mediaKeyB64:(NSString *)mediaKeyB64
                 fileEncSha256B64:(NSString *)fileEncSha256B64
                    fileSha256B64:(NSString *)fileSha256B64
                       fileLength:(uint64_t)fileLength
                            width:(int32_t)width
                           height:(int32_t)height
                      durationSec:(int32_t)durationSec
                         fileName:(NSString *)fileName
                        localPath:(NSString *)localPath
                     waveformData:(NSData *)waveformData {
    return [self initWithMediaType:mediaType
                          mimeType:mimeType
                        directPath:directPath
                       mediaKeyB64:mediaKeyB64
                  fileEncSha256B64:fileEncSha256B64
                     fileSha256B64:fileSha256B64
                        fileLength:fileLength
                             width:width
                            height:height
                       durationSec:durationSec
                          fileName:fileName
                         localPath:localPath
                      waveformData:waveformData
                        isAnimated:NO
                         thumbPath:nil];
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

- (instancetype)mediaByUpdatingLocalPath:(NSString *)localPath {
    return [[WAMediaDescriptor alloc] initWithMediaType:_mediaType
                                               mimeType:_mimeType
                                             directPath:_directPath
                                            mediaKeyB64:_mediaKeyB64
                                       fileEncSha256B64:_fileEncSha256B64
                                          fileSha256B64:_fileSha256B64
                                             fileLength:_fileLength
                                                  width:_width
                                                 height:_height
                                            durationSec:_durationSec
                                               fileName:_fileName
                                              localPath:localPath
                                           waveformData:_waveformData
                                             isAnimated:_isAnimated
                                              thumbPath:_thumbPath];
}

- (instancetype)mediaByUpdatingThumbPath:(NSString *)thumbPath {
    return [[WAMediaDescriptor alloc] initWithMediaType:_mediaType
                                               mimeType:_mimeType
                                             directPath:_directPath
                                            mediaKeyB64:_mediaKeyB64
                                       fileEncSha256B64:_fileEncSha256B64
                                          fileSha256B64:_fileSha256B64
                                             fileLength:_fileLength
                                                  width:_width
                                                 height:_height
                                            durationSec:_durationSec
                                               fileName:_fileName
                                              localPath:_localPath
                                           waveformData:_waveformData
                                             isAnimated:_isAnimated
                                              thumbPath:thumbPath];
}

- (instancetype)mediaByUpdatingAnimated:(BOOL)isAnimated {
    if (_isAnimated == isAnimated) return self;
    return [[WAMediaDescriptor alloc] initWithMediaType:_mediaType
                                               mimeType:_mimeType
                                             directPath:_directPath
                                            mediaKeyB64:_mediaKeyB64
                                       fileEncSha256B64:_fileEncSha256B64
                                          fileSha256B64:_fileSha256B64
                                             fileLength:_fileLength
                                                  width:_width
                                                 height:_height
                                            durationSec:_durationSec
                                               fileName:_fileName
                                              localPath:_localPath
                                           waveformData:_waveformData
                                             isAnimated:isAnimated
                                              thumbPath:_thumbPath];
}

- (instancetype)mediaByUpdatingUploadDirectPath:(NSString *)directPath
                                    mediaKeyB64:(NSString *)mediaKeyB64
                               fileEncSha256B64:(NSString *)fileEncSha256B64
                                  fileSha256B64:(NSString *)fileSha256B64
                                     fileLength:(uint64_t)fileLength {
    return [[WAMediaDescriptor alloc] initWithMediaType:_mediaType
                                               mimeType:_mimeType
                                             directPath:directPath.length ? directPath : _directPath
                                            mediaKeyB64:mediaKeyB64.length ? mediaKeyB64 : _mediaKeyB64
                                       fileEncSha256B64:fileEncSha256B64.length ? fileEncSha256B64 : _fileEncSha256B64
                                          fileSha256B64:fileSha256B64.length ? fileSha256B64 : _fileSha256B64
                                             fileLength:fileLength > 0 ? fileLength : _fileLength
                                                  width:_width
                                                 height:_height
                                            durationSec:_durationSec
                                               fileName:_fileName
                                              localPath:_localPath
                                           waveformData:_waveformData
                                             isAnimated:_isAnimated
                                              thumbPath:_thumbPath];
}

@end

#pragma mark - WAReaction

@implementation WAReaction

- (instancetype)initWithEmoji:(NSString *)emoji
                    senderJID:(NSString *)senderJID
                  timestampMs:(int64_t)timestampMs {
    if (!(self = [super init])) return nil;
    _emoji = [emoji ?: @"" copy];
    _senderJID = [senderJID ?: @"" copy];
    _timestampMs = timestampMs;
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:[WAReaction class]]) return NO;
    WAReaction *other = (WAReaction *)object;
    return [_emoji isEqualToString:other->_emoji] &&
           [_senderJID isEqualToString:other->_senderJID] &&
           _timestampMs == other->_timestampMs;
}

- (NSUInteger)hash {
    return _emoji.hash ^ (_senderJID.hash * 31u);
}

@end

#pragma mark - WAMessage

@implementation WAMessage

- (instancetype)initWithMsgID:(NSString *)msgID
                      chatJID:(NSString *)chatJID
                    senderJID:(NSString *)senderJID
                   senderName:(NSString *)senderName
                       fromMe:(BOOL)fromMe
                  timestampMs:(int64_t)timestampMs
                         kind:(WAMessageKind)kind
                       status:(WAMessageStatus)status
                         text:(NSString *)text
                      caption:(NSString *)caption
                    replyToID:(NSString *)replyToID
              replySenderName:(NSString *)replySenderName
                 replyPreview:(NSString *)replyPreview
                        media:(WAMediaDescriptor *)media
                    reactions:(NSArray<WAReaction *> *)reactions
                       edited:(BOOL)edited
                      starred:(BOOL)starred
                    forwarded:(BOOL)forwarded
                 pinnedInChat:(BOOL)pinnedInChat
                   localReqID:(NSString *)localReqID
                    extraJSON:(NSString *)extraJSON
                    thumbPath:(NSString *)thumbPath {
    if (!(self = [super init])) return nil;
    _msgID = [msgID ?: @"" copy];
    _chatJID = [chatJID ?: @"" copy];
    _senderJID = [senderJID copy];
    _senderName = [senderName copy];
    _fromMe = fromMe;
    _timestampMs = timestampMs;
    _kind = kind;
    _status = status;
    _text = [text copy];
    _caption = [caption copy];
    _replyToID = [replyToID copy];
    _replySenderName = [replySenderName copy];
    _replyPreview = [replyPreview copy];
    _media = media;
    _reactions = reactions ? [reactions copy] : @[];
    _edited = edited;
    _starred = starred;
    _forwarded = forwarded;
    _pinnedInChat = pinnedInChat;
    _localReqID = [localReqID copy];
    _extraJSON = [extraJSON copy];
    _thumbPath = [thumbPath copy];
    return self;
}

- (instancetype)initWithMsgID:(NSString *)msgID
                      chatJID:(NSString *)chatJID
                    senderJID:(NSString *)senderJID
                   senderName:(NSString *)senderName
                       fromMe:(BOOL)fromMe
                  timestampMs:(int64_t)timestampMs
                         kind:(WAMessageKind)kind
                       status:(WAMessageStatus)status
                         text:(NSString *)text
                      caption:(NSString *)caption
                    replyToID:(NSString *)replyToID
              replySenderName:(NSString *)replySenderName
                 replyPreview:(NSString *)replyPreview
                        media:(WAMediaDescriptor *)media
                    reactions:(NSArray<WAReaction *> *)reactions
                       edited:(BOOL)edited
                      starred:(BOOL)starred
                    forwarded:(BOOL)forwarded
                 pinnedInChat:(BOOL)pinnedInChat
                   localReqID:(NSString *)localReqID {
    return [self initWithMsgID:msgID
                       chatJID:chatJID
                     senderJID:senderJID
                    senderName:senderName
                        fromMe:fromMe
                   timestampMs:timestampMs
                          kind:kind
                        status:status
                          text:text
                       caption:caption
                     replyToID:replyToID
               replySenderName:replySenderName
                  replyPreview:replyPreview
                         media:media
                     reactions:reactions
                        edited:edited
                       starred:starred
                     forwarded:forwarded
                  pinnedInChat:pinnedInChat
                    localReqID:localReqID
                     extraJSON:nil
                     thumbPath:media.thumbPath];
}

- (instancetype)initWithMsgID:(NSString *)msgID
                      chatJID:(NSString *)chatJID
                    senderJID:(NSString *)senderJID
                   senderName:(NSString *)senderName
                       fromMe:(BOOL)fromMe
                  timestampMs:(int64_t)timestampMs
                         kind:(WAMessageKind)kind
                       status:(WAMessageStatus)status
                         text:(NSString *)text
                      caption:(NSString *)caption
                    replyToID:(NSString *)replyToID
              replySenderName:(NSString *)replySenderName
                 replyPreview:(NSString *)replyPreview
                        media:(WAMediaDescriptor *)media
                    reactions:(NSArray<WAReaction *> *)reactions
                       edited:(BOOL)edited
                   localReqID:(NSString *)localReqID {
    return [self initWithMsgID:msgID
                       chatJID:chatJID
                     senderJID:senderJID
                    senderName:senderName
                        fromMe:fromMe
                   timestampMs:timestampMs
                          kind:kind
                        status:status
                          text:text
                       caption:caption
                     replyToID:replyToID
               replySenderName:replySenderName
                  replyPreview:replyPreview
                         media:media
                     reactions:reactions
                        edited:edited
                       starred:NO
                     forwarded:NO
                  pinnedInChat:NO
                    localReqID:localReqID
                     extraJSON:nil
                     thumbPath:media.thumbPath];
}

- (NSString *)effectiveThumbPath {
    return _thumbPath.length ? _thumbPath : _media.thumbPath;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

- (NSString *)displayPreviewText {
    if (_kind == WAMessageKindRevoked) return @"This message was deleted";
    if (_kind == WAMessageKindDocument) {
        if (_caption.length) {
            return [NSString stringWithFormat:@"📎 %@", _caption];
        }
        if (_media.fileName.length) return _media.fileName;
        if (_text.length) return _text;
        return @"Document";
    }
    if (_text.length) return _text;
    if (_caption.length) {
        switch (_kind) {
            case WAMessageKindImage: return [NSString stringWithFormat:@"Photo: %@", _caption];
            case WAMessageKindVideo: return [NSString stringWithFormat:@"Video: %@", _caption];
            default: return _caption;
        }
    }
    switch (_kind) {
        case WAMessageKindImage: return @"Photo";
        case WAMessageKindVideo: return @"Video";
        case WAMessageKindAudio: return @"Audio";
        case WAMessageKindPTT: {
            int32_t dur = _media ? _media.durationSec : 0;
            if (dur > 0) {
                return [NSString stringWithFormat:@"Voice message (%d:%02d)", dur / 60, dur % 60];
            }
            return @"Voice message";
        }
        case WAMessageKindSticker: return @"Sticker";
        case WAMessageKindDocument:
            return _media.fileName.length ? _media.fileName : @"Document";
        case WAMessageKindContact: return @"Contact";
        case WAMessageKindLocation: return @"Location";
        case WAMessageKindPoll: return @"Poll";
        case WAMessageKindSystem: return @"System message";
        case WAMessageKindRevoked: return @"This message was deleted";
        case WAMessageKindText:
        default:
            return @"";
    }
}

- (instancetype)messageByUpdatingStatus:(WAMessageStatus)status {
    if (_status == status) return self;
    return [[WAMessage alloc] initWithMsgID:_msgID chatJID:_chatJID senderJID:_senderJID
                                 senderName:_senderName fromMe:_fromMe timestampMs:_timestampMs
                                       kind:_kind status:status text:_text caption:_caption
                                  replyToID:_replyToID replySenderName:_replySenderName
                               replyPreview:_replyPreview media:_media reactions:_reactions
                                     edited:_edited starred:_starred forwarded:_forwarded
                               pinnedInChat:_pinnedInChat localReqID:_localReqID
                                  extraJSON:_extraJSON thumbPath:_thumbPath];
}

- (instancetype)messageByUpdatingReactions:(NSArray<WAReaction *> *)reactions {
    return [[WAMessage alloc] initWithMsgID:_msgID chatJID:_chatJID senderJID:_senderJID
                                 senderName:_senderName fromMe:_fromMe timestampMs:_timestampMs
                                       kind:_kind status:_status text:_text caption:_caption
                                  replyToID:_replyToID replySenderName:_replySenderName
                               replyPreview:_replyPreview media:_media reactions:reactions
                                     edited:_edited starred:_starred forwarded:_forwarded
                               pinnedInChat:_pinnedInChat localReqID:_localReqID
                                  extraJSON:_extraJSON thumbPath:_thumbPath];
}

- (instancetype)messageByUpdatingMediaLocalPath:(NSString *)localPath {
    WAMediaDescriptor *updatedMedia = _media
        ? [_media mediaByUpdatingLocalPath:localPath]
        : [[WAMediaDescriptor alloc] initWithMediaType:WAMessageKindToString(_kind)
                                              mimeType:nil directPath:nil mediaKeyB64:nil
                                      fileEncSha256B64:nil fileSha256B64:nil fileLength:0
                                                 width:0 height:0 durationSec:0
                                              fileName:nil localPath:localPath waveformData:nil
                                            isAnimated:NO thumbPath:_thumbPath];
    return [self messageByUpdatingMedia:updatedMedia];
}

- (instancetype)messageByUpdatingMedia:(WAMediaDescriptor *)media {
    NSString *thumb = _thumbPath.length ? _thumbPath : media.thumbPath;
    return [[WAMessage alloc] initWithMsgID:_msgID chatJID:_chatJID senderJID:_senderJID
                                 senderName:_senderName fromMe:_fromMe timestampMs:_timestampMs
                                       kind:_kind status:_status text:_text caption:_caption
                                  replyToID:_replyToID replySenderName:_replySenderName
                               replyPreview:_replyPreview media:media reactions:_reactions
                                     edited:_edited starred:_starred forwarded:_forwarded
                               pinnedInChat:_pinnedInChat localReqID:_localReqID
                                  extraJSON:_extraJSON thumbPath:thumb];
}

- (instancetype)messageByUpdatingThumbPath:(NSString *)thumbPath {
    WAMediaDescriptor *updatedMedia = _media ? [_media mediaByUpdatingThumbPath:thumbPath] : nil;
    return [[WAMessage alloc] initWithMsgID:_msgID chatJID:_chatJID senderJID:_senderJID
                                 senderName:_senderName fromMe:_fromMe timestampMs:_timestampMs
                                       kind:_kind status:_status text:_text caption:_caption
                                  replyToID:_replyToID replySenderName:_replySenderName
                               replyPreview:_replyPreview media:updatedMedia reactions:_reactions
                                     edited:_edited starred:_starred forwarded:_forwarded
                               pinnedInChat:_pinnedInChat localReqID:_localReqID
                                  extraJSON:_extraJSON thumbPath:thumbPath];
}

- (instancetype)messageByUpdatingExtraJSON:(NSString *)extraJSON {
    return [[WAMessage alloc] initWithMsgID:_msgID chatJID:_chatJID senderJID:_senderJID
                                 senderName:_senderName fromMe:_fromMe timestampMs:_timestampMs
                                       kind:_kind status:_status text:_text caption:_caption
                                  replyToID:_replyToID replySenderName:_replySenderName
                               replyPreview:_replyPreview media:_media reactions:_reactions
                                     edited:_edited starred:_starred forwarded:_forwarded
                               pinnedInChat:_pinnedInChat localReqID:_localReqID
                                  extraJSON:extraJSON thumbPath:_thumbPath];
}

- (instancetype)messageByUpdatingStarred:(BOOL)starred {
    if (_starred == starred) return self;
    return [[WAMessage alloc] initWithMsgID:_msgID chatJID:_chatJID senderJID:_senderJID
                                 senderName:_senderName fromMe:_fromMe timestampMs:_timestampMs
                                       kind:_kind status:_status text:_text caption:_caption
                                  replyToID:_replyToID replySenderName:_replySenderName
                               replyPreview:_replyPreview media:_media reactions:_reactions
                                     edited:_edited starred:starred forwarded:_forwarded
                               pinnedInChat:_pinnedInChat localReqID:_localReqID
                                  extraJSON:_extraJSON thumbPath:_thumbPath];
}

- (instancetype)messageByUpdatingPinnedInChat:(BOOL)pinnedInChat {
    if (_pinnedInChat == pinnedInChat) return self;
    return [[WAMessage alloc] initWithMsgID:_msgID chatJID:_chatJID senderJID:_senderJID
                                 senderName:_senderName fromMe:_fromMe timestampMs:_timestampMs
                                       kind:_kind status:_status text:_text caption:_caption
                                  replyToID:_replyToID replySenderName:_replySenderName
                               replyPreview:_replyPreview media:_media reactions:_reactions
                                     edited:_edited starred:_starred forwarded:_forwarded
                               pinnedInChat:pinnedInChat localReqID:_localReqID
                                  extraJSON:_extraJSON thumbPath:_thumbPath];
}

- (instancetype)messageByEditingText:(NSString *)newText {
    return [[WAMessage alloc] initWithMsgID:_msgID chatJID:_chatJID senderJID:_senderJID
                                 senderName:_senderName fromMe:_fromMe timestampMs:_timestampMs
                                       kind:_kind status:_status text:newText caption:_caption
                                  replyToID:_replyToID replySenderName:_replySenderName
                               replyPreview:_replyPreview media:_media reactions:_reactions
                                     edited:YES starred:_starred forwarded:_forwarded
                               pinnedInChat:_pinnedInChat localReqID:_localReqID
                                  extraJSON:_extraJSON thumbPath:_thumbPath];
}

- (instancetype)messageByReconcilingServerMsgID:(NSString *)serverMsgID
                                    timestampMs:(int64_t)timestampMs
                                         status:(WAMessageStatus)status {
    return [[WAMessage alloc] initWithMsgID:serverMsgID.length ? serverMsgID : _msgID
                                    chatJID:_chatJID senderJID:_senderJID senderName:_senderName
                                     fromMe:_fromMe timestampMs:timestampMs > 0 ? timestampMs : _timestampMs
                                       kind:_kind status:status text:_text caption:_caption
                                  replyToID:_replyToID replySenderName:_replySenderName
                               replyPreview:_replyPreview media:_media reactions:_reactions
                                     edited:_edited starred:_starred forwarded:_forwarded
                               pinnedInChat:_pinnedInChat localReqID:nil
                                  extraJSON:_extraJSON thumbPath:_thumbPath];
}

- (instancetype)messageByRevoking {
    return [[WAMessage alloc] initWithMsgID:_msgID chatJID:_chatJID senderJID:_senderJID
                                 senderName:_senderName fromMe:_fromMe timestampMs:_timestampMs
                                       kind:WAMessageKindRevoked status:_status text:nil caption:nil
                                  replyToID:nil replySenderName:nil replyPreview:nil
                                      media:nil reactions:@[] edited:NO starred:NO
                                  forwarded:NO pinnedInChat:NO localReqID:nil
                                  extraJSON:nil thumbPath:nil];
}

@end

#pragma mark - WAChat

@implementation WAChat

- (instancetype)initWithJID:(NSString *)jid
                       name:(NSString *)name
                phoneNumber:(NSString *)phoneNumber
                    isGroup:(BOOL)isGroup
                 avatarPath:(NSString *)avatarPath
              lastMessageID:(NSString *)lastMessageID
         lastMessagePreview:(NSString *)lastMessagePreview
     lastMessageTimestampMs:(int64_t)lastMessageTimestampMs
          lastMessageFromMe:(BOOL)lastMessageFromMe
          lastMessageStatus:(WAMessageStatus)lastMessageStatus
      lastMessageSenderName:(NSString *)lastMessageSenderName
            lastMessageKind:(WAMessageKind)lastMessageKind
                unreadCount:(NSInteger)unreadCount
                     pinned:(BOOL)pinned
                      muted:(BOOL)muted
                   archived:(BOOL)archived
                   favorite:(BOOL)favorite
                  draftText:(NSString *)draftText
               presenceText:(NSString *)presenceText
                      topic:(NSString *)topic
               participants:(NSArray<WAGroupParticipant *> *)participants
            linkedParentJID:(NSString *)linkedParentJID
                isCommunity:(BOOL)isCommunity {
    if (!(self = [super init])) return nil;
    _jid = [jid ?: @"" copy];
    _name = [name ?: @"" copy];
    _phoneNumber = [phoneNumber copy];
    _isGroup = isGroup;
    _avatarPath = [avatarPath copy];
    _lastMessageID = [lastMessageID copy];
    _lastMessagePreview = [lastMessagePreview copy];
    _lastMessageTimestampMs = lastMessageTimestampMs;
    _lastMessageFromMe = lastMessageFromMe;
    _lastMessageStatus = lastMessageStatus;
    _lastMessageSenderName = [lastMessageSenderName copy];
    _lastMessageKind = lastMessageKind;
    _unreadCount = unreadCount < 0 ? 0 : unreadCount;
    _pinned = pinned;
    _muted = muted;
    _archived = archived;
    _favorite = favorite;
    _draftText = [draftText copy];
    _presenceText = [presenceText copy];
    _topic = [topic copy];
    _participants = participants ? [participants copy] : @[];
    _linkedParentJID = [linkedParentJID copy];
    _isCommunity = isCommunity;
    return self;
}

- (instancetype)initWithJID:(NSString *)jid
                       name:(NSString *)name
                phoneNumber:(NSString *)phoneNumber
                    isGroup:(BOOL)isGroup
                 avatarPath:(NSString *)avatarPath
              lastMessageID:(NSString *)lastMessageID
         lastMessagePreview:(NSString *)lastMessagePreview
     lastMessageTimestampMs:(int64_t)lastMessageTimestampMs
          lastMessageFromMe:(BOOL)lastMessageFromMe
          lastMessageStatus:(WAMessageStatus)lastMessageStatus
                unreadCount:(NSInteger)unreadCount
                     pinned:(BOOL)pinned
                      muted:(BOOL)muted
                   archived:(BOOL)archived
                  draftText:(NSString *)draftText
               presenceText:(NSString *)presenceText {
    return [self initWithJID:jid name:name phoneNumber:phoneNumber isGroup:isGroup
                  avatarPath:avatarPath lastMessageID:lastMessageID
          lastMessagePreview:lastMessagePreview lastMessageTimestampMs:lastMessageTimestampMs
           lastMessageFromMe:lastMessageFromMe lastMessageStatus:lastMessageStatus
       lastMessageSenderName:nil lastMessageKind:WAMessageKindText
                 unreadCount:unreadCount pinned:pinned muted:muted archived:archived
                    favorite:NO draftText:draftText presenceText:presenceText
                       topic:nil participants:nil linkedParentJID:nil isCommunity:NO];
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

- (NSString *)displayTitle {
    if (_name.length) return _name;
    if (_phoneNumber.length) return _phoneNumber;
    NSString *formatted = WAFormatPhoneFromJID(_jid);
    return formatted.length ? formatted : _jid;
}

- (NSString * _Nullable)participantSummaryText {
    if (!_participants.count) return nil;
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:_participants.count];
    BOOL hasYou = NO;
    for (WAGroupParticipant *p in _participants) {
        NSString *label = p.name;
        if (!label.length) {
            if (p.phone.length) {
                label = [p.phone hasPrefix:@"+"] ? p.phone : [@"+" stringByAppendingString:p.phone];
            } else {
                label = WAFormatPhoneFromJID(p.jid) ?: p.jid;
            }
        }
        if (!label.length) continue;
        if ([label isEqualToString:@"You"]) {
            hasYou = YES;
            continue;
        }
        [names addObject:label];
    }
    if (hasYou) {
        [names addObject:@"You"];
    }
    return names.count ? [names componentsJoinedByString:@", "] : nil;
}

- (instancetype)chatByUpdatingUnreadCount:(NSInteger)unreadCount {
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:_lastMessagePreview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:_lastMessageStatus
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:_lastMessageKind
                           unreadCount:unreadCount pinned:_pinned muted:_muted archived:_archived
                              favorite:_favorite draftText:_draftText presenceText:_presenceText
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingPinned:(BOOL)pinned {
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:_lastMessagePreview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:_lastMessageStatus
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:_lastMessageKind
                           unreadCount:_unreadCount pinned:pinned muted:_muted archived:_archived
                              favorite:_favorite draftText:_draftText presenceText:_presenceText
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingMuted:(BOOL)muted {
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:_lastMessagePreview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:_lastMessageStatus
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:_lastMessageKind
                           unreadCount:_unreadCount pinned:_pinned muted:muted archived:_archived
                              favorite:_favorite draftText:_draftText presenceText:_presenceText
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingArchived:(BOOL)archived {
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:_lastMessagePreview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:_lastMessageStatus
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:_lastMessageKind
                           unreadCount:_unreadCount pinned:_pinned muted:_muted archived:archived
                              favorite:_favorite draftText:_draftText presenceText:_presenceText
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingFavorite:(BOOL)favorite {
    if (_favorite == favorite) return self;
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:_lastMessagePreview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:_lastMessageStatus
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:_lastMessageKind
                           unreadCount:_unreadCount pinned:_pinned muted:_muted archived:_archived
                              favorite:favorite draftText:_draftText presenceText:_presenceText
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingAvatarPath:(NSString *)avatarPath {
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:_lastMessagePreview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:_lastMessageStatus
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:_lastMessageKind
                           unreadCount:_unreadCount pinned:_pinned muted:_muted archived:_archived
                              favorite:_favorite draftText:_draftText presenceText:_presenceText
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingDraftText:(NSString *)draftText {
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:_lastMessagePreview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:_lastMessageStatus
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:_lastMessageKind
                           unreadCount:_unreadCount pinned:_pinned muted:_muted archived:_archived
                              favorite:_favorite draftText:draftText.length ? draftText : nil
                          presenceText:_presenceText topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingPresenceText:(NSString *)presenceText {
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:_lastMessagePreview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:_lastMessageStatus
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:_lastMessageKind
                           unreadCount:_unreadCount pinned:_pinned muted:_muted archived:_archived
                              favorite:_favorite draftText:_draftText
                          presenceText:presenceText.length ? presenceText : nil
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingLastMessage:(WAMessage *)message incrementUnread:(BOOL)incrementUnread {
    NSInteger nextUnread = incrementUnread ? (_unreadCount + 1) : _unreadCount;
    BOOL shouldUpdateLast = (message.timestampMs >= _lastMessageTimestampMs) ||
                            !_lastMessageID.length ||
                            [_lastMessageID isEqualToString:message.msgID] ||
                            (message.localReqID.length && [_lastMessageID isEqualToString:message.localReqID]);
    NSString *lastID = shouldUpdateLast ? message.msgID : _lastMessageID;
    NSString *lastPreview = shouldUpdateLast ? message.displayPreviewText : _lastMessagePreview;
    int64_t lastTs = shouldUpdateLast ? message.timestampMs : _lastMessageTimestampMs;
    BOOL lastFromMe = shouldUpdateLast ? message.fromMe : _lastMessageFromMe;
    WAMessageStatus lastStatus = shouldUpdateLast ? message.status : _lastMessageStatus;
    NSString *lastSenderName = shouldUpdateLast
        ? ((_isGroup && !message.fromMe && message.senderName.length) ? message.senderName : nil)
        : _lastMessageSenderName;
    WAMessageKind lastKind = shouldUpdateLast ? message.kind : _lastMessageKind;
    if (shouldUpdateLast && _lastMessageID.length && [_lastMessageID isEqualToString:message.msgID]) {
        if (WAStatusRank(_lastMessageStatus) > WAStatusRank(lastStatus)) {
            lastStatus = _lastMessageStatus;
        }
    }
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:lastID
                    lastMessagePreview:lastPreview lastMessageTimestampMs:lastTs
                     lastMessageFromMe:lastFromMe lastMessageStatus:lastStatus
                 lastMessageSenderName:lastSenderName lastMessageKind:lastKind
                           unreadCount:nextUnread pinned:_pinned muted:_muted archived:_archived
                              favorite:_favorite draftText:_draftText presenceText:_presenceText
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingLastMessageStatus:(WAMessageStatus)status forMsgID:(NSString *)msgID {
    if (!msgID.length || ![_lastMessageID isEqualToString:msgID]) return self;
    if (_lastMessageStatus == status) return self;
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:_lastMessagePreview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:status
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:_lastMessageKind
                           unreadCount:_unreadCount pinned:_pinned muted:_muted archived:_archived
                              favorite:_favorite draftText:_draftText presenceText:_presenceText
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

- (instancetype)chatByUpdatingLastMessagePreview:(NSString *)preview
                                            kind:(WAMessageKind)kind
                                        forMsgID:(NSString *)msgID {
    if (!msgID.length || ![_lastMessageID isEqualToString:msgID]) return self;
    return [[WAChat alloc] initWithJID:_jid name:_name phoneNumber:_phoneNumber isGroup:_isGroup
                            avatarPath:_avatarPath lastMessageID:_lastMessageID
                    lastMessagePreview:preview lastMessageTimestampMs:_lastMessageTimestampMs
                     lastMessageFromMe:_lastMessageFromMe lastMessageStatus:_lastMessageStatus
                 lastMessageSenderName:_lastMessageSenderName lastMessageKind:kind
                           unreadCount:_unreadCount pinned:_pinned muted:_muted archived:_archived
                              favorite:_favorite draftText:_draftText presenceText:_presenceText
                                 topic:_topic participants:_participants
                       linkedParentJID:_linkedParentJID isCommunity:_isCommunity];
}

@end

#pragma mark - WAPartialChat

@implementation WAPartialChat

- (instancetype)initWithChat:(WAChat *)chat presentFields:(WAChatFieldMask)presentFields {
    if (!(self = [super init])) return nil;
    _chat = chat;
    _presentFields = presentFields;
    return self;
}

- (NSString *)jid {
    return _chat.jid;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

@end

#pragma mark - WASearchHit

@implementation WASearchHit

- (instancetype)initWithChatJID:(NSString *)chatJID
                       chatName:(NSString *)chatName
                          msgID:(NSString *)msgID
                        snippet:(NSString *)snippet
                    timestampMs:(int64_t)timestampMs {
    if (!(self = [super init])) return nil;
    _chatJID = [chatJID ?: @"" copy];
    _chatName = [chatName ?: @"" copy];
    _msgID = [msgID ?: @"" copy];
    _snippet = [snippet ?: @"" copy];
    _timestampMs = timestampMs;
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

@end

#pragma mark - JID, Rank & Time Formatting Helpers

BOOL WAIsGroupJID(NSString *jid) {
    if (!jid.length) return NO;
    return [jid hasSuffix:@"@g.us"] || [jid hasSuffix:@"@broadcast"];
}

NSString * _Nullable WAFormatPhoneFromJID(NSString *jid) {
    if (!jid.length) return nil;
    NSString *lower = jid.lowercaseString;
    if ([lower hasSuffix:@"@lid"] || [lower hasSuffix:@"@hosted.lid"]) return nil;
    NSString *user = jid;
    NSRange atRange = [user rangeOfString:@"@"];
    if (atRange.location != NSNotFound) {
        user = [user substringToIndex:atRange.location];
    }
    NSRange colonRange = [user rangeOfString:@":"];
    if (colonRange.location != NSNotFound) {
        user = [user substringToIndex:colonRange.location];
    }
    if (!user.length || WAIsGroupJID(jid)) return user;

    const char *raw = user.UTF8String;
    if (!raw) return user;
    size_t len = strlen(raw);
    for (size_t i = 0; i < len; i++) {
        if (!isdigit((unsigned char)raw[i])) return user;
    }
    if (len < 7) return user;

    if (len == 11 && raw[0] == '1') {
        return [NSString stringWithFormat:@"+1 (%c%c%c) %c%c%c-%c%c%c%c",
                raw[1], raw[2], raw[3], raw[4], raw[5], raw[6],
                raw[7], raw[8], raw[9], raw[10]];
    }
    if (len == 13 && raw[0] == '5' && raw[1] == '5') {
        return [NSString stringWithFormat:@"+55 %c%c %c%c%c%c%c-%c%c%c%c",
                raw[2], raw[3], raw[4], raw[5], raw[6], raw[7], raw[8],
                raw[9], raw[10], raw[11], raw[12]];
    }
    if (len == 12 && raw[0] == '5' && raw[1] == '5') {
        return [NSString stringWithFormat:@"+55 %c%c %c%c%c%c-%c%c%c%c",
                raw[2], raw[3], raw[4], raw[5], raw[6], raw[7],
                raw[8], raw[9], raw[10], raw[11]];
    }
    NSMutableString *out = [NSMutableString stringWithCapacity:len + 4];
    [out appendString:@"+"];
    for (size_t i = 0; i < len; i++) {
        if (i == 2 || (i > 2 && ((len - i) == 4 || (len - i) == 8))) {
            [out appendString:@" "];
        }
        [out appendFormat:@"%c", raw[i]];
    }
    return out;
}

NSString *WAInitialsForName(NSString *name) {
    NSString *trimmed = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return @"?";
    NSArray<NSString *> *parts = [trimmed componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray<NSString *> *words = [NSMutableArray arrayWithCapacity:2];
    for (NSString *p in parts) {
        if (p.length) [words addObject:p];
    }
    if (!words.count) return @"?";
    NSString *firstWord = words.firstObject;
    NSRange r1 = [firstWord rangeOfComposedCharacterSequenceAtIndex:0];
    NSString *c1 = [[firstWord substringWithRange:r1] uppercaseString];
    if (words.count == 1) return c1;
    NSString *lastWord = words.lastObject;
    NSRange r2 = [lastWord rangeOfComposedCharacterSequenceAtIndex:0];
    NSString *c2 = [[lastWord substringWithRange:r2] uppercaseString];
    return [c1 stringByAppendingString:c2];
}

static time_t WADayStartForOffset(int dayOffset) {
    time_t now = time(NULL);
    struct tm t;
    localtime_r(&now, &t);
    t.tm_hour = 0;
    t.tm_min = 0;
    t.tm_sec = 0;
    t.tm_mday += dayOffset;
    t.tm_isdst = -1;
    return mktime(&t);
}

NSString *WAFormatMessageTimeMs(int64_t timestampMs) {
    if (timestampMs <= 0) return @"";
    time_t secs = (time_t)(timestampMs / 1000);
    struct tm tmVal;
    if (!localtime_r(&secs, &tmVal)) return @"";
    char buf[8];
    snprintf(buf, sizeof(buf), "%02d:%02d", tmVal.tm_hour, tmVal.tm_min);
    return [NSString stringWithUTF8String:buf];
}

NSString *WAFormatChatTimestampMs(int64_t timestampMs) {
    if (timestampMs <= 0) return @"";
    time_t secs = (time_t)(timestampMs / 1000);
    struct tm tmVal;
    if (!localtime_r(&secs, &tmVal)) return @"";

    time_t todayStart = WADayStartForOffset(0);
    time_t tomorrowStart = WADayStartForOffset(1);
    if (secs >= todayStart && secs < tomorrowStart) {
        char buf[8];
        snprintf(buf, sizeof(buf), "%02d:%02d", tmVal.tm_hour, tmVal.tm_min);
        return [NSString stringWithUTF8String:buf];
    }
    time_t yesterdayStart = WADayStartForOffset(-1);
    if (secs >= yesterdayStart && secs < todayStart) {
        return @"Yesterday";
    }
    time_t weekStart = WADayStartForOffset(-6);
    if (secs >= weekStart && secs < todayStart) {
        static const char *kWeekdays[7] = {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
        int wd = (tmVal.tm_wday >= 0 && tmVal.tm_wday < 7) ? tmVal.tm_wday : 0;
        return [NSString stringWithUTF8String:kWeekdays[wd]];
    }
    char buf[16];
    snprintf(buf, sizeof(buf), "%02d/%02d/%02d",
             tmVal.tm_mday, tmVal.tm_mon + 1, (tmVal.tm_year + 1900) % 100);
    return [NSString stringWithUTF8String:buf];
}

NSString *WAFormatDateSeparatorMs(int64_t timestampMs) {
    if (timestampMs <= 0) return @"";
    time_t secs = (time_t)(timestampMs / 1000);
    struct tm tmVal;
    if (!localtime_r(&secs, &tmVal)) return @"";

    time_t todayStart = WADayStartForOffset(0);
    time_t tomorrowStart = WADayStartForOffset(1);
    if (secs >= todayStart && secs < tomorrowStart) return @"Today";
    time_t yesterdayStart = WADayStartForOffset(-1);
    if (secs >= yesterdayStart && secs < todayStart) return @"Yesterday";

    time_t now = time(NULL);
    struct tm nowTm;
    localtime_r(&now, &nowTm);

    static const char *kWeekdays[7] = {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
    static const char *kMonths[12] = {"Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                      "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
    int wd = (tmVal.tm_wday >= 0 && tmVal.tm_wday < 7) ? tmVal.tm_wday : 0;
    int mo = (tmVal.tm_mon >= 0 && tmVal.tm_mon < 12) ? tmVal.tm_mon : 0;
    char buf[32];
    if (tmVal.tm_year == nowTm.tm_year) {
        snprintf(buf, sizeof(buf), "%s, %s %d", kWeekdays[wd], kMonths[mo], tmVal.tm_mday);
    } else {
        snprintf(buf, sizeof(buf), "%s %d, %d", kMonths[mo], tmVal.tm_mday, tmVal.tm_year + 1900);
    }
    return [NSString stringWithUTF8String:buf];
}

int WAStatusRank(WAMessageStatus status) {
    switch (status) {
        case WAMessageStatusPending: return 0;
        case WAMessageStatusFailed: return 1;
        case WAMessageStatusSent: return 2;
        case WAMessageStatusDelivered: return 3;
        case WAMessageStatusRead: return 4;
        case WAMessageStatusPlayed: return 5;
    }
    return 0;
}

#pragma mark - Enum Conversions

WAMessageKind WAMessageKindFromString(NSString *str) {
    if (!str.length) return WAMessageKindText;
    NSString *lower = str.lowercaseString;
    if ([lower isEqualToString:@"text"]) return WAMessageKindText;
    if ([lower isEqualToString:@"image"] || [lower isEqualToString:@"photo"]) return WAMessageKindImage;
    if ([lower isEqualToString:@"video"]) return WAMessageKindVideo;
    if ([lower isEqualToString:@"ptt"] || [lower isEqualToString:@"voice"]) return WAMessageKindPTT;
    if ([lower isEqualToString:@"audio"]) return WAMessageKindAudio;
    if ([lower isEqualToString:@"sticker"]) return WAMessageKindSticker;
    if ([lower isEqualToString:@"document"] || [lower isEqualToString:@"file"]) return WAMessageKindDocument;
    if ([lower isEqualToString:@"system"]) return WAMessageKindSystem;
    if ([lower isEqualToString:@"revoked"] || [lower isEqualToString:@"deleted"]) return WAMessageKindRevoked;
    if ([lower isEqualToString:@"contact"] || [lower isEqualToString:@"contacts"]) return WAMessageKindContact;
    if ([lower isEqualToString:@"location"] || [lower isEqualToString:@"live_location"]) return WAMessageKindLocation;
    if ([lower isEqualToString:@"poll"]) return WAMessageKindPoll;
    return WAMessageKindText;
}

NSString *WAMessageKindToString(WAMessageKind kind) {
    switch (kind) {
        case WAMessageKindText: return @"text";
        case WAMessageKindImage: return @"image";
        case WAMessageKindVideo: return @"video";
        case WAMessageKindAudio: return @"audio";
        case WAMessageKindPTT: return @"ptt";
        case WAMessageKindSticker: return @"sticker";
        case WAMessageKindDocument: return @"document";
        case WAMessageKindSystem: return @"system";
        case WAMessageKindRevoked: return @"revoked";
        case WAMessageKindContact: return @"contact";
        case WAMessageKindLocation: return @"location";
        case WAMessageKindPoll: return @"poll";
    }
    return @"text";
}

WAMessageStatus WAMessageStatusFromString(NSString *str) {
    if (!str.length) return WAMessageStatusSent;
    NSString *lower = str.lowercaseString;
    if ([lower isEqualToString:@"pending"] || [lower isEqualToString:@"sending"]) return WAMessageStatusPending;
    if ([lower isEqualToString:@"sent"] || [lower isEqualToString:@"server_ack"]) return WAMessageStatusSent;
    if ([lower isEqualToString:@"delivered"] || [lower isEqualToString:@"delivery"]) return WAMessageStatusDelivered;
    if ([lower isEqualToString:@"read"] || [lower isEqualToString:@"seen"]) return WAMessageStatusRead;
    if ([lower isEqualToString:@"played"]) return WAMessageStatusPlayed;
    if ([lower isEqualToString:@"failed"] || [lower isEqualToString:@"error"]) return WAMessageStatusFailed;
    return WAMessageStatusSent;
}

NSString *WAMessageStatusToString(WAMessageStatus status) {
    switch (status) {
        case WAMessageStatusPending: return @"pending";
        case WAMessageStatusSent: return @"sent";
        case WAMessageStatusDelivered: return @"delivered";
        case WAMessageStatusRead: return @"read";
        case WAMessageStatusPlayed: return @"played";
        case WAMessageStatusFailed: return @"failed";
    }
    return @"sent";
}

WAConnectionState WAConnectionStateFromString(NSString *str) {
    if (!str.length) return WAConnectionDisconnected;
    NSString *lower = str.lowercaseString;
    if ([lower isEqualToString:@"connecting"]) return WAConnectionConnecting;
    if ([lower isEqualToString:@"qr"] || [lower isEqualToString:@"pairing"]) return WAConnectionQR;
    if ([lower isEqualToString:@"connected"] || [lower isEqualToString:@"ready"]) return WAConnectionConnected;
    if ([lower isEqualToString:@"logged_out"] || [lower isEqualToString:@"loggedout"]) return WAConnectionLoggedOut;
    if ([lower isEqualToString:@"stream_replaced"] || [lower isEqualToString:@"streamreplaced"]) {
        return WAConnectionStreamReplaced;
    }
    return WAConnectionDisconnected;
}

NSString *WAConnectionStateToString(WAConnectionState state) {
    switch (state) {
        case WAConnectionDisconnected: return @"disconnected";
        case WAConnectionConnecting: return @"connecting";
        case WAConnectionQR: return @"qr";
        case WAConnectionConnected: return @"connected";
        case WAConnectionLoggedOut: return @"logged_out";
        case WAConnectionStreamReplaced: return @"stream_replaced";
    }
    return @"disconnected";
}
