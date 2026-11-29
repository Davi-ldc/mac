// Official Spotify Soloist binary installer with Security.framework signature verification and 90-day build expiry helpers.
#import "audio/soloist_installer.h"

#import <Security/Security.h>
#import <errno.h>
#import <math.h>
#import <os/lock.h>
#import <stdio.h>
#import <string.h>
#import <sys/stat.h>

@interface SPSoloistInstallCancelToken : SPCancelToken
- (void)attachExtractionTask:(NSTask *)task;
- (void)clearExtractionTask:(NSTask *)task;
@end

@implementation SPSoloistInstallCancelToken {
    os_unfair_lock _taskLock;
    BOOL _localCancelled;
    NSTask *_extractionTask;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _taskLock = OS_UNFAIR_LOCK_INIT;
    return self;
}

- (void)attachExtractionTask:(NSTask *)task {
    os_unfair_lock_lock(&_taskLock);
    BOOL shouldTerminate = _localCancelled;
    if (!shouldTerminate) _extractionTask = task;
    os_unfair_lock_unlock(&_taskLock);
    if (shouldTerminate && task.isRunning) {
        [task terminate];
    }
}

- (void)clearExtractionTask:(NSTask *)task {
    os_unfair_lock_lock(&_taskLock);
    if (_extractionTask == task) _extractionTask = nil;
    os_unfair_lock_unlock(&_taskLock);
}

- (void)cancel {
    [super cancel];
    os_unfair_lock_lock(&_taskLock);
    _localCancelled = YES;
    NSTask *task = _extractionTask;
    _extractionTask = nil;
    os_unfair_lock_unlock(&_taskLock);
    if (task && task.isRunning) {
        [task terminate];
    }
}

@end

static BOOL IsAllowedDownloadURL(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"https"]) return url.host.length > 0;
    if ([scheme isEqualToString:@"http"]) {
        NSString *host = url.host.lowercaseString;
        return [host isEqualToString:@"127.0.0.1"] ||
               [host isEqualToString:@"localhost"] ||
               [host isEqualToString:@"::1"] ||
               [host isEqualToString:@"[::1]"];
    }
    return NO;
}

NSString *const SPSoloistDownloadURLString = @"https://soloist-builds.spotifycdn.com/soloist_release_osx_arm64.tar.gz";
NSString *const SPSoloistExpectedTeamID = @"2FNC3A47ZF";
NSString *const SPSoloistExpectedIdentifier = @"com.spotify.soloist";
NSString *const SPSoloistInstallerErrorDomain = @"local.spotify-native.soloist-installer";

static const NSInteger kSPSoloistLifetimeDays = 90;
static const NSTimeInterval kSPSoloistSecondsPerDay = 86400.0;

static NSError *InstallerError(SPSoloistInstallerErrorCode code, NSString *message) {
    return [NSError errorWithDomain:SPSoloistInstallerErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey : message ?: @"Soloist installer error"}];
}

static BOOL IsSafeTokenString(NSString *value, NSCharacterSet *allowedSet) {
    if (!value.length) return NO;
    return [value rangeOfCharacterFromSet:allowedSet.invertedSet].location == NSNotFound;
}

static BOOL IsRegularNonSymlinkFile(NSString *path) {
    if (!path.length) return NO;
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) return NO;
    return S_ISREG(st.st_mode);
}

static NSString *_Nullable FindExtractedSoloistBinary(NSURL *extractDir) {
    NSString *canonicalRoot = [extractDir.path stringByResolvingSymlinksInPath];
    if (!canonicalRoot.length) return nil;
    NSString *canonicalPrefix = [canonicalRoot hasSuffix:@"/"] ? canonicalRoot : [canonicalRoot stringByAppendingString:@"/"];

    NSString *topCandidate = [extractDir.path stringByAppendingPathComponent:@"soloist"];
    if (IsRegularNonSymlinkFile(topCandidate)) {
        NSString *resolved = [topCandidate stringByResolvingSymlinksInPath];
        if ([resolved hasPrefix:canonicalPrefix]) return resolved;
    }

    NSDirectoryEnumerator<NSURL *> *enumerator = [NSFileManager.defaultManager
        enumeratorAtURL:extractDir
        includingPropertiesForKeys:@[ NSURLIsRegularFileKey, NSURLIsSymbolicLinkKey ]
        options:NSDirectoryEnumerationSkipsPackageDescendants
        errorHandler:nil];
    for (NSURL *entry in enumerator) {
        if (![entry.lastPathComponent isEqualToString:@"soloist"]) continue;
        NSString *path = entry.path;
        if (!IsRegularNonSymlinkFile(path)) continue;
        NSString *resolved = [path stringByResolvingSymlinksInPath];
        if ([resolved hasPrefix:canonicalPrefix]) return resolved;
    }
    return nil;
}

