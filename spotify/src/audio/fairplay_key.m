// SPFairPlayEngine in-memory HLS resource loader and FairPlay Streaming SPC/CKC key exchange.
#import "audio/fairplay_internal.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static BOOL SPFairPlayShouldRetryLicenseExchange(NSHTTPURLResponse *resp, NSError *err) {
    if (SPFairPlayIsCancelledError(err)) return NO;
    if (resp) {
        NSInteger code = resp.statusCode;
        return (code == 400 || code == 401 || code == 403 || (code >= 500 && code <= 599));
    }
    return (err != nil);
}

@implementation SPFairPlayEngine (DRMAndHLS)

#pragma mark - AVAssetResourceLoaderDelegate (In-Memory HLS)

- (nullable NSData *)hlsPlaylistDataForAssetURL:(NSURL *)url {
    if (![url.scheme isEqualToString:@"sp-hls"]) return nil;
    NSString *fileID = [url.lastPathComponent stringByDeletingPathExtension];
    if (!fileID.length) return nil;
    os_unfair_lock_lock(&_hlsLock);
    NSData *m3u8Data = _hlsPlaylists[fileID];
    os_unfair_lock_unlock(&_hlsLock);
    return m3u8Data;
}

- (BOOL)resourceLoader:(AVAssetResourceLoader *)resourceLoader
shouldWaitForLoadingOfRequestedResource:(AVAssetResourceLoadingRequest *)loadingRequest {
    NSURL *url = loadingRequest.request.URL;
    if (![url.scheme isEqualToString:@"sp-hls"]) return NO;
    NSData *m3u8Data = [self hlsPlaylistDataForAssetURL:url];
    if (!m3u8Data.length) {
        [loadingRequest finishLoadingWithError:[NSError errorWithDomain:kSPFairPlayErrorDomain code:404 userInfo:nil]];
        return YES;
    }
    if (loadingRequest.contentInformationRequest) {
        loadingRequest.contentInformationRequest.contentType = UTTypeM3UPlaylist.identifier;
        loadingRequest.contentInformationRequest.contentLength = (long long)m3u8Data.length;
        loadingRequest.contentInformationRequest.byteRangeAccessSupported = YES;
    }
    AVAssetResourceLoadingDataRequest *dr = loadingRequest.dataRequest;
    if (dr) {
        long long totalLen = (long long)m3u8Data.length;
        long long offset = dr.currentOffset > 0 ? dr.currentOffset : dr.requestedOffset;
        if (offset >= 0 && offset < totalLen) {
            NSUInteger available = (NSUInteger)(totalLen - offset);
            NSUInteger toSend = dr.requestsAllDataToEndOfResource
                ? available
                : MIN(available, (NSUInteger)MAX(0, dr.requestedLength));
            if (toSend > 0) {
                [dr respondWithData:[m3u8Data subdataWithRange:NSMakeRange((NSUInteger)offset, toSend)]];
            }
        }
    }
    [loadingRequest finishLoading];
    return YES;
}

#pragma mark - AVContentKeySessionDelegate (FairPlay SPC -> CKC)

- (NSString *)defaultFairPlayLicenseURL {
    NSString *cached = self.cachedLicenseURL;
    if (cached.length) return cached;
    NSURL *base = _net.spclientBaseURL ?: [NSURL URLWithString:@"https://spclient.wg.spotify.com"];
    return [NSURL URLWithString:@"fairplay-license/v1/audio/license"
                  relativeToURL:[base URLByAppendingPathComponent:@""]].absoluteString;
}

- (void)exchangeSPCData:(NSData *)spcData
             completion:(void (^)(NSData *_Nullable ckcData, NSError *_Nullable error))completion {
    [self exchangeSPCData:spcData
               licenseURL:[self defaultFairPlayLicenseURL]
                  retried:NO
            drmGeneration:[self currentDRMGeneration]
               completion:completion];
}

