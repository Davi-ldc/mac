// Immutable WhatsApp group participant, contact, call log, status models, and mc_json wire parsers.
#import "data/model.h"

#import "mc_json.h"

#include <time.h>

static inline BOOL WADictHasKey(NSDictionary *dict, NSString *key) {
    id val = dict[key];
    return val != nil && val != NSNull.null;
}

static NSString * _Nullable WADictNonEmptyStringAlt(NSDictionary *dict, NSString *k1, NSString *k2) {
    return MCJSONNonEmptyStringForKey(dict, k1) ?: MCJSONNonEmptyStringForKey(dict, k2);
}

static int64_t WADictInt64Alt(NSDictionary *dict, NSString *k1, NSString *k2) {
    if (WADictHasKey(dict, k1)) return MCJSONInt64ForKey(dict, k1, 0);
    return MCJSONInt64ForKey(dict, k2, 0);
}

static BOOL WADictBoolAlt(NSDictionary *dict, NSString *k1, NSString *k2) {
    if (WADictHasKey(dict, k1)) return MCJSONBoolForKey(dict, k1, NO);
    return MCJSONBoolForKey(dict, k2, NO);
}

static inline BOOL WAEqualOptStrings(NSString * _Nullable a, NSString * _Nullable b) {
    return (a == b) || (a && b && [a isEqualToString:b]);
}

#pragma mark - WAGroupParticipant

@implementation WAGroupParticipant

- (instancetype)initWithJID:(NSString *)jid
                       name:(NSString *)name
                      phone:(NSString *)phone
                    isAdmin:(BOOL)isAdmin {
    if (!(self = [super init])) return nil;
    _jid = [jid ?: @"" copy];
    _name = [name copy];
    _phone = [phone copy];
    _isAdmin = isAdmin;
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:[WAGroupParticipant class]]) return NO;
    WAGroupParticipant *other = (WAGroupParticipant *)object;
    return [_jid isEqualToString:other->_jid] &&
           WAEqualOptStrings(_name, other->_name) &&
           WAEqualOptStrings(_phone, other->_phone) &&
           _isAdmin == other->_isAdmin;
}

- (NSUInteger)hash {
    return _jid.hash ^ (_name.hash * 31u) ^ (_isAdmin ? 1u : 0u);
}

@end

#pragma mark - WAContactItem

@implementation WAContactItem

- (instancetype)initWithJID:(NSString *)jid
                       name:(NSString *)name
                      phone:(NSString *)phone {
    if (!(self = [super init])) return nil;
    _jid = [jid ?: @"" copy];
    _name = [name ?: @"" copy];
    _phone = [phone copy];
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:[WAContactItem class]]) return NO;
    WAContactItem *other = (WAContactItem *)object;
    return [_jid isEqualToString:other->_jid] &&
           [_name isEqualToString:other->_name] &&
           WAEqualOptStrings(_phone, other->_phone);
}

- (NSUInteger)hash {
    return _jid.hash ^ (_name.hash * 31u);
}

@end

#pragma mark - WACallRecord

@implementation WACallRecord

- (instancetype)initWithCallID:(NSString *)callID
                     callerJID:(NSString *)callerJID
                    callerName:(NSString *)callerName
                       isVideo:(BOOL)isVideo
                       isGroup:(BOOL)isGroup
                   timestampMs:(int64_t)timestampMs {
    if (!(self = [super init])) return nil;
    _callID = [callID ?: @"" copy];
    _callerJID = [callerJID ?: @"" copy];
    _callerName = [callerName copy];
    _isVideo = isVideo;
    _isGroup = isGroup;
    _timestampMs = timestampMs;
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:[WACallRecord class]]) return NO;
    WACallRecord *other = (WACallRecord *)object;
    return [_callID isEqualToString:other->_callID] &&
           [_callerJID isEqualToString:other->_callerJID] &&
           WAEqualOptStrings(_callerName, other->_callerName) &&
           _isVideo == other->_isVideo &&
           _isGroup == other->_isGroup &&
           _timestampMs == other->_timestampMs;
}

- (NSUInteger)hash {
    return _callID.hash ^ (_callerJID.hash * 31u);
}

@end

#pragma mark - WAStatusUpdate

@implementation WAStatusUpdate

- (instancetype)initWithStatusID:(NSString *)statusID
                       senderJID:(NSString *)senderJID
                      senderName:(NSString *)senderName
                            text:(NSString *)text
                     timestampMs:(int64_t)timestampMs
                          viewed:(BOOL)viewed {
    if (!(self = [super init])) return nil;
    _statusID = [statusID ?: @"" copy];
    _senderJID = [senderJID ?: @"" copy];
    _senderName = [senderName copy];
    _text = [text copy];
    _timestampMs = timestampMs;
    _viewed = viewed;
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

- (instancetype)statusByMarkingViewed:(BOOL)viewed {
    if (_viewed == viewed) return self;
    return [[WAStatusUpdate alloc] initWithStatusID:_statusID
                                          senderJID:_senderJID
                                         senderName:_senderName
                                               text:_text
                                        timestampMs:_timestampMs
                                             viewed:viewed];
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:[WAStatusUpdate class]]) return NO;
    WAStatusUpdate *other = (WAStatusUpdate *)object;
    return [_statusID isEqualToString:other->_statusID] &&
           [_senderJID isEqualToString:other->_senderJID] &&
           WAEqualOptStrings(_senderName, other->_senderName) &&
           WAEqualOptStrings(_text, other->_text) &&
           _timestampMs == other->_timestampMs &&
           _viewed == other->_viewed;
}