@implementation SPSoloistInstaller

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _downloadURL = [NSURL URLWithString:SPSoloistDownloadURLString];
    _expectedTeamID = [SPSoloistExpectedTeamID copy];
    _expectedIdentifier = [SPSoloistExpectedIdentifier copy];
    return self;
}

+ (NSURL *)defaultInstallDirectory {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    if (!support) {
        support = [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"]
                             isDirectory:YES];
    }
    return [[support URLByAppendingPathComponent:@"Spotify Native" isDirectory:YES]
            URLByAppendingPathComponent:@"soloist" isDirectory:YES];
}

+ (NSURL *)defaultBinaryURL {
    return [[self defaultInstallDirectory] URLByAppendingPathComponent:@"soloist" isDirectory:NO];
}

+ (nullable NSDate *)parseBuildDateFromVersionOutput:(NSString *)output {
    if (!output.length) return nil;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(?<!\\d)(\\d{4})-(\\d{2})-(\\d{2})(?!\\d)"
                                                                        options:0
                                                                          error:nil];
    if (!re) return nil;
    NSArray<NSTextCheckingResult *> *matches = [re matchesInString:output options:0 range:NSMakeRange(0, output.length)];
    if (!matches.count) return nil;

    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];

    for (NSTextCheckingResult *m in matches) {
        NSInteger year = [[output substringWithRange:[m rangeAtIndex:1]] integerValue];
        NSInteger month = [[output substringWithRange:[m rangeAtIndex:2]] integerValue];
        NSInteger day = [[output substringWithRange:[m rangeAtIndex:3]] integerValue];
        if (year < 2000 || year > 2100 || month < 1 || month > 12 || day < 1 || day > 31) continue;

        NSDateComponents *comps = [NSDateComponents new];
        comps.calendar = cal;
        comps.timeZone = cal.timeZone;
        comps.year = year;
        comps.month = month;
        comps.day = day;
        comps.hour = 0;
        comps.minute = 0;
        comps.second = 0;
        if (!comps.isValidDate) continue;
        NSDate *date = [cal dateFromComponents:comps];
        if (date) return date;
    }
    return nil;
}

+ (NSDate *)expiryDateForBuildDate:(NSDate *)buildDate {
    return [buildDate dateByAddingTimeInterval:(NSTimeInterval)kSPSoloistLifetimeDays * kSPSoloistSecondsPerDay];
}

+ (NSInteger)daysRemainingForBuildDate:(NSDate *)buildDate now:(NSDate *)now {
    NSDate *expiry = [self expiryDateForBuildDate:buildDate];
    NSTimeInterval remainingSec = [expiry timeIntervalSinceDate:(now ?: NSDate.date)];
    return (NSInteger)floor(remainingSec / kSPSoloistSecondsPerDay);
}

