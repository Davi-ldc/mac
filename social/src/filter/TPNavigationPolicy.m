#import "TPNavigationPolicy.h"

static NSString *const kTPInitialURLString = @"https://www.instagram.com/explore/";

static NSString *TPNormalizedPath(NSString *path) {
    if (path.length == 0) {
        return @"/";
    }
    NSString *lower = path.lowercaseString;
    if (![lower hasPrefix:@"/"]) {
        lower = [@"/" stringByAppendingString:lower];
    }
    return lower;
}

static NSArray<NSString *> *TPPathComponents(NSString *path) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *segment in [path componentsSeparatedByString:@"/"]) {
        if (segment.length > 0) {
            [parts addObject:segment];
        }
    }
    return parts;
}

static NSSet<NSString *> *TPReservedUsernames(void) {
    static NSSet<NSString *> *reserved;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        reserved = [NSSet setWithArray:@[
            @"highlights", @"explore", @"direct", @"reels", @"reel", @"stories",
            @"accounts", @"create", @"p", @"tv", @"challenge", @"two_factor",
            @"consent", @"oauth", @"api", @"graphql", @"about", @"legal",
            @"developer", @"web", @"logging", @"session", @"emails", @"privacy", @"terms",
            @"notifications",
        ]];
    });
    return reserved;
}

static NSSet<NSString *> *TPProfileSubtabs(void) {
    static NSSet<NSString *> *subtabs;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        subtabs = [NSSet setWithArray:@[
            @"reels", @"tagged", @"saved", @"followers", @"following", @"channel", @"guides",
        ]];
    });
    return subtabs;
}