- (NSUInteger)hash {
    return _statusID.hash ^ (_senderJID.hash * 31u);
}

@end

#pragma mark - WAStickerItem

@implementation WAStickerItem

- (instancetype)initWithStickerID:(NSString *)stickerID
                       directPath:(NSString *)directPath
                      mediaKeyB64:(NSString *)mediaKeyB64
                 fileEncSha256B64:(NSString *)fileEncSha256B64
                    fileSha256B64:(NSString *)fileSha256B64
                       fileLength:(uint64_t)fileLength
                         mimeType:(NSString *)mimeType
                            width:(int32_t)width
                           height:(int32_t)height
                       isAnimated:(BOOL)isAnimated
                         favorite:(BOOL)favorite
                        localPath:(NSString *)localPath
                       lastUsedMs:(int64_t)lastUsedMs {
    if (!(self = [super init])) return nil;
    _stickerID = [stickerID ?: @"" copy];
    _directPath = [directPath copy];
    _mediaKeyB64 = [mediaKeyB64 copy];
    _fileEncSha256B64 = [fileEncSha256B64 copy];
    _fileSha256B64 = [fileSha256B64 copy];
    _fileLength = fileLength;
    _mimeType = [mimeType copy];
    _width = width;
    _height = height;
    _isAnimated = isAnimated;
    _favorite = favorite;
    _localPath = [localPath copy];
    _lastUsedMs = lastUsedMs;
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

- (instancetype)stickerByUpdatingFavorite:(BOOL)favorite {
    if (_favorite == favorite) return self;
    return [[WAStickerItem alloc] initWithStickerID:_stickerID
                                         directPath:_directPath
                                        mediaKeyB64:_mediaKeyB64
                                   fileEncSha256B64:_fileEncSha256B64
                                      fileSha256B64:_fileSha256B64
                                         fileLength:_fileLength
                                           mimeType:_mimeType
                                              width:_width
                                             height:_height
                                         isAnimated:_isAnimated
                                           favorite:favorite
                                          localPath:_localPath
                                         lastUsedMs:_lastUsedMs];
}

- (instancetype)stickerByUpdatingLocalPath:(NSString *)localPath {
    if (WAEqualOptStrings(_localPath, localPath)) return self;
    return [[WAStickerItem alloc] initWithStickerID:_stickerID
                                         directPath:_directPath
                                        mediaKeyB64:_mediaKeyB64
                                   fileEncSha256B64:_fileEncSha256B64
                                      fileSha256B64:_fileSha256B64
                                         fileLength:_fileLength
                                           mimeType:_mimeType
                                              width:_width
                                             height:_height
                                         isAnimated:_isAnimated
                                           favorite:_favorite
                                          localPath:localPath
                                         lastUsedMs:_lastUsedMs];
}

- (instancetype)stickerByUpdatingLastUsedMs:(int64_t)lastUsedMs {
    if (_lastUsedMs == lastUsedMs) return self;
    return [[WAStickerItem alloc] initWithStickerID:_stickerID
                                         directPath:_directPath
                                        mediaKeyB64:_mediaKeyB64
                                   fileEncSha256B64:_fileEncSha256B64
                                      fileSha256B64:_fileSha256B64
                                         fileLength:_fileLength
                                           mimeType:_mimeType
                                              width:_width
                                             height:_height
                                         isAnimated:_isAnimated
                                           favorite:_favorite
                                          localPath:_localPath
                                         lastUsedMs:lastUsedMs];
}

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:[WAStickerItem class]]) return NO;
    WAStickerItem *other = (WAStickerItem *)object;
    return [_stickerID isEqualToString:other->_stickerID] &&
           _favorite == other->_favorite &&
           _isAnimated == other->_isAnimated &&
           _lastUsedMs == other->_lastUsedMs &&
           WAEqualOptStrings(_localPath, other->_localPath) &&
           WAEqualOptStrings(_directPath, other->_directPath);
}

- (NSUInteger)hash {
    return _stickerID.hash ^ (_favorite ? 1u : 0u);
}

@end

#pragma mark - Rich Message Payloads

@implementation WASharedContactItem