+ (BOOL)verifyCodeSignatureAtPath:(NSString *)binaryPath
                   expectedTeamID:(NSString *)teamID
               expectedIdentifier:(NSString *)identifier
                            error:(NSError **)error {
    NSCharacterSet *teamSet = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"];
    NSCharacterSet *idSet = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"];
    if (!IsSafeTokenString(teamID, teamSet) || !IsSafeTokenString(identifier, idSet)) {
        if (error) *error = InstallerError(SPSoloistInstallerErrorSignatureInvalid, @"Invalid expected team ID or signing identifier");
        return NO;
    }
    if (!IsRegularNonSymlinkFile(binaryPath)) {
        if (error) *error = InstallerError(SPSoloistInstallerErrorSignatureInvalid, @"Binary does not exist or is not a regular file");
        return NO;
    }

    SecStaticCodeRef staticCode = NULL;
    SecRequirementRef requirement = NULL;
    CFErrorRef cfError = NULL;

    NSURL *fileURL = [NSURL fileURLWithPath:binaryPath];
    OSStatus status = SecStaticCodeCreateWithPath((__bridge CFURLRef)fileURL, kSecCSDefaultFlags, &staticCode);
    if (status != errSecSuccess || !staticCode) {
        NSString *secMsg = CFBridgingRelease(SecCopyErrorMessageString(status, NULL));
        if (error) {
            *error = InstallerError(SPSoloistInstallerErrorSignatureInvalid,
                                    [NSString stringWithFormat:@"SecStaticCodeCreateWithPath failed (%d): %@",
                                     (int)status, secMsg ?: @"unknown error"]);
        }
        if (staticCode) CFRelease(staticCode);
        return NO;
    }

    NSString *reqString = [NSString stringWithFormat:
        @"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"%@\" and identifier \"%@\"",
        teamID, identifier];
    status = SecRequirementCreateWithString((__bridge CFStringRef)reqString, kSecCSDefaultFlags, &requirement);
    if (status != errSecSuccess || !requirement) {
        NSString *secMsg = CFBridgingRelease(SecCopyErrorMessageString(status, NULL));
        if (error) {
            *error = InstallerError(SPSoloistInstallerErrorSignatureInvalid,
                                    [NSString stringWithFormat:@"SecRequirementCreateWithString failed (%d): %@",
                                     (int)status, secMsg ?: @"unknown error"]);
        }
        if (requirement) CFRelease(requirement);
        CFRelease(staticCode);
        return NO;
    }

    SecCSFlags checkFlags = kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSRestrictSymlinks;
    status = SecStaticCodeCheckValidityWithErrors(staticCode, checkFlags, requirement, &cfError);
    CFRelease(requirement);
    CFRelease(staticCode);

    if (status != errSecSuccess) {
        NSString *detail = nil;
        if (cfError) {
            detail = ((__bridge NSError *)cfError).localizedDescription;
            CFRelease(cfError);
        }
        if (!detail.length) {
            detail = CFBridgingRelease(SecCopyErrorMessageString(status, NULL));
        }
        if (error) {
            *error = InstallerError(SPSoloistInstallerErrorSignatureInvalid,
                                    [NSString stringWithFormat:@"Code signature verification failed (%d): %@",
                                     (int)status, detail ?: @"signature rejected"]);
        }
        return NO;
    }
    if (cfError) CFRelease(cfError);
    return YES;
}

