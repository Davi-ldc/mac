// FairPlay CBCS file selector, HLS v6 VOD manifest generator, offline SPC helper, and prepared metadata.
#import "audio/fairplay_internal.h"

#import <math.h>

NSString *const kSPFairPlayErrorDomain = @"local.spotify-native.fairplay";
void *kSPPlayerItemStatusContext = &kSPPlayerItemStatusContext;
void *kSPPlayerItemKeepUpContext = &kSPPlayerItemKeepUpContext;
void *kSPPlayerTimeControlContext = &kSPPlayerTimeControlContext;

NSArray<NSString *> *SPTrackWithRecommendations(NSString *trackURI,
                                                NSArray<NSString *> *radioURIs,
                                                NSArray<NSString *> *fallbackURIs) {
    if (!trackURI.length) return @[];
    NSMutableArray<NSString *> *after = [NSMutableArray new];
    NSMutableSet<NSString *> *seen = [NSMutableSet setWithObject:trackURI];

    for (NSString *uri in radioURIs) {
        if (!uri.length || [seen containsObject:uri]) continue;
        [seen addObject:uri];
        [after addObject:uri];
    }
    if (after.count == 0) {
        for (NSString *uri in fallbackURIs) {
            if (!uri.length || [seen containsObject:uri]) continue;
            [seen addObject:uri];
            [after addObject:uri];
        }
    }
    NSMutableArray<NSString *> *result = [NSMutableArray arrayWithCapacity:1 + after.count];
    [result addObject:trackURI];
    [result addObjectsFromArray:after];
    return [result copy];
}

static NSInteger ParseCBCSFormatValue(id rawFormat) {
    if ([rawFormat isKindOfClass:NSNumber.class]) {
        NSInteger n = [(NSNumber *)rawFormat integerValue];
        if (n == 15 || n == 14) return n;
    }
    NSString *s = SPJSONString(rawFormat);
    if ([s isEqualToString:@"MP4_256_CBCS"] || [s isEqualToString:@"15"]) return 15;
    if ([s isEqualToString:@"MP4_128_CBCS"] || [s isEqualToString:@"14"]) return 14;
    return 0;
}

static BOOL SelectCBCSFromArray(NSArray *files, NSString **outFileID, NSInteger *outFormat) {
    NSString *chosenID = nil;
    NSInteger chosenFmt = 0;
    for (id raw in files) {
        NSDictionary *f = SPJSONDict(raw);
        NSString *fid = SPJSONString(f[@"file_id"]);
        NSInteger fmt = ParseCBCSFormatValue(f[@"format"]);
        if (!fid.length) continue;
        if (fmt == 15) {
            chosenID = fid;
            chosenFmt = 15;
            break;
        }
        if ((fmt == 14 || fmt == 0) && !chosenID) {
            chosenID = fid;
            chosenFmt = fmt ?: 15;
        }
    }
    if (!chosenID) return NO;
    if (outFileID) *outFileID = chosenID;
    if (outFormat) *outFormat = chosenFmt;
    return YES;
}

BOOL SPFairPlaySelectCBCSFile(NSDictionary *trackMeta, NSString **outFileID, NSInteger *outFormat) {
    if (!trackMeta) return NO;
    // 1. Harmony track-playback/v1/media response: { item: { manifest: { file_ids_mp4_cbcs: [...] } } }
    NSDictionary *manifest = SPJSONDict(SPJSONDict(trackMeta[@"item"])[@"manifest"]) ?: SPJSONDict(trackMeta[@"manifest"]);
    NSArray *cbcs = SPJSONArray(manifest[@"file_ids_mp4_cbcs"]) ?: SPJSONArray(trackMeta[@"file_ids_mp4_cbcs"]);
    if (cbcs.count > 0 && SelectCBCSFromArray(cbcs, outFileID, outFormat)) {
        return YES;
    }
    // 2. Fallback metadata/4/track shape: { file: [...], alternative: [{ file: [...] }] }
    NSArray *files = SPJSONArray(trackMeta[@"file"]);
    NSString *chosenID = nil;
    NSInteger chosenFmt = 0;
    for (id raw in files) {
        NSDictionary *f = SPJSONDict(raw);
        NSString *fid = SPJSONString(f[@"file_id"]);
        NSInteger fmt = ParseCBCSFormatValue(f[@"format"]);
        if (!fid.length || !fmt) continue;
        if (fmt == 15) { chosenID = fid; chosenFmt = 15; break; }
        if (fmt == 14 && !chosenID) { chosenID = fid; chosenFmt = 14; }
    }
    if (!chosenID) {
        for (id altRaw in SPJSONArray(trackMeta[@"alternative"])) {
            if (SPFairPlaySelectCBCSFile(SPJSONDict(altRaw), outFileID, outFormat)) return YES;
        }
        return NO;
    }
    if (outFileID) *outFileID = chosenID;
    if (outFormat) *outFormat = chosenFmt;
    return YES;
}