- (instancetype)initWithDisplayName:(NSString *)displayName
                             phones:(NSArray<NSString *> *)phones
                               waid:(NSString *)waid
                              email:(NSString *)email
                       organization:(NSString *)organization
                              vcard:(NSString *)vcard {
    if (!(self = [super init])) return nil;
    _displayName = [displayName ?: @"" copy];
    _phones = phones ? [phones copy] : @[];
    _waid = [waid copy];
    _email = [email copy];
    _organization = [organization copy];
    _vcard = [vcard copy];
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

- (NSString *)primaryPhone {
    if (_phones.count && _phones.firstObject.length) return _phones.firstObject;
    if (_waid.length) return _waid;
    return nil;
}

@end

@implementation WALocationPayload

- (instancetype)initWithLatitude:(double)latitude
                       longitude:(double)longitude
                            name:(NSString *)name
                         address:(NSString *)address
                             url:(NSString *)url
                          isLive:(BOOL)isLive {
    if (!(self = [super init])) return nil;
    _latitude = latitude;
    _longitude = longitude;
    _name = [name copy];
    _address = [address copy];
    _url = [url copy];
    _isLive = isLive;
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

@end

@implementation WAPollPayload

- (instancetype)initWithQuestion:(NSString *)question
                         options:(NSArray<NSString *> *)options
                 selectableCount:(NSInteger)selectableCount {
    if (!(self = [super init])) return nil;
    _question = [question ?: @"" copy];
    _options = options ? [options copy] : @[];
    _selectableCount = selectableCount;
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

@end

@implementation WALinkPreviewPayload

- (instancetype)initWithURL:(NSString *)url
                      title:(NSString *)title
            descriptionText:(NSString *)descriptionText {
    if (!(self = [super init])) return nil;
    _url = [url copy];
    _title = [title copy];
    _descriptionText = [descriptionText copy];
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

@end

#pragma mark - Extras Wire Parsers & Participant JSON Codec

WAGroupParticipant *WAParseGroupParticipantFromDict(NSDictionary *dict) {
    NSDictionary *d = MCJSONDict(dict);
    if (!d) return nil;
    NSString *jid = MCJSONNonEmptyStringForKey(d, @"jid");
    if (!jid.length) return nil;
    NSString *name = MCJSONNonEmptyStringForKey(d, @"name");
    NSString *phone = MCJSONNonEmptyStringForKey(d, @"phone");
    BOOL isAdmin = WADictBoolAlt(d, @"is_admin", @"isAdmin");
    return [[WAGroupParticipant alloc] initWithJID:jid name:name phone:phone isAdmin:isAdmin];
}

NSArray<WAGroupParticipant *> *WAParseGroupParticipantsFromArray(NSArray * _Nullable array) {
    NSArray *arr = MCJSONArray(array);
    if (!arr.count) return @[];
    NSMutableArray<WAGroupParticipant *> *out = [NSMutableArray arrayWithCapacity:arr.count];
    for (id item in arr) {
        NSDictionary *d = MCJSONDict(item);
        if (!d) continue;
        WAGroupParticipant *p = WAParseGroupParticipantFromDict(d);
        if (p) [out addObject:p];
    }
    return out;
}

NSString * _Nullable WASerializeGroupParticipantsJSON(NSArray<WAGroupParticipant *> * _Nullable participants) {
    if (!participants.count) return nil;
    NSMutableArray<NSDictionary<NSString *, id> *> *arr = [NSMutableArray arrayWithCapacity:participants.count];
    for (WAGroupParticipant *p in participants) {
        if (!p.jid.length) continue;
        NSMutableDictionary<NSString *, id> *entry = [NSMutableDictionary dictionaryWithCapacity:4];
        entry[@"jid"] = p.jid;
        if (p.name.length) entry[@"name"] = p.name;
        if (p.phone.length) entry[@"phone"] = p.phone;
        if (p.isAdmin) entry[@"is_admin"] = @YES;
        [arr addObject:entry];
    }
    if (!arr.count) return nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:arr options:0 error:nil];
    if (!data.length) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSArray<WAGroupParticipant *> *WADeserializeGroupParticipantsJSON(NSString * _Nullable jsonString) {
    if (!jsonString.length) return @[];
    NSData *data = [jsonString dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return @[];
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return WAParseGroupParticipantsFromArray(MCJSONArray(parsed));
}

WAContactItem *WAParseContactItemFromDict(NSDictionary *dict) {
    NSDictionary *d = MCJSONDict(dict);
    if (!d) return nil;
    NSString *jid = MCJSONNonEmptyStringForKey(d, @"jid");
    if (!jid.length) return nil;
    NSString *name = MCJSONNonEmptyStringForKey(d, @"name") ?: @"";
    NSString *phone = MCJSONNonEmptyStringForKey(d, @"phone");
    return [[WAContactItem alloc] initWithJID:jid name:name phone:phone];
}

WACallRecord *WAParseCallRecordFromDict(NSDictionary *dict) {
    NSDictionary *d = MCJSONDict(dict);
    if (!d) return nil;
    NSString *callID = WADictNonEmptyStringAlt(d, @"call_id", @"callID");
    NSString *callerJID = WADictNonEmptyStringAlt(d, @"caller_jid", @"callerJID");
    if (!callID.length || !callerJID.length) return nil;
    NSString *callerName = WADictNonEmptyStringAlt(d, @"caller_name", @"callerName");
    BOOL isVideo = WADictBoolAlt(d, @"is_video", @"isVideo");
    BOOL isGroup = WADictBoolAlt(d, @"is_group", @"isGroup");
    int64_t tsMs = WADictInt64Alt(d, @"ts_ms", @"timestamp_ms");
    if (tsMs == 0) tsMs = MCJSONInt64ForKey(d, @"timestampMs", 0);
    if (tsMs > 0 && tsMs < 100000000000LL) tsMs *= 1000;
    return [[WACallRecord alloc] initWithCallID:callID
                                      callerJID:callerJID
                                     callerName:callerName
                                        isVideo:isVideo
                                        isGroup:isGroup
                                    timestampMs:tsMs];
}

WAStatusUpdate *WAParseStatusUpdateFromDict(NSDictionary *dict) {
    NSDictionary *d = MCJSONDict(dict);
    if (!d) return nil;
    NSString *statusID = WADictNonEmptyStringAlt(d, @"status_id", @"statusID");
    NSString *senderJID = WADictNonEmptyStringAlt(d, @"sender_jid", @"senderJID");
    if (!statusID.length || !senderJID.length) return nil;
    NSString *senderName = WADictNonEmptyStringAlt(d, @"sender_name", @"senderName");
    NSString *text = MCJSONNonEmptyStringForKey(d, @"text");
    int64_t tsMs = WADictInt64Alt(d, @"ts_ms", @"timestamp_ms");
    if (tsMs == 0) tsMs = MCJSONInt64ForKey(d, @"timestampMs", 0);
    if (tsMs > 0 && tsMs < 100000000000LL) tsMs *= 1000;
    BOOL viewed = MCJSONBoolForKey(d, @"viewed", NO);
    return [[WAStatusUpdate alloc] initWithStatusID:statusID
                                          senderJID:senderJID
                                         senderName:senderName
                                               text:text
                                        timestampMs:tsMs
                                             viewed:viewed];
}

WAStickerItem *WAParseStickerItemFromDict(NSDictionary *dict) {
    NSDictionary *d = MCJSONDict(dict);
    if (!d) return nil;
    NSString *encSha = WADictNonEmptyStringAlt(d, @"file_enc_sha256_b64", @"fileEncSha256B64");
    NSString *sha = WADictNonEmptyStringAlt(d, @"file_sha256_b64", @"fileSha256B64");
    NSString *stickerID = WADictNonEmptyStringAlt(d, @"sticker_id", @"stickerID") ?: (encSha ?: sha);
    if (!stickerID.length) return nil;
    NSString *directPath = WADictNonEmptyStringAlt(d, @"direct_path", @"directPath");
    NSString *mediaKey = WADictNonEmptyStringAlt(d, @"media_key_b64", @"mediaKeyB64");
    int64_t rawLen = WADictInt64Alt(d, @"file_len", @"file_length");
    if (rawLen == 0) rawLen = MCJSONInt64ForKey(d, @"fileLength", 0);
    uint64_t fileLen = (uint64_t)MAX((int64_t)0, rawLen);
    NSString *mime = WADictNonEmptyStringAlt(d, @"mime", @"mime_type") ?: @"image/webp";
    int32_t width = (int32_t)MCJSONInt64ForKey(d, @"width", 0);
    int32_t height = (int32_t)MCJSONInt64ForKey(d, @"height", 0);
    BOOL isAnimated = WADictBoolAlt(d, @"is_animated", @"isAnimated");
    BOOL favorite = MCJSONBoolForKey(d, @"favorite", NO);
    NSString *localPath = WADictNonEmptyStringAlt(d, @"local_path", @"localPath");
    int64_t lastUsedMs = WADictInt64Alt(d, @"last_used_ms", @"lastUsedMs");
    if (lastUsedMs > 0 && lastUsedMs < 100000000000LL) lastUsedMs *= 1000;
    return [[WAStickerItem alloc] initWithStickerID:stickerID
                                         directPath:directPath
                                        mediaKeyB64:mediaKey
                                   fileEncSha256B64:encSha
                                      fileSha256B64:sha
                                         fileLength:fileLen
                                           mimeType:mime
                                              width:width
                                             height:height
                                         isAnimated:isAnimated
                                           favorite:favorite
                                          localPath:localPath
                                         lastUsedMs:lastUsedMs];
}

WAStickerItem *WAStickerItemFromMessage(WAMessage *message) {
    if (!message || message.kind != WAMessageKindSticker || !message.media) return nil;
    WAMediaDescriptor *m = message.media;
    NSString *stickerID = m.fileEncSha256B64.length ? m.fileEncSha256B64
                        : (m.fileSha256B64.length ? m.fileSha256B64 : message.msgID);
    if (!stickerID.length) return nil;
    if (!m.directPath.length && !m.localPath.length) return nil;
    return [[WAStickerItem alloc] initWithStickerID:stickerID
                                         directPath:m.directPath
                                        mediaKeyB64:m.mediaKeyB64
                                   fileEncSha256B64:m.fileEncSha256B64
                                      fileSha256B64:m.fileSha256B64
                                         fileLength:m.fileLength
                                           mimeType:m.mimeType.length ? m.mimeType : @"image/webp"
                                              width:m.width > 0 ? m.width : 512
                                             height:m.height > 0 ? m.height : 512
                                         isAnimated:m.isAnimated
                                           favorite:NO
                                          localPath:m.localPath
                                         lastUsedMs:message.timestampMs];
}

static NSDictionary * _Nullable WAParseExtraJSONDict(NSString * _Nullable extraJSON) {
    if (!extraJSON.length) return nil;
    NSData *data = [extraJSON dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return MCJSONDict(parsed);
}

NSArray<WASharedContactItem *> *WAParseSharedContactsFromExtraJSON(NSString * _Nullable extraJSON) {
    NSDictionary *d = WAParseExtraJSONDict(extraJSON);
    if (!d) return @[];
    NSArray *raw = MCJSONArrayForKey(d, @"contacts");
    if (!raw.count) return @[];
    NSMutableArray<WASharedContactItem *> *out = [NSMutableArray arrayWithCapacity:raw.count];
    for (id item in raw) {
        NSDictionary *cd = MCJSONDict(item);
        if (!cd) continue;
        NSString *name = WADictNonEmptyStringAlt(cd, @"display_name", @"displayName") ?: @"Contact";
        NSArray<NSString *> *phones = MCJSONStringArrayForKey(cd, @"phones") ?: @[];
        NSString *waid = MCJSONNonEmptyStringForKey(cd, @"waid");
        NSString *email = MCJSONNonEmptyStringForKey(cd, @"email");
        NSString *org = WADictNonEmptyStringAlt(cd, @"org", @"organization");
        NSString *vcard = MCJSONNonEmptyStringForKey(cd, @"vcard");
        [out addObject:[[WASharedContactItem alloc] initWithDisplayName:name
                                                                 phones:phones
                                                                   waid:waid
                                                                  email:email
                                                           organization:org
                                                                  vcard:vcard]];
    }
    return out;
}

WALocationPayload *WAParseLocationFromExtraJSON(NSString * _Nullable extraJSON) {
    NSDictionary *d = WAParseExtraJSONDict(extraJSON);
    if (!d) return nil;
    NSNumber *latNum = MCJSONNumberForKey(d, @"lat");
    NSNumber *lngNum = MCJSONNumberForKey(d, @"lng");
    if (!latNum && !lngNum) return nil;
    double lat = latNum.doubleValue;
    double lng = lngNum.doubleValue;
    NSString *name = MCJSONNonEmptyStringForKey(d, @"loc_name");
    NSString *address = MCJSONNonEmptyStringForKey(d, @"loc_address");
    NSString *url = MCJSONNonEmptyStringForKey(d, @"loc_url");
    BOOL isLive = MCJSONBoolForKey(d, @"loc_live", NO);
    return [[WALocationPayload alloc] initWithLatitude:lat
                                             longitude:lng
                                                  name:name
                                               address:address
                                                   url:url
                                                isLive:isLive];
}

WAPollPayload *WAParsePollFromExtraJSON(NSString * _Nullable extraJSON) {
    NSDictionary *d = WAParseExtraJSONDict(extraJSON);
    if (!d) return nil;
    NSString *question = MCJSONNonEmptyStringForKey(d, @"poll_name");
    NSArray<NSString *> *options = MCJSONStringArrayForKey(d, @"poll_options") ?: @[];
    if (!question.length && !options.count) return nil;
    NSInteger selectable = (NSInteger)MCJSONInt64ForKey(d, @"poll_selectable", 1);
    return [[WAPollPayload alloc] initWithQuestion:question ?: @"Poll"
                                           options:options
                                   selectableCount:selectable];
}

WALinkPreviewPayload *WAParseLinkPreviewFromExtraJSON(NSString * _Nullable extraJSON) {
    NSDictionary *d = WAParseExtraJSONDict(extraJSON);
    if (!d) return nil;
    NSString *url = MCJSONNonEmptyStringForKey(d, @"link_url");
    NSString *title = MCJSONNonEmptyStringForKey(d, @"link_title");
    NSString *desc = MCJSONNonEmptyStringForKey(d, @"link_desc");
    if (!title.length && !desc.length) return nil;
    return [[WALinkPreviewPayload alloc] initWithURL:url title:title descriptionText:desc];
}

#pragma mark - Core Wire JSON Parsers

static NSData * _Nullable WAParseWaveformField(id _Nullable raw) {
    NSString *b64 = MCJSONNonEmptyString(raw);
    if (b64) {
        return [[NSData alloc] initWithBase64EncodedString:b64
                                                   options:NSDataBase64DecodingIgnoreUnknownCharacters];
    }
    NSArray *arr = MCJSONArray(raw);
    if (arr.count) {
        NSMutableData *data = [NSMutableData dataWithCapacity:arr.count];
        for (id item in arr) {
            NSInteger v = MCJSONInt(item, 0);
            if (v < 0) v = 0;
            if (v > 100) v = 100;
            uint8_t byte = (uint8_t)v;
            [data appendBytes:&byte length:1];
        }
        return data;
    }
    return nil;
}

WAMediaDescriptor *WAParseMediaFromDict(NSDictionary *dict) {
    NSDictionary *d = MCJSONDict(dict);
    if (!d.count) return nil;

    NSString *mediaType = WADictNonEmptyStringAlt(d, @"media_type", @"mediaType") ?: MCJSONNonEmptyStringForKey(d, @"type");
    NSString *mimeType = WADictNonEmptyStringAlt(d, @"mime", @"mime_type") ?: MCJSONNonEmptyStringForKey(d, @"mimeType");
    NSString *directPath = WADictNonEmptyStringAlt(d, @"direct_path", @"directPath");
    NSString *mediaKey = WADictNonEmptyStringAlt(d, @"media_key_b64", @"media_key") ?: MCJSONNonEmptyStringForKey(d, @"mediaKeyB64");
    NSString *encSha = WADictNonEmptyStringAlt(d, @"file_enc_sha256_b64", @"file_enc_sha256") ?: MCJSONNonEmptyStringForKey(d, @"fileEncSha256B64");
    NSString *sha = WADictNonEmptyStringAlt(d, @"file_sha256_b64", @"file_sha256") ?: MCJSONNonEmptyStringForKey(d, @"fileSha256B64");

    int64_t rawLen = WADictInt64Alt(d, @"file_len", @"file_length");
    if (rawLen == 0) rawLen = MCJSONInt64ForKey(d, @"fileLength", 0);
    uint64_t fileLength = (uint64_t)MAX((int64_t)0, rawLen);
    int32_t width = (int32_t)MCJSONInt64ForKey(d, @"width", 0);
    int32_t height = (int32_t)MCJSONInt64ForKey(d, @"height", 0);
    int32_t durationSec = (int32_t)WADictInt64Alt(d, @"duration_sec", @"durationSec");
    NSString *fileName = WADictNonEmptyStringAlt(d, @"file_name", @"fileName");
    NSString *localPath = WADictNonEmptyStringAlt(d, @"local_path", @"localPath");
    NSData *waveform = WAParseWaveformField(d[@"waveform_b64"] ?: d[@"waveform"] ?: d[@"waveformData"]);
    BOOL isAnimated = WADictBoolAlt(d, @"is_animated", @"isAnimated");
    NSString *thumbPath = WADictNonEmptyStringAlt(d, @"thumb_path", @"thumbPath");

    if (!mediaType.length && !mimeType.length && !directPath.length && !localPath.length && !fileName.length) {
        return nil;
    }
    if ([mediaType isEqualToString:@"audio"] && MCJSONBoolForKey(d, @"ptt", NO)) {
        mediaType = @"ptt";
    }
    return [[WAMediaDescriptor alloc] initWithMediaType:mediaType ?: @"document"
                                               mimeType:mimeType
                                             directPath:directPath
                                            mediaKeyB64:mediaKey
                                       fileEncSha256B64:encSha
                                          fileSha256B64:sha
                                             fileLength:fileLength
                                                  width:width
                                                 height:height
                                            durationSec:durationSec
                                               fileName:fileName
                                              localPath:localPath
                                           waveformData:waveform
                                             isAnimated:isAnimated
                                              thumbPath:thumbPath];
}

WAReaction *WAParseReactionFromDict(NSDictionary *dict) {
    NSDictionary *d = MCJSONDict(dict);
    if (!d) return nil;
    NSString *sender = WADictNonEmptyStringAlt(d, @"sender_jid", @"senderJID") ?: @"";
    NSString *emoji = MCJSONStringForKey(d, @"emoji") ?: @"";
    int64_t ts = WADictInt64Alt(d, @"ts_ms", @"timestamp_ms");
    if (ts == 0) ts = MCJSONInt64ForKey(d, @"timestampMs", 0);
    return [[WAReaction alloc] initWithEmoji:emoji senderJID:sender timestampMs:ts];
}

WAPartialChat *WAParsePartialChatFromDict(NSDictionary *dict) {
    NSDictionary *d = MCJSONDict(dict);
    if (!d) return nil;
    NSString *jid = WADictNonEmptyStringAlt(d, @"jid", @"chat_jid");
    if (!jid.length) return nil;

    WAChatFieldMask mask = WAChatFieldNone;

    NSString *name = MCJSONNonEmptyStringForKey(d, @"name");
    if (name.length) mask |= WAChatFieldName;

    BOOL hasIsGroup = WADictHasKey(d, @"is_group") || WADictHasKey(d, @"isGroup");
    BOOL isGroup = hasIsGroup ? WADictBoolAlt(d, @"is_group", @"isGroup") : WAIsGroupJID(jid);
    if (hasIsGroup) mask |= WAChatFieldIsGroup;

    NSString *phone = WADictNonEmptyStringAlt(d, @"phone_number", @"phoneNumber");
    if (phone.length) {
        mask |= WAChatFieldPhoneNumber;
    } else if (!isGroup) {
        phone = WAFormatPhoneFromJID(jid);
    }

    NSString *avatarPath = WADictNonEmptyStringAlt(d, @"avatar_path", @"avatarPath");
    if (avatarPath.length) mask |= WAChatFieldAvatarPath;

    NSString *lastMsgID = WADictNonEmptyStringAlt(d, @"last_msg_id", @"lastMessageID");
    if (lastMsgID.length) mask |= WAChatFieldLastMsgID;

    NSString *lastPreview = WADictNonEmptyStringAlt(d, @"last_msg_preview", @"last_msg_text")
        ?: MCJSONNonEmptyStringForKey(d, @"lastMessagePreview");
    if (lastPreview.length) mask |= WAChatFieldLastPreview;

    int64_t lastTs = WADictInt64Alt(d, @"last_msg_ts_ms", @"last_msg_ts");
    if (lastTs == 0) lastTs = MCJSONInt64ForKey(d, @"lastMessageTimestampMs", 0);
    if (lastTs > 0 && lastTs < 100000000000LL) lastTs *= 1000;
    if (lastTs > 0) mask |= WAChatFieldLastMsgTs;

    BOOL hasLastFromMe = WADictHasKey(d, @"last_msg_from_me") || WADictHasKey(d, @"lastMessageFromMe");
    BOOL lastFromMe = hasLastFromMe ? WADictBoolAlt(d, @"last_msg_from_me", @"lastMessageFromMe") : NO;
    if (hasLastFromMe) mask |= WAChatFieldLastFromMe;

    WAMessageStatus lastStatus = WAMessageStatusSent;
    id rawStatus = WADictHasKey(d, @"last_msg_status") ? d[@"last_msg_status"] : d[@"lastMessageStatus"];
    NSString *statusStr = MCJSONNonEmptyString(rawStatus);
    NSNumber *statusNum = MCJSONNumber(rawStatus);
    if (statusStr) {
        lastStatus = WAMessageStatusFromString(statusStr);
        mask |= WAChatFieldLastStatus;
    } else if (statusNum) {
        lastStatus = (WAMessageStatus)statusNum.integerValue;
        mask |= WAChatFieldLastStatus;
    }

    NSString *lastSenderName = WADictNonEmptyStringAlt(d, @"last_msg_sender_name", @"lastMessageSenderName");
    if (lastSenderName.length) mask |= WAChatFieldLastSenderName;

    WAMessageKind lastKind = WAMessageKindText;
    id rawKind = WADictHasKey(d, @"last_msg_kind") ? d[@"last_msg_kind"] : d[@"lastMessageKind"];
    NSString *lastKindStr = MCJSONNonEmptyString(rawKind);
    NSNumber *lastKindNum = MCJSONNumber(rawKind);
    if (lastKindStr) {
        lastKind = WAMessageKindFromString(lastKindStr);
        mask |= WAChatFieldLastMsgKind;
    } else if (lastKindNum) {
        lastKind = (WAMessageKind)lastKindNum.integerValue;
        mask |= WAChatFieldLastMsgKind;
    }

    BOOL hasUnread = WADictHasKey(d, @"unread_count") || WADictHasKey(d, @"unreadCount");
    NSInteger unread = hasUnread ? (NSInteger)WADictInt64Alt(d, @"unread_count", @"unreadCount") : 0;
    if (hasUnread) mask |= WAChatFieldUnreadCount;

    BOOL hasPinned = WADictHasKey(d, @"pinned");
    BOOL pinned = hasPinned ? MCJSONBoolForKey(d, @"pinned", NO) : NO;
    if (hasPinned) mask |= WAChatFieldPinned;

    BOOL hasMutedKey = WADictHasKey(d, @"muted");
    BOOL hasMutedUntil = WADictHasKey(d, @"muted_until_ms");
    BOOL muted = hasMutedKey ? MCJSONBoolForKey(d, @"muted", NO) : NO;
    if (!muted && hasMutedUntil) {
        int64_t mutedUntil = MCJSONInt64ForKey(d, @"muted_until_ms", 0);
        int64_t nowMs = (int64_t)time(NULL) * 1000LL;
        muted = (mutedUntil < 0 || mutedUntil > nowMs);
    }
    if (hasMutedKey || hasMutedUntil) mask |= WAChatFieldMuted;

    BOOL hasArchived = WADictHasKey(d, @"archived");
    BOOL archived = hasArchived ? MCJSONBoolForKey(d, @"archived", NO) : NO;
    if (hasArchived) mask |= WAChatFieldArchived;

    BOOL hasFavorite = WADictHasKey(d, @"favorite");
    BOOL favorite = hasFavorite ? MCJSONBoolForKey(d, @"favorite", NO) : NO;
    if (hasFavorite) mask |= WAChatFieldFavorite;

    BOOL hasDraft = WADictHasKey(d, @"draft_text") || WADictHasKey(d, @"draftText");
    NSString *draft = hasDraft ? WADictNonEmptyStringAlt(d, @"draft_text", @"draftText") : nil;
    if (hasDraft) mask |= WAChatFieldDraftText;

    NSString *presence = WADictNonEmptyStringAlt(d, @"presence_text", @"presenceText");

    BOOL hasTopic = WADictHasKey(d, @"topic");
    NSString *topic = hasTopic ? MCJSONNonEmptyStringForKey(d, @"topic") : nil;
    if (hasTopic) mask |= WAChatFieldTopic;

    BOOL hasParticipants = WADictHasKey(d, @"participants");
    NSArray<WAGroupParticipant *> *participants = hasParticipants
        ? WAParseGroupParticipantsFromArray(MCJSONArrayForKey(d, @"participants"))
        : @[];
    if (hasParticipants) mask |= WAChatFieldParticipants;

    BOOL hasLinkedParent = WADictHasKey(d, @"linked_parent_jid") || WADictHasKey(d, @"linkedParentJID");
    NSString *linkedParentJID = hasLinkedParent
        ? WADictNonEmptyStringAlt(d, @"linked_parent_jid", @"linkedParentJID")
        : nil;
    if (hasLinkedParent) mask |= WAChatFieldLinkedParentJID;

    BOOL hasIsCommunity = WADictHasKey(d, @"is_community") || WADictHasKey(d, @"isCommunity");
    BOOL isCommunity = hasIsCommunity ? WADictBoolAlt(d, @"is_community", @"isCommunity") : NO;
    if (hasIsCommunity) mask |= WAChatFieldIsCommunity;

    WAChat *chat = [[WAChat alloc] initWithJID:jid
                                          name:name ?: @""
                                   phoneNumber:phone
                                       isGroup:isGroup
                                    avatarPath:avatarPath
                                 lastMessageID:lastMsgID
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
    return [[WAPartialChat alloc] initWithChat:chat presentFields:mask];
}

WAChat *WAParseChatFromDict(NSDictionary *dict) {
    return WAParsePartialChatFromDict(dict).chat;
}

WAMessage *WAParseMessageFromDict(NSDictionary *dict) {
    NSDictionary *d = MCJSONDict(dict);
    if (!d) return nil;

    NSString *msgID = WADictNonEmptyStringAlt(d, @"msg_id", @"id") ?: MCJSONNonEmptyStringForKey(d, @"msgID");
    NSString *chatJID = WADictNonEmptyStringAlt(d, @"chat_jid", @"chatJID");
    if (!msgID.length || !chatJID.length) return nil;

    NSString *senderJID = WADictNonEmptyStringAlt(d, @"sender_jid", @"senderJID");
    NSString *senderName = WADictNonEmptyStringAlt(d, @"sender_name", @"senderName");
    BOOL fromMe = WADictBoolAlt(d, @"from_me", @"fromMe");
    int64_t tsMs = WADictInt64Alt(d, @"ts_ms", @"timestamp_ms");
    if (tsMs == 0) tsMs = MCJSONInt64ForKey(d, @"timestampMs", 0);
    if (tsMs > 0 && tsMs < 100000000000LL) tsMs *= 1000;

    WAMessageKind kind = WAMessageKindText;
    NSString *kindStr = MCJSONNonEmptyStringForKey(d, @"kind");
    NSNumber *kindNum = MCJSONNumberForKey(d, @"kind");
    if (kindStr) {
        kind = WAMessageKindFromString(kindStr);
    } else if (kindNum) {
        kind = (WAMessageKind)kindNum.integerValue;
    }

    WAMessageStatus status = WAMessageStatusSent;
    NSString *statusStr = MCJSONNonEmptyStringForKey(d, @"status");
    NSNumber *statusNum = MCJSONNumberForKey(d, @"status");
    if (statusStr) {
        status = WAMessageStatusFromString(statusStr);
    } else if (statusNum) {
        status = (WAMessageStatus)statusNum.integerValue;
    }

    NSString *text = MCJSONNonEmptyStringForKey(d, @"text");
    NSString *caption = MCJSONNonEmptyStringForKey(d, @"caption");
    NSString *replyToID = WADictNonEmptyStringAlt(d, @"reply_to_id", @"replyToID");
    NSString *replySender = WADictNonEmptyStringAlt(d, @"reply_sender_name", @"replySenderName");
    NSString *replyPreview = WADictNonEmptyStringAlt(d, @"reply_preview", @"replyPreview");

    NSDictionary *mediaDict = MCJSONDictForKey(d, @"media");
    WAMediaDescriptor *media = mediaDict ? WAParseMediaFromDict(mediaDict) : nil;

    NSArray<WAReaction *> *reactions = MCJSONMapForKey(d, @"reactions", ^id(NSDictionary *item) {
        WAReaction *r = WAParseReactionFromDict(item);
        return (r && r.emoji.length) ? r : nil;
    });

    BOOL edited = MCJSONBoolForKey(d, @"edited", NO);
    BOOL starred = MCJSONBoolForKey(d, @"starred", NO);
    BOOL forwarded = MCJSONBoolForKey(d, @"forwarded", NO);
    BOOL pinnedInChat = WADictBoolAlt(d, @"pinned_in_chat", @"pinnedInChat");
    NSString *localReqID = WADictNonEmptyStringAlt(d, @"local_req_id", @"req_id")
        ?: MCJSONNonEmptyStringForKey(d, @"localReqID");
    NSString *extraJSON = WADictNonEmptyStringAlt(d, @"extra_json", @"extraJSON");
    NSString *thumbPath = WADictNonEmptyStringAlt(d, @"thumb_path", @"thumbPath") ?: media.thumbPath;

    return [[WAMessage alloc] initWithMsgID:msgID
                                    chatJID:chatJID
                                  senderJID:senderJID
                                 senderName:senderName
                                     fromMe:fromMe
                                timestampMs:tsMs
                                       kind:kind
                                     status:status
                                       text:text
                                    caption:caption
                                  replyToID:replyToID
                            replySenderName:replySender
                               replyPreview:replyPreview
                                      media:media
                                  reactions:reactions
                                     edited:edited
                                    starred:starred
                                  forwarded:forwarded
                               pinnedInChat:pinnedInChat
                                 localReqID:localReqID
                                  extraJSON:extraJSON
                                  thumbPath:thumbPath];
}