- (void)exchangeSPCData:(NSData *)spcData
             licenseURL:(NSString *)licURL
                retried:(BOOL)retried
          drmGeneration:(uint64_t)drmGen
             completion:(void (^)(NSData *_Nullable ckcData, NSError *_Nullable error))completion {
    if ([self currentDRMGeneration] != drmGen) {
        if (completion) completion(nil, SPFairPlayCancelledError());
        return;
    }

    __weak typeof(self) weakSelf = self;
    __block SPCancelToken *reqToken = nil;
    __block BOOL reqDone = NO;
    SPCancelToken *t = [_net exchangeFairPlaySPC:spcData licenseURL:licURL completion:^(NSData *ckcData, NSHTTPURLResponse *resp, NSError *licErr) {
        SPFairPlayEngine *s = weakSelf;
        if (!s) {
            if (completion) completion(nil, SPFairPlayCancelledError());
            return;
        }
        BOOL validGen = NO;
        os_unfair_lock_lock(&s->_drmLock);
        reqDone = YES;
        if (reqToken) {
            [s->_drmTokens removeObject:reqToken];
            reqToken = nil;
        }
        validGen = (s->_drmGeneration == drmGen);
        os_unfair_lock_unlock(&s->_drmLock);
        if (!validGen) {
            if (completion) completion(nil, SPFairPlayCancelledError());
            return;
        }

        if (!retried && (licErr || !ckcData.length) && SPFairPlayShouldRetryLicenseExchange(resp, licErr)) {
            s.cachedLicenseURL = nil;
            __block SPCancelToken *refreshToken = nil;
            __block BOOL refreshDone = NO;
            SPCancelToken *rt = [s->_net fetchFairPlayLicenseURLWithCompletion:^(NSString *freshURL, NSError *refreshErr) {
                (void)refreshErr;
                SPFairPlayEngine *s2 = weakSelf;
                if (!s2) {
                    if (completion) completion(nil, SPFairPlayCancelledError());
                    return;
                }
                BOOL validGen2 = NO;
                os_unfair_lock_lock(&s2->_drmLock);
                refreshDone = YES;
                if (refreshToken) {
                    [s2->_drmTokens removeObject:refreshToken];
                    refreshToken = nil;
                }
                validGen2 = (s2->_drmGeneration == drmGen);
                os_unfair_lock_unlock(&s2->_drmLock);
                if (!validGen2) {
                    if (completion) completion(nil, SPFairPlayCancelledError());
                    return;
                }
                NSString *retryURL = freshURL.length ? freshURL : licURL;
                s2.cachedLicenseURL = retryURL;
                [s2 exchangeSPCData:spcData licenseURL:retryURL retried:YES drmGeneration:drmGen completion:completion];
            }];
            if (rt) {
                BOOL cancelRefresh = NO;
                os_unfair_lock_lock(&s->_drmLock);
                if (!refreshDone) {
                    if (s->_drmGeneration == drmGen) {
                        refreshToken = rt;
                        [s->_drmTokens addObject:rt];
                    } else {
                        cancelRefresh = YES;
                    }
                }
                os_unfair_lock_unlock(&s->_drmLock);
                if (cancelRefresh) [rt cancel];
            }
            return;
        }
        if (licErr || !ckcData.length) {
            NSError *outErr = licErr ?: [NSError errorWithDomain:kSPFairPlayErrorDomain code:10 userInfo:nil];
            if (completion) completion(nil, outErr);
            return;
        }
        if (completion) completion(ckcData, nil);
    }];
    if (t) {
        BOOL shouldCancel = NO;
        os_unfair_lock_lock(&_drmLock);
        if (!reqDone) {
            if (_drmGeneration == drmGen) {
                reqToken = t;
                [_drmTokens addObject:t];
            } else {
                shouldCancel = YES;
            }
        }
        os_unfair_lock_unlock(&_drmLock);
        if (shouldCancel) [t cancel];
    }
}

- (void)exchangeSPC:(NSData *)spcData
      forKeyRequest:(AVContentKeyRequest *)keyRequest
         licenseURL:(NSString *)licURL
            retried:(BOOL)retried
      drmGeneration:(uint64_t)drmGen {
    [self exchangeSPCData:spcData licenseURL:licURL retried:retried drmGeneration:drmGen completion:^(NSData *ckcData, NSError *error) {
        if (error || !ckcData.length) {
            [keyRequest processContentKeyResponseError:error ?: [NSError errorWithDomain:kSPFairPlayErrorDomain code:10 userInfo:nil]];
            return;
        }
        AVContentKeyResponse *keyResp = [AVContentKeyResponse contentKeyResponseWithFairPlayStreamingKeyResponseData:ckcData];
        [keyRequest processContentKeyResponse:keyResp];
    }];
}