static BOOL TPIsLoginAuthPath(NSString *normPath) {
    static NSArray<NSString *> *prefixes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        prefixes = @[
            @"/accounts/login",
            @"/accounts/signup",
            @"/accounts/emailsignup",
            @"/accounts/onetap",
            @"/accounts/password",
            @"/accounts/confirm_email",
            @"/accounts/suspended",
            @"/accounts/disabled",
            @"/accounts/two_factor",
            @"/accounts/logout",
            @"/accounts/meta_sso",
            @"/challenge",
            @"/two_factor",
            @"/consent",
            @"/oauth",
            @"/session/",
        ];
    });
    for (NSString *prefix in prefixes) {
        if ([normPath hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

@interface TPNavigationPolicy ()
@property (nonatomic, copy, readwrite, nullable) NSString *allowedReelID;
@property (nonatomic, copy, readwrite, nullable) NSString *allowedStoryOwner;
@property (nonatomic, assign, readwrite) BOOL allowProfileHighlights;
@property (nonatomic, copy, readwrite, nullable) NSString *originPath;
@property (nonatomic, copy, readwrite, nullable) NSString *lastAllowedPath;
@property (nonatomic, assign) BOOL completedInitialLanding;
@end

@implementation TPNavigationPolicy

+ (NSURL *)initialURL {
    return [NSURL URLWithString:kTPInitialURLString];
}

+ (nullable NSString *)normalizedUsername:(nullable NSString *)raw {
    if (raw.length == 0) {
        return nil;
    }
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([trimmed hasPrefix:@"@"]) {
        trimmed = [trimmed substringFromIndex:1];
    }
    NSString *lower = trimmed.lowercaseString;
    if (lower.length == 0 || lower.length > 30) {
        return nil;
    }
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        BOOL valid = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '.' || c == '_';
        if (!valid) {
            return nil;
        }
    }
    if ([TPReservedUsernames() containsObject:lower]) {
        return nil;
    }
    return lower;
}

+ (BOOL)isInstagramHost:(nullable NSString *)host {
    if (host.length == 0) {
        return NO;
    }
    NSString *h = host.lowercaseString;
    return [h isEqualToString:@"instagram.com"] ||
           [h hasSuffix:@".instagram.com"];
}

+ (BOOL)isAuthHost:(nullable NSString *)host {
    if (host.length == 0) {
        return NO;
    }
    NSString *h = host.lowercaseString;
    return [h isEqualToString:@"facebook.com"] ||
           [h hasSuffix:@".facebook.com"] ||
           [h isEqualToString:@"meta.com"] ||
           [h hasSuffix:@".meta.com"] ||
           [h isEqualToString:@"fbsbx.com"] ||
           [h hasSuffix:@".fbsbx.com"] ||
           [h isEqualToString:@"cdninstagram.com"] ||
           [h hasSuffix:@".cdninstagram.com"];
}

+ (BOOL)isAuthPath:(NSString *)path {
    NSString *p = TPNormalizedPath(path);
    if (TPIsLoginAuthPath(p)) {
        return YES;
    }
    return [p hasPrefix:@"/api/"] ||
           [p hasPrefix:@"/graphql"] ||
           [p hasPrefix:@"/logging/"] ||
           [p hasPrefix:@"/create/"];
}

+ (BOOL)isDirectPath:(NSString *)path {
    NSString *p = TPNormalizedPath(path);
    return [p isEqualToString:@"/direct"] || [p hasPrefix:@"/direct/"];
}

+ (BOOL)isDirectThreadPath:(NSString *)path {
    NSString *p = TPNormalizedPath(path);
    return [p hasPrefix:@"/direct/t/"] || [p hasPrefix:@"/direct/requests/"];
}

+ (nullable NSString *)profileUsernameFromPath:(NSString *)path {
    NSArray<NSString *> *parts = TPPathComponents(path);
    if (parts.count == 0 || parts.count > 2) {
        return nil;
    }
    NSString *user = [self normalizedUsername:parts[0]];
    if (!user) {
        return nil;
    }
    if (parts.count == 1) {
        return user;
    }
    return [TPProfileSubtabs() containsObject:parts[1].lowercaseString] ? user : nil;
}

+ (nullable NSString *)reelIDFromPath:(NSString *)path {
    NSArray<NSString *> *parts = TPPathComponents(path);
    if (parts.count < 2) {
        return nil;
    }
    NSString *candidate = nil;
    NSString *first = parts[0].lowercaseString;
    if ([first isEqualToString:@"reel"] || [first isEqualToString:@"reels"]) {
        candidate = parts[1];
    } else if (parts.count >= 3 && ![TPReservedUsernames() containsObject:first]) {
        NSString *second = parts[1].lowercaseString;
        if ([second isEqualToString:@"reel"] || [second isEqualToString:@"reels"]) {
            candidate = parts[2];
        }
    }
    if (!candidate) {
        return nil;
    }
    NSString *lower = candidate.lowercaseString;
    if ([lower isEqualToString:@"videos"] ||
        [lower isEqualToString:@"audio"] ||
        [lower isEqualToString:@"recent"]) {
        return nil;
    }
    return candidate;
}

+ (BOOL)isHighlightsStoryPath:(NSString *)path {
    NSArray<NSString *> *parts = TPPathComponents(path);
    return parts.count >= 2 &&
           [parts[0].lowercaseString isEqualToString:@"stories"] &&
           [parts[1].lowercaseString isEqualToString:@"highlights"];
}

+ (nullable NSString *)storyUsernameFromPath:(NSString *)path {
    NSArray<NSString *> *parts = TPPathComponents(path);
    if (parts.count < 2) {
        return nil;
    }
    if (![parts[0].lowercaseString isEqualToString:@"stories"]) {
        return nil;
    }
    NSString *second = parts[1].lowercaseString;
    if ([second isEqualToString:@"highlights"]) {
        return nil;
    }
    return second;
}

- (void)setSelfUsername:(nullable NSString *)selfUsername {
    _selfUsername = [[self.class normalizedUsername:selfUsername] copy];
}

- (void)setPaused:(BOOL)paused {
    _paused = paused;
    if (paused) {
        [self resetTransientAllowances];
    }
}

- (void)resetTransientAllowances {
    self.allowedReelID = nil;
    self.allowedStoryOwner = nil;
    self.allowProfileHighlights = NO;
    self.originPath = nil;
}

- (NSURL *)originReturnURL {
    if (self.originPath.length > 0 &&
        ([self.class isDirectPath:self.originPath] || [self.class profileUsernameFromPath:self.originPath] != nil)) {
        NSURLComponents *comps = [[NSURLComponents alloc] init];
        comps.scheme = @"https";
        comps.host = @"www.instagram.com";
        comps.path = self.originPath;
        if (comps.URL) {
            return comps.URL;
        }
    }
    return [self.class initialURL];
}

- (TPNavDecision)noteSPARoutePath:(NSString *)path {
    NSString *cleanPath = path.length == 0 ? @"/" : ([path hasPrefix:@"/"] ? path : [@"/" stringByAppendingString:path]);
    NSURLComponents *comps = [[NSURLComponents alloc] init];
    comps.scheme = @"https";
    comps.host = @"www.instagram.com";
    comps.path = cleanPath;
    NSURL *url = comps.URL;
    if (!url) {
        return TPNavDecisionAllow;
    }
    return [self evaluateURL:url fromURL:nil];
}

- (TPNavDecision)evaluateURL:(NSURL *)url fromURL:(nullable NSURL *)sourceURL {
    NSString *scheme = url.scheme.lowercaseString;
    if (scheme.length == 0 || [scheme isEqualToString:@"about"] || [scheme isEqualToString:@"blob"] || [scheme isEqualToString:@"data"]) {
        return TPNavDecisionAllow;
    }

    // Block deep links trying to bounce the user into the native Instagram app or App Store.
    if ([scheme isEqualToString:@"instagram"] ||
        [scheme isEqualToString:@"fb"] ||
        [scheme isEqualToString:@"itms-apps"] ||
        [scheme isEqualToString:@"itms-appss"]) {
        return TPNavDecisionCancel;
    }

    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) {
        return TPNavDecisionCancel;
    }

    NSString *host = url.host.lowercaseString;
    if ([self.class isAuthHost:host]) {
        self.completedInitialLanding = NO;
        self.lastAllowedPath = nil;
        [self resetTransientAllowances];
        return TPNavDecisionAllow;
    }
    if (![self.class isInstagramHost:host]) {
        return TPNavDecisionOpenExternal;
    }

    // l.instagram.com is Instagram's external link shim; open directly outside Tempo.
    if ([host isEqualToString:@"l.instagram.com"]) {
        return TPNavDecisionOpenExternal;
    }

    NSString *rawPath = url.path ?: @"/";
    NSString *normPath = TPNormalizedPath(rawPath);

    if (self.paused) {
        [self resetTransientAllowances];
        self.lastAllowedPath = normPath;
        return TPNavDecisionAllow;
    }

    if (TPIsLoginAuthPath(normPath)) {
        // Post-login redirects back to "/" must still land on Search once authentication completes.
        self.completedInitialLanding = NO;
        self.lastAllowedPath = nil;
        [self resetTransientAllowances];
        return TPNavDecisionAllow;
    }

    if ([self.class isAuthPath:normPath]) {
        return TPNavDecisionAllow;
    }

    if ([self.class isDirectPath:normPath]) {
        [self resetTransientAllowances];
        self.lastAllowedPath = normPath;
        self.completedInitialLanding = YES;
        return TPNavDecisionAllow;
    }

    // Reels tab or sub-feeds (/reels/, /reels/videos/, /reels/audio/) are always blocked.
    if ([normPath isEqualToString:@"/reels"] ||
        [normPath isEqualToString:@"/reels/"] ||
        [normPath hasPrefix:@"/reels/videos"] ||
        [normPath hasPrefix:@"/reels/audio"] ||
        [normPath hasPrefix:@"/reels/recent"]) {
        return TPNavDecisionRedirectToSearch;
    }

    // Only fall back to lastAllowedPath for SPA notifications (sourceURL == nil).
    // Explicit non-origin sourceURLs never inherit a stale Direct or Profile path.
    NSString *originCandidate = (sourceURL != nil) ? sourceURL.path : self.lastAllowedPath;

    // Specific reel (/reel/<id>/, /reels/<id>/, /<user>/reel/<id>/): allowed from a Direct thread
    // OR directly from a user's profile, and scroll-locked to that single tapped reel ID.
    NSString *reelID = [self.class reelIDFromPath:rawPath];
    if (reelID != nil) {
        if (self.allowedReelID != nil) {
            if ([self.allowedReelID isEqualToString:reelID]) {
                return TPNavDecisionAllowLockedReel;
            }
            return TPNavDecisionReturnToOrigin;
        }

        BOOL fromDirectThread = originCandidate.length > 0 && [self.class isDirectThreadPath:originCandidate];
        BOOL fromProfile = originCandidate.length > 0 && [self.class profileUsernameFromPath:originCandidate] != nil;
        if (fromDirectThread || fromProfile) {
            [self resetTransientAllowances];
            self.allowedReelID = reelID;
            NSString *originNorm = TPNormalizedPath(originCandidate);
            self.originPath = [originNorm hasSuffix:@"/"] ? originNorm : [originNorm stringByAppendingString:@"/"];
            self.lastAllowedPath = normPath;
            return TPNavDecisionAllowLockedReel;
        }
        return TPNavDecisionRedirectToSearch;
    }

    // Stories & Highlights: own story is always allowed; another person's stories and pinned
    // highlights are allowed ONLY when opened directly from that person's profile.
    if ([normPath isEqualToString:@"/stories"] || [normPath isEqualToString:@"/stories/"]) {
        return TPNavDecisionRedirectToSearch;
    }
    if ([self.class isHighlightsStoryPath:rawPath]) {
        NSString *originProfile = originCandidate.length > 0 ? [self.class profileUsernameFromPath:originCandidate] : nil;
        if (originProfile != nil) {
            [self resetTransientAllowances];
            self.allowedStoryOwner = originProfile;
            self.allowProfileHighlights = YES;
            self.originPath = [NSString stringWithFormat:@"/%@/", originProfile];
            self.lastAllowedPath = normPath;
            return TPNavDecisionAllow;
        }
        if (self.allowProfileHighlights) {
            self.lastAllowedPath = normPath;
            return TPNavDecisionAllow;
        }
        return TPNavDecisionRedirectToSearch;
    }
    NSString *storyUser = [self.class storyUsernameFromPath:rawPath];
    if (storyUser != nil) {
        if (self.selfUsername.length > 0 && [storyUser isEqualToString:self.selfUsername]) {
            [self resetTransientAllowances];
            self.lastAllowedPath = normPath;
            return TPNavDecisionAllow;
        }
        NSString *originProfile = originCandidate.length > 0 ? [self.class profileUsernameFromPath:originCandidate] : nil;
        if (originProfile != nil && [originProfile isEqualToString:storyUser]) {
            [self resetTransientAllowances];
            self.allowedStoryOwner = storyUser;
            self.allowProfileHighlights = NO;
            self.originPath = [NSString stringWithFormat:@"/%@/", originProfile];
            self.lastAllowedPath = normPath;
            return TPNavDecisionAllow;
        }
        if (self.allowedStoryOwner != nil) {
            if ([self.allowedStoryOwner isEqualToString:storyUser]) {
                self.lastAllowedPath = normPath;
                return TPNavDecisionAllow;
            }
            // Auto-advancing from one person's story to someone else's returns to their profile.
            return TPNavDecisionReturnToOrigin;
        }
        return TPNavDecisionRedirectToSearch;
    }

    // First root landing (cold or immediately post-login) redirects straight to Search.
    if ([normPath isEqualToString:@"/"]) {
        if (!self.completedInitialLanding) {
            self.completedInitialLanding = YES;
            return TPNavDecisionRedirectToSearch;
        }
        [self resetTransientAllowances];
        self.lastAllowedPath = normPath;
        return TPNavDecisionAllow;
    }

    if ([normPath hasPrefix:@"/explore"] || [self.class profileUsernameFromPath:rawPath] != nil) {
        self.completedInitialLanding = YES;
    }

    [self resetTransientAllowances];
    self.lastAllowedPath = normPath;
    return TPNavDecisionAllow;
}

@end
