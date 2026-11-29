// Official Spotify Soloist binary installer with Security.framework signature verification and 90-day build expiry helpers.
#import <Foundation/Foundation.h>

#import "net/client.h"

NS_ASSUME_NONNULL_BEGIN

extern NSString *const SPSoloistDownloadURLString;
extern NSString *const SPSoloistExpectedTeamID;
extern NSString *const SPSoloistExpectedIdentifier;
extern NSString *const SPSoloistInstallerErrorDomain;

typedef NS_ENUM(NSInteger, SPSoloistInstallerErrorCode) {
    SPSoloistInstallerErrorCancelled = 1,
    SPSoloistInstallerErrorDownloadFailed = 2,
    SPSoloistInstallerErrorExtractionFailed = 3,
    SPSoloistInstallerErrorBinaryNotFound = 4,
    SPSoloistInstallerErrorSignatureInvalid = 5,
    SPSoloistInstallerErrorInstallFailed = 6,
};

@interface SPSoloistInstaller : NSObject
/// Archive download URL (defaults to `SPSoloistDownloadURLString`; overridable in tests).
@property (nonatomic, copy) NSURL *downloadURL;
/// Expected Apple Developer Team ID verified via Security.framework (defaults to `SPSoloistExpectedTeamID`).
@property (nonatomic, copy) NSString *expectedTeamID;
/// Expected code-signing identifier verified via Security.framework (defaults to `SPSoloistExpectedIdentifier`).
@property (nonatomic, copy) NSString *expectedIdentifier;

/// Default installation directory (`~/Library/Application Support/Spotify Native/soloist`).
+ (NSURL *)defaultInstallDirectory;
/// Default installed Soloist executable URL (`.../soloist/soloist`).
+ (NSURL *)defaultBinaryURL;

/// Parses the YYYY-MM-DD build date from `soloist --version` output (UTC midnight).
+ (nullable NSDate *)parseBuildDateFromVersionOutput:(NSString *)output;
/// Computes the 90-day build expiry date (`buildDate + 90 days`).
+ (NSDate *)expiryDateForBuildDate:(NSDate *)buildDate;
/// Computes whole days remaining before the 90-day Soloist build expires relative to `now` (negative when expired).
+ (NSInteger)daysRemainingForBuildDate:(NSDate *)buildDate now:(NSDate *)now;

/// Verifies the Mach-O code signature at `binaryPath` using macOS Security.framework (`SecStaticCodeCreateWithPath` +
/// `SecRequirementCreateWithString`) without spawning a `codesign` subprocess.
+ (BOOL)verifyCodeSignatureAtPath:(NSString *)binaryPath
                   expectedTeamID:(NSString *)teamID
               expectedIdentifier:(NSString *)identifier
                            error:(NSError *_Nullable *_Nullable)error;

/// Downloads the Soloist tar.gz archive (URLCache = nil), safely extracts into a staging subdirectory via `/usr/bin/tar`,
/// verifies the Security.framework signature BEFORE atomically moving the binary into place, and cleans up staging.
- (SPCancelToken *)downloadAndInstallToDirectory:(NSURL *)installDir
                                      urlSession:(nullable NSURLSession *)session
                                      completion:(void (^)(NSString *_Nullable installedPath, NSError *_Nullable error))completion;
@end

NS_ASSUME_NONNULL_END