NSString *SPFairPlayBuildHLSManifest(NSString *fileID,
                                     NSString *cdnURL,
                                     NSDictionary *seektable,
                                     NSError **outError) {
    if (!fileID.length || !cdnURL.length || !seektable) {
        if (outError) *outError = [NSError errorWithDomain:kSPFairPlayErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey : @"Missing fileID, cdnURL, or seektable"}];
        return nil;
    }
    NSInteger offset = SPJSONInt(seektable[@"offset"], 0);
    double timescale = SPJSONDouble(seektable[@"timescale"], 0.0);
    NSArray *segments = SPJSONArray(seektable[@"segments"]);
    if (offset <= 0 || timescale <= 0.0 || segments.count == 0) {
        if (outError) *outError = [NSError errorWithDomain:kSPFairPlayErrorDomain code:2 userInfo:@{NSLocalizedDescriptionKey : @"Malformed seektable v2"}];
        return nil;
    }

    double maxSegDur = 10.0;
    NSMutableString *body = [NSMutableString stringWithCapacity:segments.count * 96];
    NSInteger pos = offset;
    for (id seg in segments) {
        NSInteger sz = 0;
        double durTicks = 0.0;
        if ([seg isKindOfClass:NSArray.class]) {
            NSArray *arr = (NSArray *)seg;
            if (arr.count < 2) continue;
            sz = SPJSONInt(arr[0], 0);
            durTicks = SPJSONDouble(arr[1], 0.0);
        } else if ([seg isKindOfClass:NSDictionary.class]) {
            NSDictionary *d = (NSDictionary *)seg;
            sz = SPJSONInt(d[@"size"], 0);
            durTicks = SPJSONDouble(d[@"duration"], 0.0);
        }
        if (sz <= 0 || durTicks <= 0.0) continue;
        double durSec = durTicks / timescale;
        if (durSec > maxSegDur) maxSegDur = durSec;
        [body appendFormat:@"#EXTINF:%.6f,\n#EXT-X-BYTERANGE:%ld@%ld\n%@\n", durSec, (long)sz, (long)pos, cdnURL];
        pos += sz;
    }

    NSInteger targetDuration = (NSInteger)ceil(maxSegDur);
    NSMutableString *m3u8 = [NSMutableString stringWithFormat:
        @"#EXTM3U\n"
        @"#EXT-X-VERSION:6\n"
        @"#EXT-X-TARGETDURATION:%ld\n"
        @"#EXT-X-MEDIA-SEQUENCE:0\n"
        @"#EXT-X-PLAYLIST-TYPE:VOD\n"
        @"#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://%@\",KEYFORMATVERSIONS=\"1\",KEYFORMAT=\"com.apple.streamingkeydelivery\"\n"
        @"#EXT-X-MAP:URI=\"%@\",BYTERANGE=\"%ld@0\"\n",
        (long)targetDuration, fileID, cdnURL, (long)offset];
    [m3u8 appendString:body];
    [m3u8 appendString:@"#EXT-X-ENDLIST\n"];
    return [m3u8 copy];
}

@interface SPOfflineSPCDelegate : NSObject <AVContentKeySessionDelegate>
@property (nonatomic, strong) NSData *cert;
@property (nonatomic) BOOL useUTF16LE;
@property (nonatomic, strong) dispatch_semaphore_t sem;
@property (nonatomic, strong, nullable) NSData *spc;
@property (nonatomic, strong, nullable) NSError *error;
@end