- (void)processKeyRequest:(AVContentKeyRequest *)keyRequest
                 withCert:(NSData *)cert
            drmGeneration:(uint64_t)drmGen {
    if ([self currentDRMGeneration] != drmGen) {
        [keyRequest processContentKeyResponseError:SPFairPlayCancelledError()];
        return;
    }
    NSString *ident = [keyRequest.identifier isKindOfClass:NSString.class] ? (NSString *)keyRequest.identifier : [keyRequest.identifier description];
    NSString *assetID = [ident hasPrefix:@"skd://"] ? [ident substringFromIndex:6] : ident;
    NSData *contentID = self.useUTF16LEAssetID
        ? [assetID dataUsingEncoding:NSUTF16LittleEndianStringEncoding]
        : [assetID dataUsingEncoding:NSUTF8StringEncoding];

    __weak typeof(self) weakSelf = self;
    [keyRequest makeStreamingContentKeyRequestDataForApp:cert
                                       contentIdentifier:contentID
                                                 options:nil
                                       completionHandler:^(NSData *spcData, NSError *error) {
        SPFairPlayEngine *s = weakSelf;
        if (!s || [s currentDRMGeneration] != drmGen) {
            [keyRequest processContentKeyResponseError:SPFairPlayCancelledError()];
            return;
        }
        if (error || !spcData.length) {
            [keyRequest processContentKeyResponseError:error ?: [NSError errorWithDomain:kSPFairPlayErrorDomain code:9 userInfo:nil]];
            return;
        }
        [s exchangeSPC:spcData forKeyRequest:keyRequest licenseURL:[s defaultFairPlayLicenseURL] retried:NO drmGeneration:drmGen];
    }];
}

- (void)fetchCertificateForKeyRequest:(AVContentKeyRequest *)keyRequest
                              retried:(BOOL)retried
                        drmGeneration:(uint64_t)drmGen {
    if ([self currentDRMGeneration] != drmGen) {
        [keyRequest processContentKeyResponseError:SPFairPlayCancelledError()];
        return;
    }
    __weak typeof(self) weakSelf = self;
    __block SPCancelToken *certToken = nil;
    __block BOOL certDone = NO;
    SPCancelToken *t = [_net fetchFairPlayCertificateWithCompletion:^(NSData *certDER, NSError *err) {
        SPFairPlayEngine *s = weakSelf;
        if (!s) {
            [keyRequest processContentKeyResponseError:SPFairPlayCancelledError()];
            return;
        }
        BOOL validGen = NO;
        os_unfair_lock_lock(&s->_drmLock);
        certDone = YES;
        if (certToken) {
            [s->_drmTokens removeObject:certToken];
            certToken = nil;
        }
        validGen = (s->_drmGeneration == drmGen);
        os_unfair_lock_unlock(&s->_drmLock);
        if (!validGen) {
            [keyRequest processContentKeyResponseError:SPFairPlayCancelledError()];
            return;
        }
        if (err || !certDER.length) {
            if (!retried && !SPFairPlayIsCancelledError(err)) {
                [s fetchCertificateForKeyRequest:keyRequest retried:YES drmGeneration:drmGen];
                return;
            }
            [keyRequest processContentKeyResponseError:err ?: [NSError errorWithDomain:kSPFairPlayErrorDomain code:8 userInfo:@{NSLocalizedDescriptionKey : @"Missing FairPlay cert"}]];
            return;
        }
        s.applicationCertificate = certDER;
        [s processKeyRequest:keyRequest withCert:certDER drmGeneration:drmGen];
    }];
    if (t) {
        BOOL shouldCancel = NO;
        os_unfair_lock_lock(&_drmLock);
        if (!certDone) {
            if (_drmGeneration == drmGen) {
                certToken = t;
                [_drmTokens addObject:t];
            } else {
                shouldCancel = YES;
            }
        }
        os_unfair_lock_unlock(&_drmLock);
        if (shouldCancel) [t cancel];
    }
}

- (void)contentKeySession:(AVContentKeySession *)session didProvideContentKeyRequest:(AVContentKeyRequest *)keyRequest {
    (void)session;
    os_unfair_lock_lock(&_drmLock);
    NSData *cert = _applicationCertificate;
    uint64_t drmGen = _drmGeneration;
    os_unfair_lock_unlock(&_drmLock);
    if (cert.length) {
        [self processKeyRequest:keyRequest withCert:cert drmGeneration:drmGen];
        return;
    }
    // On-demand certificate fetch if playback starts before startWithCompletion:'s fetch resolves (or after a cert reset).
    [self fetchCertificateForKeyRequest:keyRequest retried:NO drmGeneration:drmGen];
}

@end