- (SPCancelToken *)downloadAndInstallToDirectory:(NSURL *)installDir
                                      urlSession:(NSURLSession *)session
                                      completion:(void (^)(NSString *_Nullable installedPath, NSError *_Nullable error))completion {
    SPSoloistInstallCancelToken *token = [SPSoloistInstallCancelToken new];
    NSURL *targetDir = installDir ?: [SPSoloistInstaller defaultInstallDirectory];
    NSURL *downloadURL = self.downloadURL ?: [NSURL URLWithString:SPSoloistDownloadURLString];
    NSString *teamID = [self.expectedTeamID copy] ?: SPSoloistExpectedTeamID;
    NSString *identifier = [self.expectedIdentifier copy] ?: SPSoloistExpectedIdentifier;

    if (!IsAllowedDownloadURL(downloadURL)) {
        NSError *schemeErr = InstallerError(SPSoloistInstallerErrorDownloadFailed,
                                            @"Soloist download URL must use HTTPS");
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, schemeErr);
        });
        return token;
    }

    BOOL ownsSession = (session == nil);
    NSURLSession *useSession = session;
    if (!useSession) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.URLCache = nil;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        cfg.timeoutIntervalForRequest = 60.0;
        cfg.timeoutIntervalForResource = 300.0;
        useSession = [NSURLSession sessionWithConfiguration:cfg];
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:downloadURL];
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;

    NSURLSessionDownloadTask *task = [useSession downloadTaskWithRequest:req
                                                       completionHandler:^(NSURL *location, NSURLResponse *response, NSError *dlErr) {
        __block NSURL *stagingDir = nil;
        void (^finish)(NSString *, NSError *) = ^(NSString *installedPath, NSError *err) {
            if (stagingDir) {
                [NSFileManager.defaultManager removeItemAtURL:stagingDir error:nil];
                stagingDir = nil;
            }
            if (ownsSession) {
                [useSession finishTasksAndInvalidate];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(installedPath, err);
            });
        };

        if (token.isCancelled) {
            finish(nil, InstallerError(SPSoloistInstallerErrorCancelled, @"Soloist download cancelled"));
            return;
        }
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        if (http.URL && !IsAllowedDownloadURL(http.URL)) {
            finish(nil, InstallerError(SPSoloistInstallerErrorDownloadFailed, @"Soloist download redirected to non-HTTPS URL"));
            return;
        }
        if (dlErr || !location || (http && http.statusCode != 200)) {
            NSString *msg = dlErr
                ? dlErr.localizedDescription
                : [NSString stringWithFormat:@"Soloist download failed (HTTP %ld)", (long)(http ? http.statusCode : -1)];
            finish(nil, InstallerError(SPSoloistInstallerErrorDownloadFailed, msg));
            return;
        }

        NSFileManager *fm = NSFileManager.defaultManager;
        NSError *fsErr = nil;
        if (![fm createDirectoryAtURL:targetDir withIntermediateDirectories:YES attributes:nil error:&fsErr]) {
            finish(nil, InstallerError(SPSoloistInstallerErrorInstallFailed, fsErr.localizedDescription ?: @"Could not create install directory"));
            return;
        }

        // Stage inside targetDir so final rename(2) is guaranteed atomic on the same volume.
        NSDictionary<NSFileAttributeKey, id> *privateDirAttrs = @{NSFilePosixPermissions : @0700};
        stagingDir = [targetDir URLByAppendingPathComponent:[NSString stringWithFormat:@".staging-%@", NSUUID.UUID.UUIDString] isDirectory:YES];
        if (![fm createDirectoryAtURL:stagingDir withIntermediateDirectories:NO attributes:privateDirAttrs error:&fsErr]) {
            stagingDir = nil;
            finish(nil, InstallerError(SPSoloistInstallerErrorInstallFailed, fsErr.localizedDescription ?: @"Could not create staging directory"));
            return;
        }
        (void)chmod(stagingDir.fileSystemRepresentation, 0700);

        NSURL *extractDir = [stagingDir URLByAppendingPathComponent:@"extracted" isDirectory:YES];
        if (![fm createDirectoryAtURL:extractDir withIntermediateDirectories:NO attributes:privateDirAttrs error:&fsErr]) {
            finish(nil, InstallerError(SPSoloistInstallerErrorInstallFailed, fsErr.localizedDescription ?: @"Could not create extraction directory"));
            return;
        }
        (void)chmod(extractDir.fileSystemRepresentation, 0700);

        NSURL *archiveURL = [stagingDir URLByAppendingPathComponent:@"soloist.tar.gz" isDirectory:NO];
        if (![fm moveItemAtURL:location toURL:archiveURL error:&fsErr]) {
            finish(nil, InstallerError(SPSoloistInstallerErrorDownloadFailed, fsErr.localizedDescription ?: @"Could not stage downloaded archive"));
            return;
        }

        if (token.isCancelled) {
            finish(nil, InstallerError(SPSoloistInstallerErrorCancelled, @"Soloist install cancelled"));
            return;
        }

        NSTask *tarTask = [NSTask new];
        tarTask.executableURL = [NSURL fileURLWithPath:@"/usr/bin/tar"];
        tarTask.arguments = @[
            @"-xzf", archiveURL.path,
            @"-C", extractDir.path,
            @"--no-same-owner",
            @"--no-same-permissions",
            @"--no-xattrs",
            @"--no-fflags",
            @"--no-acls",
            @"--no-mac-metadata",
        ];
        NSPipe *errPipe = [NSPipe pipe];
        tarTask.standardError = errPipe;
        tarTask.standardOutput = [NSFileHandle fileHandleWithNullDevice];

        NSError *launchErr = nil;
        if (![tarTask launchAndReturnError:&launchErr]) {
            finish(nil, InstallerError(SPSoloistInstallerErrorExtractionFailed, launchErr.localizedDescription ?: @"Could not launch /usr/bin/tar"));
            return;
        }
        [token attachExtractionTask:tarTask];

        static const NSUInteger kMaxStderrBytes = 65536;
        NSMutableData *stderrData = [NSMutableData new];
        NSFileHandle *errReader = errPipe.fileHandleForReading;
        for (;;) {
            NSError *readErr = nil;
            NSData *chunk = [errReader readDataUpToLength:4096 error:&readErr];
            if (!chunk || chunk.length == 0) break;
            if (stderrData.length < kMaxStderrBytes) {
                NSUInteger remaining = kMaxStderrBytes - stderrData.length;
                if (chunk.length <= remaining) {
                    [stderrData appendData:chunk];
                } else {
                    [stderrData appendBytes:chunk.bytes length:remaining];
                }
            }
        }
        [errReader closeAndReturnError:nil];
        [tarTask waitUntilExit];
        [token clearExtractionTask:tarTask];

        if (token.isCancelled) {
            finish(nil, InstallerError(SPSoloistInstallerErrorCancelled, @"Soloist install cancelled"));
            return;
        }
        if (tarTask.terminationStatus != 0) {
            NSString *errText = [[NSString alloc] initWithData:stderrData encoding:NSUTF8StringEncoding];
            NSString *trimmed = [errText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            NSString *msg = trimmed.length
                ? [NSString stringWithFormat:@"tar extraction failed (%d): %@", tarTask.terminationStatus, trimmed]
                : [NSString stringWithFormat:@"tar extraction failed (%d)", tarTask.terminationStatus];
            finish(nil, InstallerError(SPSoloistInstallerErrorExtractionFailed, msg));
            return;
        }

        NSString *extractedBinary = FindExtractedSoloistBinary(extractDir);
        if (!extractedBinary.length) {
            finish(nil, InstallerError(SPSoloistInstallerErrorBinaryNotFound, @"Extracted archive does not contain a soloist binary"));
            return;
        }

        const char *binPath = extractedBinary.fileSystemRepresentation;
        struct stat preStat;
        if (lstat(binPath, &preStat) != 0 || !S_ISREG(preStat.st_mode) || preStat.st_nlink != 1) {
            finish(nil, InstallerError(SPSoloistInstallerErrorSignatureInvalid, @"Extracted soloist binary is not a single-link regular file"));
            return;
        }

        NSError *sigErr = nil;
        if (![SPSoloistInstaller verifyCodeSignatureAtPath:extractedBinary
                                            expectedTeamID:teamID
                                        expectedIdentifier:identifier
                                                     error:&sigErr]) {
            finish(nil, sigErr ?: InstallerError(SPSoloistInstallerErrorSignatureInvalid, @"Soloist signature verification failed"));
            return;
        }

        if (chmod(binPath, 0755) != 0) {
            int savedErrno = errno;
            finish(nil, InstallerError(SPSoloistInstallerErrorInstallFailed,
                                       [NSString stringWithFormat:@"chmod failed: %s", strerror(savedErrno)]));
            return;
        }

        struct stat postStat;
        if (lstat(binPath, &postStat) != 0 ||
            !S_ISREG(postStat.st_mode) ||
            postStat.st_nlink != 1 ||
            postStat.st_dev != preStat.st_dev ||
            postStat.st_ino != preStat.st_ino) {
            finish(nil, InstallerError(SPSoloistInstallerErrorSignatureInvalid, @"Extracted soloist binary changed after signature verification"));
            return;
        }

        if (token.isCancelled) {
            finish(nil, InstallerError(SPSoloistInstallerErrorCancelled, @"Soloist install cancelled"));
            return;
        }

        NSURL *destURL = [targetDir URLByAppendingPathComponent:@"soloist" isDirectory:NO];
        if (rename(binPath, destURL.fileSystemRepresentation) != 0) {
            int savedErrno = errno;
            finish(nil, InstallerError(SPSoloistInstallerErrorInstallFailed,
                                       [NSString stringWithFormat:@"Atomic install failed: %s", strerror(savedErrno)]));
            return;
        }

        finish(destURL.path, nil);
    }];

    [token attachTask:task];
    [task resume];
    return token;
}

@end