@implementation SPOfflineSPCDelegate

- (void)contentKeySession:(AVContentKeySession *)session didProvideContentKeyRequest:(AVContentKeyRequest *)keyRequest {
    NSString *ident = [keyRequest.identifier isKindOfClass:NSString.class] ? (NSString *)keyRequest.identifier : [keyRequest.identifier description];
    NSString *assetID = [ident hasPrefix:@"skd://"] ? [ident substringFromIndex:6] : ident;
    NSData *contentID = self.useUTF16LE
        ? [assetID dataUsingEncoding:NSUTF16LittleEndianStringEncoding]
        : [assetID dataUsingEncoding:NSUTF8StringEncoding];
    [keyRequest makeStreamingContentKeyRequestDataForApp:self.cert
                                       contentIdentifier:contentID
                                                 options:nil
                                       completionHandler:^(NSData *spcData, NSError *error) {
        self.spc = spcData;
        self.error = error;
        dispatch_semaphore_signal(self.sem);
    }];
}

@end

NSData *SPFairPlayGenerateOfflineSPC(NSData *certDER,
                                     NSString *fileID,
                                     BOOL useUTF16LE,
                                     NSError **outError) {
    if (!certDER.length || !fileID.length) {
        if (outError) *outError = [NSError errorWithDomain:kSPFairPlayErrorDomain code:3 userInfo:@{NSLocalizedDescriptionKey : @"Missing cert or fileID"}];
        return nil;
    }
    AVContentKeySession *cks = [AVContentKeySession contentKeySessionWithKeySystem:AVContentKeySystemFairPlayStreaming];
    SPOfflineSPCDelegate *del = [SPOfflineSPCDelegate new];
    del.cert = certDER;
    del.useUTF16LE = useUTF16LE;
    del.sem = dispatch_semaphore_create(0);
    dispatch_queue_t q = dispatch_queue_create("local.spotify-native.fairplay.offline", DISPATCH_QUEUE_SERIAL);
    [cks setDelegate:del queue:q];
    [cks processContentKeyRequestWithIdentifier:[NSString stringWithFormat:@"skd://%@", fileID]
                             initializationData:nil
                                        options:nil];
    long timedOut = dispatch_semaphore_wait(del.sem, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    if (timedOut != 0) {
        if (outError) *outError = [NSError errorWithDomain:kSPFairPlayErrorDomain code:4 userInfo:@{NSLocalizedDescriptionKey : @"Timed out generating offline SPC"}];
        return nil;
    }
    if (del.error || !del.spc.length) {
        if (outError) *outError = del.error ?: [NSError errorWithDomain:kSPFairPlayErrorDomain code:5 userInfo:@{NSLocalizedDescriptionKey : @"Empty SPC generated"}];
        return nil;
    }
    return del.spc;
}


@implementation SPFairPlayPreparedMeta

- (instancetype)initWithTrackURI:(NSString *)trackURI
                          fileID:(NSString *)fileID
                          format:(NSInteger)format
                       seektable:(NSDictionary *)seektable
                          cdnURL:(NSString *)cdnURL
                      durationMs:(NSInteger)durationMs
                       expiresAt:(NSTimeInterval)expiresAt {
    if (!(self = [super init])) return nil;
    _trackURI = [trackURI copy];
    _fileID = [fileID copy];
    _format = format;
    _seektable = [seektable copy];
    _cdnURL = [cdnURL copy];
    _durationMs = durationMs;
    _expiresAt = expiresAt;
    return self;
}

@end

NSError *SPFairPlayCancelledError(void) {
    return [NSError errorWithDomain:kSPFairPlayErrorDomain
                               code:NSUserCancelledError
                           userInfo:@{NSLocalizedDescriptionKey : @"FairPlay DRM request cancelled"}];
}

BOOL SPFairPlayIsCancelledError(NSError *error) {
    if (!error) return NO;
    if ([error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled) return YES;
    if ([error.domain isEqualToString:SPNetErrorDomain] && error.code == SPNetErrorCancelled) return YES;
    if ([error.domain isEqualToString:kSPFairPlayErrorDomain] && error.code == NSUserCancelledError) return YES;
    return NO;
}

