// Milestone 2 headless UI, render, zero-cache image lifetime, instant search, and lifecycle self-tests.
#import "test.h"
#import "mockserver.h"

#import "app/app.h"
#import "audio/fairplay.h"
#import "auth/auth.h"
#import "auth/keychain.h"
#import "net/client.h"
#import "render/icons.h"
#import "render/images.h"
#import "render/waveform.h"
#import "store/store.h"
#import "theme/theme.h"
#import "ui/detail/detail.h"
#import "ui/home/home.h"
#import "ui/kit/controls.h"
#import "ui/kit/grid.h"
#import "ui/kit/list.h"
#import "ui/library/library.h"
#import "ui/player/player.h"
#import "ui/prefs/prefs.h"
#import "ui/search/search.h"
#import "ui/shell/header.h"
#import "ui/shell/shell.h"

#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <sqlite3.h>

static CGImageRef MakeSyntheticCGImage(int width, int height) CF_RETURNS_RETAINED {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)width, (size_t)height, 8, (size_t)width * 4, cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(ctx, 0.11, 0.72, 0.33, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, width, height));
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    return img;
}

static NSData *MakeSyntheticPNG(int width, int height) {
    CGImageRef img = MakeSyntheticCGImage(width, height);
    NSMutableData *out = [NSMutableData new];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out,
                                                                  (__bridge CFStringRef)UTTypePNG.identifier,
                                                                  1, NULL);
    CGImageDestinationAddImage(dest, img, NULL);
    CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(img);
    return out;
}

static SPTrack *MakeUITrack(NSString *tid, NSString *name, NSString *artist, NSString *album) {
    return [[SPTrack alloc] initWithTrackID:tid
                                        uri:[NSString stringWithFormat:@"spotify:track:%@", tid]
                                       name:name
                                    albumID:@"alb1"
                                  albumName:album
                                   artistID:@"art1"
                                 artistName:artist
                                artistNames:@[ artist ]
                                 durationMs:210000
                                trackNumber:1
                                 discNumber:1
                                 artworkURL:nil
                            artworkSmallURL:nil
                                   playable:YES
                           unplayableReason:nil];
}

static SPStore *MakeSampleStore(NSUInteger trackCount) {
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    NSMutableArray<SPTrack *> *tracks = [NSMutableArray arrayWithCapacity:trackCount];
    NSMutableArray<NSString *> *ids = [NSMutableArray arrayWithCapacity:trackCount];
    for (NSUInteger i = 0; i < trackCount; i++) {
        NSString *tid = [NSString stringWithFormat:@"t-%lu", (unsigned long)i];
        NSString *name = (i == 0) ? @"Around the World" : (i == 1 ? @"Digital Love" : [NSString stringWithFormat:@"Track %lu", (unsigned long)i]);
        NSString *artist = (i <= 1) ? @"Daft Punk" : [NSString stringWithFormat:@"Artist %lu", (unsigned long)(i % 10)];
        [tracks addObject:MakeUITrack(tid, name, artist, @"Discovery")];
        [ids addObject:tid];
    }
    [store upsertTracks:tracks];
    [store setLibraryTrackIDs:ids addedAtByID:nil];

    SPAlbum *al = [[SPAlbum alloc] initWithAlbumID:@"alb1" uri:@"spotify:album:alb1" name:@"Discovery" albumType:@"ALBUM"
                                          artistID:@"art1" artistName:@"Daft Punk" artistNames:@[ @"Daft Punk" ]
                                       releaseDate:@"2001-03-12" artworkURL:nil artworkSmallURL:nil
                                          trackIDs:@[ @"t-0", @"t-1" ] totalTrackCount:2 totalDurationMs:420000 detailsLoaded:YES];
    [store upsertAlbums:@[ al ]];
    [store setLibraryAlbumIDs:@[ @"alb1" ] addedAtByID:nil];

    SPShelfItem *si = [[SPShelfItem alloc] initWithKind:SPShelfItemAlbum entityID:@"alb1" title:@"Discovery" subtitle:@"Daft Punk" artworkURL:nil];
    SPHomeShelf *sh = [[SPHomeShelf alloc] initWithShelfID:@"recent" title:@"Recently Played" isRecentlyPlayed:YES items:@[ si ]];
    [store applyHomePage:[[SPHomePage alloc] initWithShelves:@[ sh ] albums:@[ al ] artists:@[] playlists:@[]]];
    SPFlushChanges();
    return store;
}

#pragma mark - Render: Zero-Cache Images & Post-CA Deferred Release

SP_TEST(RenderImagesZeroCacheSharingAndPostCALifetime) {
    NSData *png = MakeSyntheticPNG(64, 64);
    __block NSUInteger fetchCount = 0;
    SPSetImageFetcher(^(NSURL *url, void (^completion)(NSData *data)) {
        (void)url;
        fetchCount++;
        completion(png);
    });

    NSURL *url = [NSURL URLWithString:@"https://i.scdn.co/image/test-art-1"];
    NSView *v1 = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 64, 64)];
    NSView *v2 = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 64, 64)];
    NSView *child = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 32, 32)];
    [v1 addSubview:child];

    (void)[v1.imageHolder imageWithURL:url pixels:64];
    (void)[v2.imageHolder imageWithURL:url pixels:64];

    BOOL loaded = SPWaitUntil(1.0, ^BOOL {
        return SPImageLoadsInFlight() == 0 && [v1.imageHolder imageWithURL:url pixels:64] != NULL;
    });
    SPExpect(loaded, @"image decoded in background");
    SPExpectEqualInt(fetchCount, 1, "shared URL+size fetches only once across two views");

    CGImageRef img1 = [v1.imageHolder imageWithURL:url pixels:64];
    CGImageRef img2 = [v2.imageHolder imageWithURL:url pixels:64];
    SPExpect(img1 != NULL && img1 == img2, @"both views share the exact same CGImageRef");
    SPExpectEqualInt(SPImageLiveCount(), 1, "weak map tracks exactly 1 live shared bitmap");

    // Release on both views: deferred until kCFRunLoopBeforeWaiting (order 2500000, AFTER CA commit at 2000000).
    // Immediate re-acquire in the same run-loop turn must hit the still-alive bitmap without re-fetching!
    SPReleaseViewImages(v1);
    SPReleaseViewImages(v2);
    SPExpect(SPImageDeferredReleaseCount() >= 2, @"deferred releases queued before run-loop waits");

    CGImageRef reacquired = [v1.imageHolder imageWithURL:url pixels:64];
    SPExpect(reacquired == img1, @"same-frame redraw re-acquires bitmap without flash or re-download");
    SPExpectEqualInt(fetchCount, 1, "still only 1 fetch after same-frame re-acquire");

    // Now truly drop all holders and let the run loop pass kCFRunLoopBeforeWaiting (order 2500000).
    @autoreleasepool {
        SPReleaseViewImages(v1);
        SPReleaseViewImages(v2);
        v1 = nil;
        v2 = nil;
        child = nil;
    }
    BOOL freed = SPWaitUntil(0.5, ^BOOL { return SPImageLiveCount() == 0; });
    SPExpect(freed, @"zero-cache bitmap released after post-CA observer once no holder remains (live=%lu)",
             (unsigned long)SPImageLiveCount());
    SPSetImageFetcher(nil);
}

#pragma mark - Render: 30 fps Waveform Pause on Pause & Occlusion

SP_TEST(RenderWaveformPauseOnPauseAndOcclusion) {
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 200, 100)
                                                styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.releasedWhenClosed = NO;
    SPWaveformView *wf = [[SPWaveformView alloc] initWithFrame:NSMakeRect(10, 10, 14, 14)];
    [win.contentView addSubview:wf];
    // Offscreen test window reports occluded until cleared; simulate visible window state explicitly.
    wf.occluded = NO;
    wf.playing = YES;
    SPExpect(wf.isAnimating, @"waveform animates when visible and playing");

    wf.playing = NO;
    SPExpect(!wf.isAnimating, @"waveform pauses automatically when playback pauses");

    wf.playing = YES;
    SPExpect(wf.isAnimating, @"waveform resumes when playback resumes");

    wf.occluded = YES;
    SPExpect(!wf.isAnimating, @"waveform pauses automatically when window is occluded");

    wf.occluded = NO;
    SPExpect(wf.isAnimating, @"waveform resumes when window becomes visible again");

    [wf removeFromSuperview];
    SPExpect(!wf.isAnimating, @"waveform stops when removed from window");
    [win close];
}

#pragma mark - UI Kit: Virtualized List Recycling Without Blank Subviews

@interface SPTestLayeredChildRow : SPListRowView
@property (nonatomic, readonly) NSView *layeredChild;
@property (nonatomic, copy, nullable) NSString *boundText;
@end

@implementation SPTestLayeredChildRow
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _layeredChild = [[NSView alloc] initWithFrame:NSMakeRect(4, 4, 24, 24)];
    _layeredChild.wantsLayer = YES;
    [self addSubview:_layeredChild];
    return self;
}
@end

@interface SPTestVirtualList : SPListView
@property (nonatomic) NSUInteger lastActivatedIndex;
@end

@implementation SPTestVirtualList
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _lastActivatedIndex = NSNotFound;
    return self;
}
- (SPListRowView *)makeRow { return [[SPTestLayeredChildRow alloc] initWithFrame:NSZeroRect]; }
- (CGFloat)heightOfIndex:(NSUInteger)index width:(CGFloat)width { (void)index; (void)width; return 40.0; }
- (void)showIndex:(NSUInteger)index inRow:(SPTestLayeredChildRow *)row {
    row.boundText = [NSString stringWithFormat:@"Item %lu", (unsigned long)index];
}
- (void)didActivateIndex:(NSUInteger)index { _lastActivatedIndex = index; }
@end

SP_TEST(UIKitListVirtualizationRecyclingNoBlankSubviews) {
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 500, 400)
                                                styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.releasedWhenClosed = NO;
    SPTestVirtualList *list = [[SPTestVirtualList alloc] initWithFrame:NSMakeRect(0, 0, 500, 400)];
    [win.contentView addSubview:list];

    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:1000];
    for (NSUInteger i = 0; i < 1000; i++) [keys addObject:[NSString stringWithFormat:@"k-%lu", (unsigned long)i]];
    [list showKeys:keys];
    [win.contentView layoutSubtreeIfNeeded];

    SPExpect(list.visibleRowCount > 0 && list.visibleRowCount < 30,
             @"virtualized list renders only visible+overscan rows (got %lu)", (unsigned long)list.visibleRowCount);
    SPTestLayeredChildRow *row0 = (SPTestLayeredChildRow *)[list rowAtIndex:0];
    SPExpect(row0 != nil && !row0.wantsLayer, @"static list row has zero wantsLayer bloat");
    SPExpectEqualStr(row0.boundText, @"Item 0", "row 0 bound");

    // Give layered child fake contents, then scroll far away so rows recycle and dequeue cleanly.
    CGImageRef dummyImg = MakeSyntheticCGImage(8, 8);
    row0.layeredChild.layer.contents = (__bridge id)dummyImg;
    CGImageRelease(dummyImg);
    row0.layeredChild.needsDisplay = NO;

    [list scrollToY:12000.0];
    SPTestLayeredChildRow *row300 = (SPTestLayeredChildRow *)[list rowAtIndex:300];
    SPExpect(row300 != nil, @"scrolled row 300 materialized");
    SPExpectEqualStr(row300.boundText, @"Item 300", "reused row rebound to Item 300");
    SPExpect(row300.needsDisplay && row300.layeredChild.needsDisplay,
             @"recycled row and subviews marked needsDisplay=YES so recycled rows never go blank");

    // Keyboard Down + Return navigation.
    list.selectedIndex = 300;
    NSEvent *downEvt = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
                                    windowNumber:win.windowNumber context:nil
                                      characters:[NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey]
                     charactersIgnoringModifiers:[NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey]
                                       isARepeat:NO keyCode:125];
    [list keyDown:downEvt];
    SPExpectEqualInt(list.selectedIndex, 301, "Down arrow moves selection to 301");

    NSEvent *retEvt = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
                                   windowNumber:win.windowNumber context:nil characters:@"\r"
                    charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36];
    [list keyDown:retEvt];
    SPExpectEqualInt(list.lastActivatedIndex, 301, "Return activates selected row");

    [win close];
}

#pragma mark - UI Kit: Responsive Card Grid Virtualization

SP_TEST(UIKitCardGridResponsiveColumns) {
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1100, 500)
                                                styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.releasedWhenClosed = NO;
    SPCardGridView *grid = [[SPCardGridView alloc] initWithFrame:NSMakeRect(0, 0, 1100, 500)];
    [win.contentView addSubview:grid];

    NSMutableArray<SPCardItem *> *items = [NSMutableArray arrayWithCapacity:80];
    for (NSUInteger i = 0; i < 80; i++) {
        [items addObject:[[SPCardItem alloc] initWithKey:[NSString stringWithFormat:@"c-%lu", (unsigned long)i]
                                                   title:[NSString stringWithFormat:@"Album %lu", (unsigned long)i]
                                                subtitle:@"Artist"
                                              artworkURL:nil circular:NO
                                              contextURI:@"spotify:album:alb1"
                                       representedObject:nil]];
    }
    grid.items = items;
    [win.contentView layoutSubtreeIfNeeded];
    NSUInteger wideCols = grid.columnCount;
    SPExpect(wideCols >= 4, @"wide grid computes multiple responsive columns (%lu)", (unsigned long)wideCols);
    SPExpect(grid.visibleCellCount < 80, @"card grid virtualizes offscreen items (%lu visible)", (unsigned long)grid.visibleCellCount);

    grid.frame = NSMakeRect(0, 0, 420, 500);
    [grid layoutSubtreeIfNeeded];
    SPExpect(grid.columnCount < wideCols && grid.columnCount >= 1, @"narrow resize reduces column count cleanly");
    [win close];
}

#pragma mark - UI: Single-Row Heart Redraw Scoping

SP_TEST(UISingleRowHeartRedrawInFavorites) {
    SPStore *store = MakeSampleStore(40);
    SPAlbum *richAlb = [[SPAlbum alloc] initWithAlbumID:@"alb-heart"
                                                    uri:@"spotify:album:alb-heart"
                                                   name:@"Heart Album"
                                              albumType:@"ALBUM"
                                               artistID:@"art1"
                                             artistName:@"Daft Punk"
                                            artistNames:@[ @"Daft Punk" ]
                                            releaseDate:@"2001-03-12"
                                             artworkURL:nil
                                        artworkSmallURL:nil
                                               trackIDs:@[ @"t-0", @"t-1", @"t-2", @"t-3" ]
                                        totalTrackCount:4
                                        totalDurationMs:840000
                                          detailsLoaded:YES];
    [store upsertAlbums:@[ richAlb ]];

    SPMemorySecretStore *secrets = [SPMemorySecretStore new];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:secrets];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;

    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:nil connectClient:nil defaults:nil];
    SPWindow *win = [shell ensureWindow];

    // 1. Single-row heart redraw in an Album track list rebinds ONLY the toggled row.
    [shell openAlbumWithID:@"alb-heart"];
    [win.contentView layoutSubtreeIfNeeded];
    SPAlbumDetailView *albView = (SPAlbumDetailView *)shell.currentContentView;
    SPExpect([albView isKindOfClass:SPAlbumDetailView.class], @"Album view mounted");
    SPTrackRowView *row0 = (SPTrackRowView *)[albView.trackList rowAtIndex:0];
    SPTrackRowView *row1 = (SPTrackRowView *)[albView.trackList rowAtIndex:1];
    SPTrackRowView *row2 = (SPTrackRowView *)[albView.trackList rowAtIndex:2];
    SPTrackRowView *row3 = (SPTrackRowView *)[albView.trackList rowAtIndex:3];
    SPExpect(row0 && row1 && row2 && row3, @"first four album track rows visible");
    SPExpect(row2.heartButton.favorited, @"row 2 starts favorited");
    NSUInteger b0 = row0.bindCount, b1 = row1.bindCount, b2 = row2.bindCount, b3 = row3.bindCount;

    [shell toggleFavoriteTrackID:row2.track.trackID];
    SPFlushChanges();
    SPExpect(!row2.heartButton.favorited, @"row 2 heart toggled off");
    SPExpectEqualInt(row2.bindCount, b2 + 1, "target row rebound exactly once");
    SPExpectEqualInt(row0.bindCount, b0, "sibling row 0 untouched");
    SPExpectEqualInt(row1.bindCount, b1, "sibling row 1 untouched");
    SPExpectEqualInt(row3.bindCount, b3, "sibling row 3 untouched");

    // 2. Unfavoriting inside Liked Songs immediately removes the row from SPFavoritesView.
    [shell openFavorites];
    [win.contentView layoutSubtreeIfNeeded];
    SPFavoritesView *fav = (SPFavoritesView *)shell.currentContentView;
    SPExpect([fav isKindOfClass:SPFavoritesView.class], @"Liked Songs view mounted");
    NSUInteger countBefore = fav.trackList.tracks.count;
    NSString *removedID = fav.trackList.tracks[1].trackID;
    [shell toggleFavoriteTrackID:removedID];
    SPFlushChanges();
    SPExpectEqualInt(fav.trackList.tracks.count, countBefore - 1, "unfavoriting immediately removed row in Liked Songs");
    SPExpectEqualInt([fav.trackList indexOfKey:removedID], NSNotFound, "unfavorited track absent from Liked Songs list");

    [shell closeWindowReleasingViews];
}

#pragma mark - UI: Always-Active Global Search from Home (1-Click Focus + Instant Local + Debounced Remote)

SP_TEST(UISearchClickFromHomeInstantLocalAndDebouncedRemote) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock server started");

    __block int remoteDesktopHits = 0;
    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        if ([req.path containsString:@"/pathfinder/v2/query"]) {
            NSDictionary *body = req.jsonBody;
            NSString *op = [body[@"operationName"] isKindOfClass:NSString.class] ? body[@"operationName"] : @"";
            if ([op isEqualToString:@"searchDesktop"]) {
                remoteDesktopHits++;
                NSDictionary *payload = @{
                    @"data" : @{
                        @"searchV2" : @{
                            @"tracksV2" : @{
                                @"totalCount" : @1,
                                @"items" : @[ @{
                                    @"item" : @{
                                        @"data" : @{
                                            @"uri" : @"spotify:track:remote1",
                                            @"name" : @"Daftendirekt (Remote)",
                                            @"duration" : @{ @"totalMilliseconds" : @164000 },
                                            @"artists" : @{ @"items" : @[ @{ @"uri" : @"spotify:artist:art1", @"profile" : @{ @"name" : @"Daft Punk" } } ] },
                                            @"albumOfTrack" : @{ @"uri" : @"spotify:album:alb9", @"name" : @"Homework" },
                                        }
                                    }
                                } ]
                            },
                            @"artists" : @{ @"totalCount" : @0, @"items" : @[] },
                            @"albumsV2" : @{ @"totalCount" : @0, @"items" : @[] },
                            @"playlists" : @{ @"totalCount" : @0, @"items" : @[] },
                            @"topResultsV2" : @{ @"itemsV2" : @[] },
                        }
                    }
                };
                return [SPMockResponse responseWithStatus:200 json:payload];
            }
            if ([op isEqualToString:@"searchSuggestions"]) {
                NSDictionary *payload = @{
                    @"data" : @{
                        @"searchV2" : @{
                            @"topResultsV2" : @{
                                @"itemsV2" : @[ @{ @"item" : @{ @"__typename" : @"SearchAutocompleteQuery", @"text" : @"daft punk homework" } } ]
                            }
                        }
                    }
                };
                return [SPMockResponse responseWithStatus:200 json:payload];
            }
        }
        return [SPMockResponse responseWithStatus:200 json:@{}];
    };

    SPStore *store = MakeSampleStore(20);
    SPMemorySecretStore *secrets = [SPMemorySecretStore new];
    SPSessionBlob *blob = [[SPSessionBlob alloc] initWithAccessToken:@"tok" refreshToken:@"ref"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                            username:@"u" deviceID:@"dev1"
                                                         clientToken:@"ct" clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:secrets session:blob urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.pathfinderURL = [server urlForPath:@"/pathfinder/v2/query"];

    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;

    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:net connectClient:nil defaults:nil];
    shell.searchController.debounceInterval = 0.04;
    SPWindow *win = [shell ensureWindow];
    [win.contentView layoutSubtreeIfNeeded];

    // Verify we start on Home.
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "shell opens on Home");

    // 1-click directly on toolbar search field while on Home.
    NSEvent *click = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(10, 10)
                                   modifierFlags:0 timestamp:0 windowNumber:win.windowNumber context:nil
                                     eventNumber:1 clickCount:1 pressure:1.0];
    [shell.toolbarSearchField mouseDown:click];
    SPExpect(shell.toolbarSearchField.isFocused, @"single click on toolbar search from Home focuses immediately");

    // Typing immediately switches to Search and populates <1 ms local library results before network returns.
    [shell.toolbarSearchField typeString:@"daft"];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteSearch, "typing switches straight to Search screen");
    SPSearchView *sv = (SPSearchView *)shell.currentContentView;
    SPExpect([sv isKindOfClass:SPSearchView.class], @"Search view mounted");
    SPExpect(sv.results != nil && sv.results.isLocalOnly, @"local results appear synchronously");
    NSArray<SPTrack *> *localTracks = sv.results.tracks;
    SPExpect(localTracks.count >= 2, @"local matches found Daft Punk tracks immediately");

    // Wait for debounced remote searchDesktop to append new remote matches after local rows.
    BOOL remoteMerged = SPWaitUntil(1.5, ^BOOL {
        return sv.results && !sv.results.isLocalOnly && sv.results.tracks.count == localTracks.count + 1 &&
               [sv.results.tracks.firstObject.trackID isEqualToString:localTracks.firstObject.trackID] &&
               [sv.results.tracks.lastObject.trackID isEqualToString:@"remote1"];
    });
    SPExpect(remoteMerged, @"remote searchDesktop merged into Search view (hits=%d)", remoteDesktopHits);
    SPExpectEqualInt(sv.results.suggestions.count, 0, "dead searchSuggestions endpoint not fetched");

    // Escape clears search and returns cleanly to Home.
    [shell.toolbarSearchField clearAndResign:YES];
    if (shell.toolbarSearchField.onEscape) shell.toolbarSearchField.onEscape();
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "Escape returns cleanly to Home");

    [shell closeWindowReleasingViews];
    [server stop];
}

#pragma mark - UI: Space Play/Pause Outside Text Fields vs Inside Search Field

SP_TEST(UISpacePlayPauseOutsideTextFieldsVsInsideSearchField) {
    SPStore *store = MakeSampleStore(5);
    SPMemorySecretStore *secrets = [SPMemorySecretStore new];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:secrets];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;

    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:nil connectClient:nil defaults:nil];
    SPWindow *win = [shell ensureWindow];
    [engine playTrackURIs:@[ @"spotify:track:t-0" ] completion:nil];
    SPFlushChanges();
    SPExpect(engine.playbackState.isPlaying, @"engine starts playing");

    NSEvent *spaceEvt = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
                                     windowNumber:win.windowNumber context:nil characters:@" "
                      charactersIgnoringModifiers:@" " isARepeat:NO keyCode:49];

    // Focus NOT in a text field -> Space toggles play/pause.
    [win makeFirstResponder:win.contentView];
    SPExpect([win handleKeyEvent:spaceEvt], @"Space handled as Play/Pause outside text fields");
    SPFlushChanges();
    SPExpect(!engine.playbackState.isPlaying, @"playback paused by Space");

    SPExpect([win handleKeyEvent:spaceEvt], @"Second Space resumes playback");
    SPFlushChanges();
    SPExpect(engine.playbackState.isPlaying, @"playback resumed by Space");

    // Focus IN toolbar search field -> Space must NOT toggle playback.
    [shell focusSearchFieldSelectingAll:NO];
    SPExpect([win isEditingText], @"window detects active text field editor");
    SPExpect(![win handleKeyEvent:spaceEvt], @"Space ignored by global play/pause while typing in search field");
    SPExpect(engine.playbackState.isPlaying, @"playback state unchanged while typing Space in search field");

    [shell closeWindowReleasingViews];
}

#pragma mark - UI: Window Close Keeps Audio Alive & Drops Views

SP_TEST(UIWindowCloseKeepsAudioAliveAndDropsViews) {
    SPStore *store = MakeSampleStore(10);
    SPMemorySecretStore *secrets = [SPMemorySecretStore new];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:secrets];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;

    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:nil connectClient:nil defaults:nil];
    [shell ensureWindow];
    [engine playTrackURIs:@[ @"spotify:track:t-0", @"spotify:track:t-1" ] completion:nil];
    SPFlushChanges();
    SPExpect(shell.isWindowOpen && engine.playbackState.isPlaying, @"window open and audio playing");

    // Simulate Cmd+W / red close button.
    [shell closeWindowReleasingViews];
    SPExpect(!shell.isWindowOpen, @"window closed");
    SPExpect(shell.currentContentView == nil && shell.sidebarView == nil && shell.playerBarView == nil,
             @"UI views released on window close");
    SPExpect(engine.playbackState.isPlaying, @"audio engine stays alive and playing after window close");

    // Reopen window from Dock click -> UI restores from live store.
    [shell ensureWindow];
    SPExpect(shell.isWindowOpen && shell.currentContentView != nil, @"window reopens cleanly");
    SPExpect(engine.playbackState.isPlaying, @"playback continues across window reopen");
    [shell closeWindowReleasingViews];
}

#pragma mark - UI: Preferences Conditional Soloist Key & App Menu Bar

SP_TEST(UIPrefsSoloistKeyConditionalAndMenuBar) {
    SPStore *store = MakeSampleStore(3);
    SPPreferencesWindowController *prefs = [[SPPreferencesWindowController alloc] initWithStore:store];
    prefs.activeEngineKind = SPAudioEngineKindFairPlay;
    prefs.soloistKeyMissingOrFailed = YES;
    [prefs refreshState];
    SPExpect(!prefs.soloistKeySectionVisible, @"Soloist key UI hidden by default when FairPlay is active");
    SPExpect(!prefs.soloistChangeKeyButtonVisible, @"Change Key button hidden when FairPlay is active");

    // Verify the 3-option Audio Engine picker dropdown is gone from Playback settings.
    NSView *pane = prefs.window.contentView;
    BOOL sawEnginePicker = NO;
    NSMutableArray<NSView *> *queue = [NSMutableArray arrayWithObject:pane];
    while (queue.count) {
        NSView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([v respondsToSelector:@selector(title)]) {
            NSString *t = [v valueForKey:@"title"];
            if ([t isKindOfClass:NSString.class] && ([t containsString:@"FairPlay Native"] || [t containsString:@"Soloist Fallback"])) {
                sawEnginePicker = YES;
            }
        }
        [queue addObjectsFromArray:v.subviews];
    }
    SPExpect(!sawEnginePicker, @"Playback settings does not expose 3-option audio engine dropdown");

    prefs.activeEngineKind = SPAudioEngineKindSoloist;
    [prefs refreshState];
    SPExpect(prefs.soloistKeySectionVisible, @"Soloist key UI shown when Soloist fallback is active and key missing/failed");

    prefs.soloistKeyMissingOrFailed = NO;
    [prefs refreshState];
    SPExpect(!prefs.soloistKeySectionVisible, @"Soloist key UI hidden once Soloist key is present and working");
    [prefs close];

    SPAppController *app = [SPAppController new];
    NSMenu *menu = [app buildMainMenu];
    SPExpectEqualInt(menu.numberOfItems, 5, "menu bar has Spotify Native, Edit, View, Playback, Window");
    NSMenu *edit = [menu itemWithTitle:@"Edit"].submenu;
    SPExpect([edit itemWithTitle:@"Copy"].action == @selector(copy:), @"Edit menu wires Copy");
    SPExpect([edit itemWithTitle:@"Paste"].action == @selector(paste:), @"Edit menu wires Paste");
    SPExpect([edit itemWithTitle:@"Select All"].action == @selector(selectAll:), @"Edit menu wires Select All");
    NSMenu *view = [menu itemWithTitle:@"View"].submenu;
    SPExpect([view itemWithTitle:@"Search"] != nil, @"View menu includes Search (Cmd+K)");
    NSMenu *winMenu = [menu itemWithTitle:@"Window"].submenu;
    SPExpect([winMenu itemWithTitle:@"Close Window"] != nil, @"Window menu includes Close Window (Cmd+W)");
}

SP_TEST(RenderImagesFailureRetryAndMapKeyCleanup) {
    NSURL *dir = SPTestTempDirectory(@"img-retry");
    NSURL *url = [dir URLByAppendingPathComponent:@"retry.png"];
    NSData *validPNG = MakeSyntheticPNG(64, 64);

    __block int attempts = 0;
    SPSetImageRetryBackoff(0.0);
    SPSetImageFetcher(^(NSURL *reqURL, void (^completion)(NSData *data)) {
        (void)reqURL;
        attempts++;
        if (attempts == 1) {
            completion(nil); // Simulate transient network failure.
        } else {
            completion(validPNG);
        }
    });

    NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 64, 64)];
    SPExpect([v.imageHolder imageWithURL:url pixels:64.0] == NULL, @"first attempt starts loading");
    SPExpect(SPWaitUntil(2.0, ^BOOL { return attempts == 1 && SPImageLoadsInFlight() == 0; }), @"first failed load finished");

    // Must NOT stay poisoned — second request retries and decodes cleanly (BP-M3).
    (void)[v.imageHolder imageWithURL:url pixels:64.0];
    SPExpect(SPWaitUntil(2.0, ^BOOL { return attempts == 2 && SPImageLoadsInFlight() == 0; }), @"second attempt retried");
    CGImageRef decoded = [v.imageHolder imageWithURL:url pixels:64.0];
    SPExpect(decoded != NULL, @"retry succeeded with decoded bitmap");

    // Releasing images and draining post-CA observer must prune strong keys from gPictures (BP-M3).
    [v.imageHolder removeAllImages];
    SPWaitUntil(0.15, ^BOOL { return SPImageLiveCount() == 0 && SPImageMapKeyCount() == 0; });
    SPExpectEqualInt(SPImageLiveCount(), 0, "live bitmaps dropped to 0");
    SPExpectEqualInt(SPImageMapKeyCount(), 0, "dead strong keys pruned from gPictures map table");

    SPSetImageFetcher(nil);
    SPSetImageRetryBackoff(5.0);
}

SP_TEST(UIFocusResignationCmdArrowArtistDetailScrollAndUXRegressions) {
    SPStore *store = MakeSampleStore(12);
    // Attach top tracks & discography to art-0 for Artist Detail verification (UX-H3).
    SPArtist *richArtist = [[SPArtist alloc] initWithArtistID:@"art-0"
                                                          uri:@"spotify:artist:art-0"
                                                         name:@"Daft Punk"
                                                   artworkURL:nil
                                              artworkSmallURL:nil
                                                     albumIDs:@[ @"alb1" ]
                                                  topTrackIDs:@[ @"t-0", @"t-1", @"t-2" ]
                                                detailsLoaded:YES];
    [store upsertArtists:@[ richArtist ]];

    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new]];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:nil connectClient:nil defaults:nil];
    SPWindow *win = [shell ensureWindow];
    [win.contentView layoutSubtreeIfNeeded];

    // 1. Focus search -> type -> navigate to Artist Detail -> search focus MUST resign so Space pauses (UX-H1).
    [shell.toolbarSearchField focusSelectingAll:NO];
    [shell.toolbarSearchField typeString:@"daft"];
    SPExpect(win.isEditingText, @"window is editing search field");

    // Cmd+Left inside search field must be handled as text caret movement, NOT skipPrevious (UX-H5).
    [engine playTrackURIs:@[ @"spotify:track:t-0", @"spotify:track:t-1" ] completion:nil];
    [engine skipNext];
    SPFlushChanges();
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:t-1", "playing t-1 before Cmd+Left");
    unichar leftChar = NSLeftArrowFunctionKey;
    NSEvent *cmdLeft = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                        location:NSZeroPoint
                                   modifierFlags:NSEventModifierFlagCommand
                                       timestamp:0
                                    windowNumber:win.windowNumber
                                         context:nil
                                      characters:[NSString stringWithCharacters:&leftChar length:1]
                     charactersIgnoringModifiers:[NSString stringWithCharacters:&leftChar length:1]
                                       isARepeat:NO
                                         keyCode:123];
    SPExpect([win performKeyEquivalent:cmdLeft], @"Cmd+Left handled by text field editor");
    SPExpectEqualStr(store.playbackState.currentTrackURI, @"spotify:track:t-1", "Cmd+Left did NOT skip track while editing text");

    // Navigate away from Search -> resigns first responder cleanly so Space toggles playback (UX-H1).
    [shell openArtistWithID:@"art-0"];
    [win.contentView layoutSubtreeIfNeeded];
    SPExpect(!win.isEditingText, @"navigating to Artist Detail resigned search field focus");
    NSEvent *space = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                                     timestamp:0 windowNumber:win.windowNumber context:nil
                                    characters:@" " charactersIgnoringModifiers:@" " isARepeat:NO keyCode:49];
    SPExpect([win handleKeyEvent:space], @"Space handled as playback toggle after leaving search");
    SPExpectEqualInt(engine.status, SPAudioEngineStatusPaused, "Space paused playback instead of typing into search");

    // 2. SPArtistDetailView at minimum window height (760x520) MUST keep Discography height > 0 px (UX-H3).
    [win setContentSize:NSMakeSize(760.0, 520.0)];
    [win.contentView layoutSubtreeIfNeeded];
    SPArtistDetailView *artistView = (SPArtistDetailView *)shell.currentContentView;
    SPExpect([artistView isKindOfClass:SPArtistDetailView.class], @"Artist detail mounted");
    SPExpectEqualInt(artistView.topTracksList.tracks.count, 3, "Artist top tracks populated from artist.topTrackIDs");
    SPExpect(artistView.discographyGrid.frame.size.height >= 150.0,
             @"Artist discography grid has non-zero scrollable height at min window size (got %.1f)",
             artistView.discographyGrid.frame.size.height);

    // 3. Escape from Search must not leave duplicate back-stack entry (UX-M5).
    [shell openHome];
    [shell.toolbarSearchField focusSelectingAll:NO];
    [shell.toolbarSearchField typeString:@"daft"];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteSearch, "in Search route");
    if (shell.toolbarSearchField.onEscape) shell.toolbarSearchField.onEscape();
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "Escape returned to Home");
    [shell goBack];
    SPExpect(shell.currentRoute.kind != SPRouteHome, @"Back after Search Escape did not navigate Home -> Home");

    // 4. Shuffle button idempotency (UX-M4): setShuffleEnabled:YES keeps shuffle ON when already ON.
    [shell setShuffleEnabled:YES];
    SPExpect(store.playbackState.shuffling, @"shuffle turned ON");
    [shell setShuffleEnabled:YES];
    SPExpect(store.playbackState.shuffling, @"calling setShuffleEnabled:YES again keeps shuffle ON");

    // 5. Closed-window frame restore & search query restore (UX-M2).
    [shell openSearchWithQuery:@"daft" focus:NO];
    NSRect customFrame = NSMakeRect(120.0, 140.0, 920.0, 610.0);
    [win setFrame:customFrame display:NO];
    [shell closeWindowReleasingViews];
    SPWindow *reopened = [shell ensureWindow];
    SPExpect(fabs(reopened.frame.size.width - 920.0) < 2.0 && fabs(reopened.frame.size.height - 610.0) < 2.0,
             @"reopened window restored saved frame size");
    SPExpectEqualStr(shell.toolbarSearchField.stringValue, @"daft", "reopened Search window restored query text");

    // 6. Preferences Change Key toggle & live store observation (UX-M7).
    SPPreferencesWindowController *prefs = [[SPPreferencesWindowController alloc] initWithStore:store];
    prefs.activeEngineKind = SPAudioEngineKindSoloist;
    prefs.soloistKeyMissingOrFailed = NO;
    [prefs refreshState];
    SPExpect(!prefs.soloistKeySectionVisible && prefs.soloistChangeKeyButtonVisible,
             @"saved Soloist key exposes Change Key button");
    [prefs beginEditingSoloistKey];
    SPExpect(prefs.soloistKeySectionVisible, @"clicking Change Key reveals Soloist key field for editing");
    [prefs close];

    [shell closeWindowReleasingViews];
}

static NSView *SPFindFirstSubviewOfClass(NSView *root, Class cls) {
    if ([root isKindOfClass:cls]) return root;
    for (NSView *sub in root.subviews) {
        NSView *found = SPFindFirstSubviewOfClass(sub, cls);
        if (found) return found;
    }
    return nil;
}

#pragma mark - UI: Adversarial Review Regressions (Sidebar Reclick, Caps Lock, Narrow Header, Search Scope)

SP_TEST(UIAdversarialReviewRegressions) {
    SPStore *store = MakeSampleStore(6);
    SPMemorySecretStore *secrets = [SPMemorySecretStore new];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:secrets];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;

    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:nil connectClient:nil defaults:nil];
    SPWindow *win = [shell ensureWindow];
    [win.contentView layoutSubtreeIfNeeded];

    // 1. Sidebar single-click re-navigation after navigating away via card/route change.
    SPListView *sidebarList = (SPListView *)SPFindFirstSubviewOfClass(shell.sidebarView, SPListView.class);
    SPExpect(sidebarList != nil, @"sidebar contains SPListView");
    SPExpect(sidebarList.notifySelectionOnReclick, @"sidebar enables notifySelectionOnReclick");
    SPExpect(sidebarList.frame.origin.y >= 36.0, @"sidebar list clips below traffic lights (y=%.1f)", sidebarList.frame.origin.y);

    NSRect row0Rect = [sidebarList rectOfIndex:0];
    NSPoint row0WinPt = [sidebarList.documentView convertPoint:NSMakePoint(NSMidX(row0Rect), NSMidY(row0Rect)) toView:nil];
    NSEvent *clickRow0 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                            location:row0WinPt
                                       modifierFlags:0
                                           timestamp:0
                                        windowNumber:win.windowNumber
                                             context:nil
                                         eventNumber:10
                                          clickCount:1
                                            pressure:1.0];
    [sidebarList mouseDown:clickRow0];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "initial click on Startpage keeps Home active");

    // Navigate away via album card / profile route change, then single-click Startpage row 0 again.
    [shell openAlbumWithID:@"alb1"];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteAlbumDetail, "navigated away to Album detail");
    [sidebarList mouseDown:clickRow0];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "single click on Startpage re-navigates back to Home after Album detail");

    [shell openProfile];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteProfile, "navigated to Profile");
    SPExpectEqualInt(sidebarList.selectedIndex, NSNotFound, "Profile route clears sidebar list selection");
    [sidebarList mouseDown:clickRow0];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "single click on Startpage works after Profile route");

    // 2. Caps Lock modifier must not break Space play/pause or Cmd+K search focus.
    [engine playTrackURIs:@[ @"spotify:track:t-0" ] completion:nil];
    SPFlushChanges();
    SPExpect(engine.playbackState.isPlaying, @"playback running before Caps Lock Space test");
    [win makeFirstResponder:win.contentView];

    NSEvent *capsSpace = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                          location:NSZeroPoint
                                     modifierFlags:NSEventModifierFlagCapsLock
                                         timestamp:0
                                      windowNumber:win.windowNumber
                                           context:nil
                                        characters:@" "
                       charactersIgnoringModifiers:@" "
                                         isARepeat:NO
                                           keyCode:49];
    SPExpect([win handleKeyEvent:capsSpace], @"Caps Lock + Space handled as play/pause toggle");
    SPFlushChanges();
    SPExpect(!engine.playbackState.isPlaying, @"Caps Lock + Space paused playback");

    NSEvent *capsCmdK = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                         location:NSZeroPoint
                                    modifierFlags:(NSEventModifierFlagCommand | NSEventModifierFlagCapsLock)
                                        timestamp:0
                                     windowNumber:win.windowNumber
                                          context:nil
                                       characters:@"K"
                      charactersIgnoringModifiers:@"K"
                                        isARepeat:NO
                                          keyCode:40];
    SPExpect([win handleKeyEvent:capsCmdK], @"Caps Lock + Cmd+K handled to focus search");
    SPExpect(shell.toolbarSearchField.isFocused, @"Caps Lock + Cmd+K focused toolbar search field");

    // 3. SPHeaderBarView has zero overlap between _searchGlass and trailing controls at narrow widths (w = 380).
    SPHeaderBarView *header = [[SPHeaderBarView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 380.0, 52.0)];
    header.pageTitle = @"Albums";
    header.showLeadingAction = YES;
    header.showAlbumSort = YES;
    NSView *searchGlass = header.searchField;
    while (searchGlass && searchGlass.superview != header) {
        searchGlass = searchGlass.superview;
    }
    SPExpect(searchGlass != nil && searchGlass.superview == header, @"searchField hosted inside header searchGlass");

    for (int step = 0; step < 3; step++) {
        header.frame = NSMakeRect(0.0, 0.0, (step == 2) ? 420.0 : 380.0, 52.0);
        header.showLeadingAction = (step != 1);
        [header layout];
        if (!searchGlass.hidden) {
            for (NSView *other in header.subviews) {
                if (other == searchGlass || other.hidden) continue;
                SPExpect(!NSIntersectsRect(searchGlass.frame, other.frame),
                         @"header searchGlass (%@) must not overlap sibling (%@) at w=%.0f",
                         NSStringFromRect(searchGlass.frame),
                         NSStringFromRect(other.frame),
                         header.frame.size.width);
            }
        }
    }

    // 4. SPSearchView preserves active scope tab when query differs only in letter casing.
    NSWindow *searchWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600)
                                                      styleMask:NSWindowStyleMaskTitled
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
    searchWin.releasedWhenClosed = NO;
    SPSearchView *sv = [[SPSearchView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600) store:store navigator:nil];
    [searchWin.contentView addSubview:sv];

    SPSearchResults *rUpper = [[SPSearchResults alloc] initWithQuery:@"Daft Punk"
                                                             topHits:@[]
                                                              tracks:store.libraryTracks
                                                              albums:store.libraryAlbums
                                                             artists:@[]
                                                           playlists:@[]
                                                         tracksTotal:(NSInteger)store.libraryTracks.count
                                                         albumsTotal:(NSInteger)store.libraryAlbums.count
                                                        artistsTotal:0
                                                      playlistsTotal:0
                                                         suggestions:@[]
                                                         isLocalOnly:YES];
    [sv applyResults:rUpper];
    [sv layoutSubtreeIfNeeded];

    SPSegmentedControl *scopeSeg = (SPSegmentedControl *)SPFindFirstSubviewOfClass(sv, SPSegmentedControl.class);
    SPExpect(scopeSeg != nil, @"SPSearchView hosts scope SPSegmentedControl");
    SPExpectEqualInt(scopeSeg.selectedSegment, 0, "initial search query starts on All scope");

    // Click the middle segment (index 2: Artists) via mouseDown + mouseUp.
    NSPoint segMidWin = [scopeSeg convertPoint:NSMakePoint(NSMidX(scopeSeg.bounds), NSMidY(scopeSeg.bounds)) toView:nil];
    NSEvent *segDown = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:segMidWin modifierFlags:0
                                         timestamp:0 windowNumber:searchWin.windowNumber context:nil
                                       eventNumber:20 clickCount:1 pressure:1.0];
    NSEvent *segUp = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:segMidWin modifierFlags:0
                                       timestamp:0 windowNumber:searchWin.windowNumber context:nil
                                     eventNumber:21 clickCount:1 pressure:0.0];
    [scopeSeg mouseDown:segDown];
    [scopeSeg mouseUp:segUp];
    NSInteger pickedScope = scopeSeg.selectedSegment;
    SPExpect(pickedScope != 0, @"clicked non-All search scope tab (got %ld)", (long)pickedScope);

    SPSearchResults *rLower = [[SPSearchResults alloc] initWithQuery:@"daft punk"
                                                             topHits:@[]
                                                              tracks:store.libraryTracks
                                                              albums:store.libraryAlbums
                                                             artists:@[]
                                                           playlists:@[]
                                                         tracksTotal:(NSInteger)store.libraryTracks.count
                                                         albumsTotal:(NSInteger)store.libraryAlbums.count
                                                        artistsTotal:0
                                                      playlistsTotal:0
                                                         suggestions:@[]
                                                         isLocalOnly:NO];
    [sv applyResults:rLower];
    SPExpectEqualInt(scopeSeg.selectedSegment, pickedScope,
                     "case-only query change preserves active search scope tab");

    SPSearchResults *rOther = [[SPSearchResults alloc] initWithQuery:@"justice"
                                                             topHits:@[]
                                                              tracks:@[]
                                                              albums:@[]
                                                             artists:@[]
                                                           playlists:@[]
                                                         tracksTotal:0
                                                         albumsTotal:0
                                                        artistsTotal:0
                                                      playlistsTotal:0
                                                         suggestions:@[]
                                                         isLocalOnly:YES];
    [sv applyResults:rOther];
    SPExpectEqualInt(scopeSeg.selectedSegment, 0, "different query resets search scope tab to All");

    [searchWin close];
    [shell closeWindowReleasingViews];
}

SP_TEST(PlayerBar_NativeSpotiflySlidersAndGeometry) {
    SPSlider *mini = [[SPSlider alloc] initWithFrame:NSMakeRect(0, 0, 240, 12)];
    mini.controlSize = NSControlSizeMini;
    mini.minValue = 0.0;
    mini.maxValue = 180000.0;
    mini.doubleValue = 17000.0;
    [mini layoutSubtreeIfNeeded];

    NSSlider *nativeMini = nil;
    for (NSView *sub in mini.subviews) {
        if ([sub isKindOfClass:NSSlider.class]) {
            nativeMini = (NSSlider *)sub;
            break;
        }
    }
    SPExpect(nativeMini != nil, @"SPSlider must host native macOS NSSlider");
    SPExpectEqualInt(nativeMini.controlSize, NSControlSizeMini, "scrub slider uses NSControlSizeMini");
    SPExpect(fabs(nativeMini.doubleValue - 17000.0) < 0.5, @"native slider mirrors doubleValue");
    SPExpect(nativeMini.frame.origin.x == 0.0 && fabs(nativeMini.frame.size.width - 240.0) < 0.5,
             @"native mini slider spans full track width flush with title/time");

    __block double changedVal = -1.0;
    __block double committedVal = -1.0;
    mini.onChange = ^(double v) { changedVal = v; };
    mini.onCommit = ^(double v) { committedVal = v; };
    nativeMini.doubleValue = 45000.0;
    [nativeMini sendAction:nativeMini.action to:nativeMini.target];
    SPExpect(fabs(changedVal - 45000.0) < 0.5 && fabs(committedVal - 45000.0) < 0.5,
             @"native slider action updates onChange and commits");

    SPSlider *vol = [[SPSlider alloc] initWithFrame:NSMakeRect(0, 0, 72, 14)];
    vol.controlSize = NSControlSizeSmall;
    vol.minValue = 0.0;
    vol.maxValue = 100.0;
    vol.doubleValue = 75.0;
    [vol layoutSubtreeIfNeeded];
    NSSlider *nativeVol = nil;
    for (NSView *sub in vol.subviews) {
        if ([sub isKindOfClass:NSSlider.class]) {
            nativeVol = (NSSlider *)sub;
            break;
        }
    }
    SPExpect(nativeVol != nil && nativeVol.controlSize == NSControlSizeSmall,
             @"volume slider hosts native NSControlSizeSmall NSSlider");
}

SP_TEST(HeaderSearchBar_LiquidGlass36ptPlaceholderAndClear) {
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0.0, 0.0, 960.0, 120.0)
                                                styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.releasedWhenClosed = NO;
    win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

    SPHeaderBarView *header = [[SPHeaderBarView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 960.0, 52.0)];
    header.pageTitle = @"Liked Songs";
    header.searchField.placeholderString = @"Search in Liked Songs";
    [win.contentView addSubview:header];
    [header layoutSubtreeIfNeeded];

    NSView *searchGlass = header.searchField;
    while (searchGlass && searchGlass.superview != header) {
        searchGlass = searchGlass.superview;
    }
    SPExpect(searchGlass != nil && searchGlass.superview == header, @"searchField hosted in header glass container");
    SPExpect(fabs(searchGlass.frame.size.height - 36.0) < 0.5,
             @"toolbar search capsule height matches macOS 27 36pt standard (got %.1f)",
             searchGlass.frame.size.height);
    SPExpect(fabs(header.searchField.intrinsicContentSize.height - 36.0) < 0.5,
             @"search field intrinsic height is 36pt");

    // Both ⌘K and Esc keycap badges are visible cleanly on the right side of the search pill.
    SPKeyCapButton *cmdKBtn = header.searchField.keyCapButton;
    SPKeyCapButton *escBtn = header.searchField.escapeKeyCapButton;
    SPExpect(cmdKBtn != nil && !cmdKBtn.hidden, @"⌘K keycap badge is visible on right side of search pill");
    SPExpect(escBtn != nil && !escBtn.hidden, @"Esc keycap badge is visible on right side of search pill");
    SPExpectEqualStr(cmdKBtn.text, @"⌘K", "first trailing badge shows ⌘K");
    SPExpectEqualStr(escBtn.text, @"Esc", "second trailing badge shows Esc");
    SPExpect(NSMaxX(cmdKBtn.frame) + 2.0 <= NSMinX(escBtn.frame),
             @"⌘K sits cleanly to the left of Esc without overlap (cmdKMaxX=%.1f escMinX=%.1f)",
             NSMaxX(cmdKBtn.frame), NSMinX(escBtn.frame));
    SPExpect(NSMaxX(escBtn.frame) <= header.searchField.bounds.size.width - 6.0,
             @"Esc badge stays cleanly inside curved pill bounds");

    if (@available(macOS 26.0, *)) {
        if ([searchGlass isKindOfClass:NSGlassEffectView.class]) {
            NSGlassEffectView *gv = (NSGlassEffectView *)searchGlass;
            SPExpect(fabs(gv.cornerRadius - 18.0) < 0.5, @"search glass cornerRadius is 18pt full capsule");
        }
    }

    // Mounting the text field preserves muted placeholder alpha (< 0.65) rather than blown-out white,
    // and reserves horizontal space for both trailing badges.
    NSTextField *tf = header.searchField.textField;
    [header.searchField layout];
    SPExpect(NSMaxX(tf.frame) <= NSMinX(cmdKBtn.frame) - 4.0,
             @"text field reserves space for ⌘K + Esc badges (tfMaxX=%.1f cmdKMinX=%.1f)",
             NSMaxX(tf.frame), NSMinX(cmdKBtn.frame));
    NSAttributedString *ph = tf.placeholderAttributedString;
    SPExpect(ph != nil && [ph.string isEqualToString:@"Search in Liked Songs"], @"placeholder text populated");
    NSColor *phColor = [ph attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
    NSColor *srgb = [phColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    SPExpect(srgb != nil && srgb.alphaComponent > 0.35 && srgb.alphaComponent < 0.65,
             @"placeholder color uses explicit muted alpha (got %.2f)", srgb ? srgb.alphaComponent : -1.0);

    // Clicking ⌘K badge focuses search; typing reveals circular clear button left of ⌘K + Esc without overlap.
    [cmdKBtn accessibilityPerformPress];
    SPExpect(header.searchField.isFocused, @"clicking ⌘K badge focuses search field");
    [header.searchField typeString:@"daft"];
    [header.searchField layout];
    SPExpectEqualStr(header.searchField.stringValue, @"daft", "typed text stored");
    NSView *clearBtn = nil;
    for (NSView *sub in header.searchField.subviews) {
        if (sub != tf && sub != cmdKBtn && sub != escBtn && !sub.hidden) {
            clearBtn = sub;
            break;
        }
    }
    SPExpect(clearBtn != nil, @"circular clear button becomes visible when query is non-empty");
    SPExpect(NSMaxX(tf.frame) <= NSMinX(clearBtn.frame),
             @"text field reserves space for clear button (tfMaxX=%.1f clearMinX=%.1f)",
             NSMaxX(tf.frame), NSMinX(clearBtn.frame));
    SPExpect(NSMaxX(clearBtn.frame) + 2.0 <= NSMinX(cmdKBtn.frame),
             @"clear button stays left of ⌘K badge without overlap (clearMaxX=%.1f cmdKMinX=%.1f)",
             NSMaxX(clearBtn.frame), NSMinX(cmdKBtn.frame));
    SPExpect(NSMaxX(cmdKBtn.frame) + 2.0 <= NSMinX(escBtn.frame),
             @"⌘K stays left of Esc while query is non-empty");
    SPExpect(NSMaxX(escBtn.frame) <= header.searchField.bounds.size.width - 6.0,
             @"Esc badge stays inside search pill bounds");

    // Clicking Esc badge clears query, resigns focus, hides clear button, and fires onEscape.
    __block int escapeCalls = 0;
    header.searchField.onEscape = ^{ escapeCalls++; };
    [escBtn accessibilityPerformPress];
    SPExpectEqualInt(escapeCalls, 1, "clicking Esc badge fires onEscape callback");
    SPExpect(!header.searchField.isFocused, @"clicking Esc badge resigns focus");
    SPExpectEqualStr(header.searchField.stringValue, @"", "clicking Esc badge clears search text");
    SPExpect(clearBtn.hidden, @"circular clear button hides when cleared");
    SPExpect(!cmdKBtn.hidden && !escBtn.hidden, @"⌘K + Esc badges remain visible after exiting search");

    [win close];
}

static NSArray<NSView *> *PlayerBarControls(NSView *view) {
    NSMutableArray<NSView *> *found = [NSMutableArray new];
    for (NSView *sub in view.subviews) {
        if ([sub isKindOfClass:SPButton.class] || [sub isKindOfClass:SPSlider.class] || [sub isKindOfClass:SPHeartButton.class]) {
            [found addObject:sub];
        } else {
            [found addObjectsFromArray:PlayerBarControls(sub)];
        }
    }
    return found;
}

SP_TEST(SearchOneVerticalPageLocalThenRemoteAndFloatingPlayerCapsule) {
    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    SPSearchView *sv = [[SPSearchView alloc] initWithFrame:NSMakeRect(0, 0, 1200, 900) store:store navigator:nil];

    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1200, 900)
                                                styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.releasedWhenClosed = NO;
    win.contentView = sv;

    NSMutableArray<SPTrack *> *tracks = [NSMutableArray new];
    NSMutableArray<SPArtist *> *artists = [NSMutableArray new];
    for (int i = 1; i <= 7; i++) {
        [tracks addObject:MakeUITrack([NSString stringWithFormat:@"st-%d", i], [NSString stringWithFormat:@"Song %d", i], @"Daft Punk", @"RAM")];
        NSString *arID = [NSString stringWithFormat:@"ar-%d", i];
        [artists addObject:[[SPArtist alloc] initWithArtistID:arID uri:[@"spotify:artist:" stringByAppendingString:arID]
                                                         name:[NSString stringWithFormat:@"Artist %d", i]
                                                   artworkURL:nil artworkSmallURL:nil albumIDs:@[] topTrackIDs:@[] detailsLoaded:NO]];
    }
    SPSearchResults *(^results)(NSArray *, NSArray *, BOOL) = ^(NSArray *foundTracks, NSArray *foundArtists, BOOL local) {
        return [[SPSearchResults alloc] initWithQuery:@"daft" topHits:@[] tracks:foundTracks albums:@[] artists:foundArtists playlists:@[]
                                          tracksTotal:(NSInteger)foundTracks.count albumsTotal:0 artistsTotal:(NSInteger)foundArtists.count
                                       playlistsTotal:0 suggestions:@[] isLocalOnly:local];
    };

    // The instant local matches: songs in a vertical list under the scope picker.
    [sv applyResults:results([tracks subarrayWithRange:NSMakeRange(0, 2)], @[], YES) remotePending:YES];
    [sv layoutSubtreeIfNeeded];
    SPSegmentedControl *scope = (SPSegmentedControl *)SPFindFirstSubviewOfClass(sv, SPSegmentedControl.class);
    SPExpect(scope && !scope.hidden, @"the scope picker is there from the first results");
    NSRect scopeFrame = scope.frame;
    CGFloat songsTop = NSMinY(sv.songsList.frame);
    SPExpectEqualInt(sv.songsList.tracks.count, 2, "local songs show at once");
    SPExpect(sv.artistsList.hidden, @"no artists yet");

    // The remote results fill the same lists: nothing above them moves, and every kind is rows.
    [sv applyResults:results(tracks, artists, NO) remotePending:NO];
    [sv layoutSubtreeIfNeeded];
    SPExpect(NSEqualRects(scope.frame, scopeFrame) && fabs(NSMinY(sv.songsList.frame) - songsTop) < 0.5,
             @"the picker and the songs stay where they were when the remote results land");
    SPExpectEqualInt(sv.songsList.tracks.count, 5, "All keeps to 5 songs");
    SPExpectEqualInt(sv.artistsList.entries.count, 5, "and 5 artists");
    SPExpect(!sv.artistsList.hidden && NSMinY(sv.artistsList.frame) >= NSMaxY(sv.songsList.frame),
             @"artists are rows under the songs (artistsMinY=%.1f songsMaxY=%.1f)", NSMinY(sv.artistsList.frame), NSMaxY(sv.songsList.frame));
    SPExpect(fabs(sv.artistsList.frame.size.width - sv.songsList.frame.size.width) < 0.5 &&
                 fabs(sv.artistsList.frame.size.height - 5.0 * [SPEntityListView rowHeight]) < 0.5,
             @"each artist takes a full-width row");
    SPExpect(SPFindFirstSubviewOfClass(sv, SPCardShelfView.class) == nil && SPFindFirstSubviewOfClass(sv, SPCardGridView.class) == nil,
             @"search has no card shelves or grids");

    // A kind's own scope lists all of it, still as rows.
    scope.onSelectSegment(2);
    [sv layoutSubtreeIfNeeded];
    SPExpect(sv.songsList.hidden && sv.artistsList.entries.count == 7, @"the Artists scope lists every artist found and no songs");
    [win close];

    // Horizontal card shelf virtualizes offscreen cards and drains reuse pool cleanly.
    SPCardShelfView *shelf = [[SPCardShelfView alloc] initWithFrame:NSMakeRect(0, 0, 900, 250)];
    NSMutableArray<SPCardItem *> *shelfItems = [NSMutableArray arrayWithCapacity:50];
    for (int i = 0; i < 50; i++) {
        [shelfItems addObject:[[SPCardItem alloc] initWithKey:[NSString stringWithFormat:@"sh-%d", i]
                                                        title:[NSString stringWithFormat:@"Card %d", i]
                                                     subtitle:@"Sub"
                                                   artworkURL:nil
                                                     circular:NO
                                                   contextURI:nil
                                            representedObject:nil]];
    }
    shelf.items = shelfItems;
    [shelf layoutSubtreeIfNeeded];
    SPExpect(shelf.visibleCellCount > 0 && shelf.visibleCellCount < 15,
             @"SPCardShelfView virtualizes 50 cards to visible+overscan slice (visible=%lu)",
             (unsigned long)shelf.visibleCellCount);
    [shelf drainReusePool];
    SPExpectEqualInt(shelf.pooledCellCount, 0, "SPCardShelfView drainReusePool clears pool");

    // The player capsule lets the page show through, and its controls never overlap, from Spotifly's
    // widest (780) down to what an open inspector leaves beside a small window.
    SPPlayerBarView *bar = [[SPPlayerBarView alloc] initWithFrame:NSMakeRect(0, 0, 780, 64) store:store navigator:nil];
    SPExpect(!bar.isOpaque, @"the capsule is not opaque: the page shows through its glass");
    CGFloat widths[] = {780.0, 679.0, 639.0, 520.0, 440.0, 360.0, 300.0};
    for (size_t wi = 0; wi < sizeof(widths) / sizeof(widths[0]); wi++) {
        bar.frame = NSMakeRect(0, 0, widths[wi], 64);
        [bar layoutSubtreeIfNeeded];
        NSArray<NSView *> *subs = PlayerBarControls(bar);
        SPExpect(subs.count >= 10, @"the capsule holds its controls (%lu)", (unsigned long)subs.count);
        for (NSUInteger i = 0; i < subs.count; i++) {
            if (subs[i].hidden || NSIsEmptyRect(subs[i].frame)) continue;
            SPExpect(NSMinX(subs[i].frame) >= 0.0 && NSMaxX(subs[i].frame) <= widths[wi],
                     @"capsule control stays inside at w=%.0f (%@)", widths[wi], NSStringFromRect(subs[i].frame));
            for (NSUInteger j = i + 1; j < subs.count; j++) {
                if (subs[j].hidden || NSIsEmptyRect(subs[j].frame)) continue;
                SPExpect(!NSIntersectsRect(subs[i].frame, subs[j].frame),
                         @"capsule controls must not overlap at w=%.0f (%@ vs %@)",
                         widths[wi], NSStringFromRect(subs[i].frame), NSStringFromRect(subs[j].frame));
            }
        }
    }
}

SP_TEST(ShellFavoritesRefreshPaginatesOver50PreservingAddedAt) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock favorites pagination server started");

    const NSInteger kTotalLiked = 125;
    NSObject *lock = [NSObject new];
    __block NSInteger pageRequests = 0;

    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        NSDictionary *body = req.jsonBody;
        NSString *op = body[@"operationName"];
        if ([op isEqualToString:@"fetchPlaylistContents"]) {
            @synchronized(lock) { pageRequests++; }
            NSDictionary *vars = body[@"variables"];
            NSInteger offset = [vars[@"offset"] integerValue];
            NSInteger limit = [vars[@"limit"] integerValue];
            if (limit <= 0) limit = 50;
            NSInteger end = MIN(kTotalLiked, offset + limit);
            NSMutableArray *items = [NSMutableArray new];
            for (NSInteger i = offset; i < end; i++) {
                NSString *tid = [NSString stringWithFormat:@"fav-%03ld", (long)i];
                NSString *iso = [NSString stringWithFormat:@"2026-01-%02ldT12:%02ld:00Z",
                                 (long)(1 + (i / 60)), (long)(i % 60)];
                [items addObject:@{
                    @"uid" : [NSString stringWithFormat:@"uid-%ld", (long)i],
                    @"addedAt" : @{@"isoString" : iso},
                    @"itemV2" : @{
                        @"data" : @{
                            @"__typename" : @"Track",
                            @"uri" : [NSString stringWithFormat:@"spotify:track:%@", tid],
                            @"name" : [NSString stringWithFormat:@"Liked Song %ld", (long)i],
                            @"trackDuration" : @{@"totalMilliseconds" : @180000},
                            @"artists" : @{@"items" : @[ @{@"uri" : @"spotify:artist:ar1", @"profile" : @{@"name" : @"Artist"}} ]},
                            @"albumOfTrack" : @{@"uri" : @"spotify:album:al1", @"name" : @"Album"},
                        },
                    },
                }];
            }
            return [SPMockResponse responseWithStatus:200 json:@{
                @"data" : @{
                    @"playlistV2" : @{
                        @"content" : @{
                            @"totalCount" : @(kTotalLiked),
                            @"items" : items,
                        },
                    },
                },
            }];
        }
        return [SPMockResponse responseWithStatus:200 json:@{}];
    };

    NSURL *dir = SPTestTempDirectory(@"fav-refresh");
    SPDatabase *db = [SPDatabase databaseAtURL:[dir URLByAppendingPathComponent:@"fav.sqlite"]];
    SPStore *store = [[SPStore alloc] initWithDatabase:db];

    // Pre-populate 60 existing tracks to confirm refresh replaces with ALL 125 rather than truncating to 50.
    NSMutableArray<SPTrack *> *seedTracks = [NSMutableArray new];
    NSMutableArray<NSString *> *seedIDs = [NSMutableArray new];
    for (NSInteger i = 0; i < 60; i++) {
        NSString *tid = [NSString stringWithFormat:@"seed-%ld", (long)i];
        [seedTracks addObject:MakeUITrack(tid, tid, @"Artist", @"Album")];
        [seedIDs addObject:tid];
    }
    [store upsertTracks:seedTracks];
    [store setLibraryTrackIDs:seedIDs addedAtByID:nil];

    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"tok"
                                                        refreshToken:@"ref"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                            username:@"davi"
                                                            deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.pathfinderURL = [server urlForPath:@"/pathfinder/v2/query"];
    net.retryDelays = @[];

    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:net connectClient:nil defaults:nil];
    [shell ensureWindow];
    [shell openFavorites];
    [shell refreshCurrentSection];

    SPExpect(SPWaitUntil(3.0, ^BOOL {
        return store.libraryTracks.count == (NSUInteger)kTotalLiked;
    }), @"Favorites refresh paginated all 125 liked songs across 3 pages (got %lu)",
       (unsigned long)store.libraryTracks.count);
    @synchronized(lock) {
        SPExpectEqualInt(pageRequests, 3, "125 liked songs fetched in exactly 3 pages of 50/50/25");
    }
    SPExpectEqualStr(store.libraryTracks.firstObject.trackID, @"fav-000", "first liked song present");
    SPExpectEqualStr(store.libraryTracks.lastObject.trackID, @"fav-124", "125th liked song present (not truncated at 50)");
    [shell closeWindowReleasingViews];
    [db close];

    sqlite3 *rawDB = NULL;
    NSURL *dbPath = [dir URLByAppendingPathComponent:@"fav.sqlite"];
    SPExpectEqualInt(sqlite3_open(dbPath.fileSystemRepresentation, &rawDB), SQLITE_OK, "opened SQLite DB to verify added_at");
    double added0 = 0.0, added124 = 0.0;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(rawDB, "SELECT track_id, added_at FROM library_tracks WHERE track_id IN ('fav-000','fav-124')", -1, &stmt, NULL) == SQLITE_OK) {
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            const char *tid = (const char *)sqlite3_column_text(stmt, 0);
            double ts = sqlite3_column_double(stmt, 1);
            if (tid && strcmp(tid, "fav-000") == 0) added0 = ts;
            if (tid && strcmp(tid, "fav-124") == 0) added124 = ts;
        }
        sqlite3_finalize(stmt);
    }
    sqlite3_close(rawDB);
    SPExpect(added0 > 0.0 && added124 > added0, @"addedAt timestamps persisted across all pages (%.0f -> %.0f)", added0, added124);

    [server stop];
}

SP_TEST(ShellMemoryReclaimSoftCriticalAndOcclusionSafety) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock reclaim search server started");
    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        NSString *term = req.jsonBody[@"variables"][@"searchTerm"] ?: @"q";
        return [SPMockResponse responseWithStatus:200 json:@{
            @"data" : @{
                @"searchV2" : @{
                    @"tracksV2" : @{
                        @"totalCount" : @1,
                        @"items" : @[
                            @{@"item" : @{@"data" : @{@"id" : term, @"uri" : [NSString stringWithFormat:@"spotify:track:%@", term], @"name" : term, @"duration" : @{@"totalMilliseconds" : @120000}, @"artists" : @{@"items" : @[ @{@"profile" : @{@"name" : @"Artist"}} ]}}}},
                        ],
                    },
                },
            },
        }];
    };

    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"tok"
                                                        refreshToken:@"ref"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                            username:@"davi"
                                                            deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct"
                                                clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.pathfinderURL = [server urlForPath:@"/pathfinder/v2/query"];
    net.retryDelays = @[];

    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:net connectClient:nil defaults:nil];
    shell.searchController.debounceInterval = 0.0;
    SPWindow *win = [shell ensureWindow];
    [win orderFront:nil];

    // Populate 6 distinct search LRU entries.
    for (int i = 0; i < 6; i++) {
        NSString *q = [NSString stringWithFormat:@"reclaimq%d", i];
        [shell.searchController submitQuery:q];
        SPExpect(SPWaitUntil(2.0, ^BOOL {
            return shell.searchController.currentResults != nil &&
                   !shell.searchController.currentResults.isLocalOnly &&
                   [shell.searchController.currentResults.query isEqualToString:q];
        }), @"populated search LRU entry %@", q);
    }
    SPExpectEqualInt(shell.searchController.cacheEntryCount, 6, "6 entries cached before reclaim");

    // Load small (64px <= 128px) and large (256px > 128px) artwork into holders.
    NSData *pngBytes = MakeSyntheticPNG(256, 256);
    NSURL *smallURL = [NSURL URLWithString:@"https://reclaim.test/small.png"];
    NSURL *largeURL = [NSURL URLWithString:@"https://reclaim.test/large.png"];
    __block int smallFetches = 0;
    __block int largeFetches = 0;
    SPSetImageFetcher(^(NSURL *url, void (^completion)(NSData *data)) {
        if ([url.lastPathComponent isEqualToString:@"small.png"]) smallFetches++;
        if ([url.lastPathComponent isEqualToString:@"large.png"]) largeFetches++;
        completion(pngBytes);
    });

    NSView *holderView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 256, 256)];
    [win.contentView addSubview:holderView];
    (void)[holderView.imageHolder imageWithURL:smallURL pixels:64.0];
    (void)[holderView.imageHolder imageWithURL:largeURL pixels:256.0];
    SPExpect(SPWaitUntil(2.0, ^BOOL {
        return [holderView.imageHolder imageWithURL:smallURL pixels:64.0] != NULL &&
               [holderView.imageHolder imageWithURL:largeURL pixels:256.0] != NULL;
    }), @"both small (64px) and large (256px) images decoded");

    // Layer-backed probe view must NOT have layer.contents cleared while window is visible (even if occluded).
    NSView *probe = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 40, 40)];
    probe.wantsLayer = YES;
    CGImageRef syntheticContents = MakeSyntheticCGImage(40, 40);
    probe.layer.contents = (__bridge id)syntheticContents;
    CGImageRelease(syntheticContents);
    [win.contentView addSubview:probe];

    // 1. Soft reclaim: evicts >128px artwork, preserves <=128px, trims search LRU to 4, keeps visible layer.contents.
    [shell.reclaimCoordinator triggerReclaim:MCReclaimLevelSoft];
    SPExpectEqualInt(shell.searchController.cacheEntryCount, 4, "Soft reclaim trimmed search LRU cache to 4");
    SPExpect(probe.layer.contents != nil, @"Soft reclaim never clears layer.contents on a visible window");

    int smallBefore = smallFetches;
    int largeBefore = largeFetches;
    CGImageRef smallAfterSoft = [holderView.imageHolder imageWithURL:smallURL pixels:64.0];
    CGImageRef largeAfterSoft = [holderView.imageHolder imageWithURL:largeURL pixels:256.0];
    SPExpect(smallAfterSoft != NULL && smallFetches == smallBefore, @"Soft reclaim preserved <=128px decoded artwork");
    SPExpect(largeAfterSoft == NULL && largeFetches > largeBefore, @"Soft reclaim evicted >128px decoded artwork");

    // 2. Critical reclaim: evicts ALL artwork (including <=128px) and clears search LRU cache.
    [shell.reclaimCoordinator triggerReclaim:MCReclaimLevelCritical];
    SPExpectEqualInt(shell.searchController.cacheEntryCount, 0, "Critical reclaim cleared search LRU cache");
    int smallBeforeCrit = smallFetches;
    CGImageRef smallAfterCrit = [holderView.imageHolder imageWithURL:smallURL pixels:64.0];
    SPExpect(smallAfterCrit == NULL && smallFetches > smallBeforeCrit, @"Critical reclaim evicted <=128px artwork too");

    SPSetImageFetcher(nil);
    [shell closeWindowReleasingViews];
    [server stop];
}

#pragma mark - Spy Navigator Helper for Click-to-Play Tests

@interface SPTestSpyNavigator : NSObject <SPNavigator>
@property (nonatomic) NSInteger playCallCount;
@property (nonatomic) NSInteger skipQueueCallCount;
@property (nonatomic, copy, nullable) NSString *lastPlayedTrackID;
@property (nonatomic, copy, nullable) NSString *lastContextURI;
@property (nonatomic) NSInteger lastTrackIndex;
@property (nonatomic) NSInteger lastSkippedQueueIndex;
@property (nonatomic, copy, nullable) NSString *lastAddedPlaylistID;
@property (nonatomic, copy, nullable) NSString *lastAddedTrackID;
@property (nonatomic, copy, nullable) NSString *lastRemovedTrackID;
@property (nonatomic, copy, nullable) NSString *lastRemovedUID;
@property (nonatomic) NSInteger lastRemovedIndex;
@property (nonatomic, copy, nullable) NSString *lastOpenedArtistID;
@end

@implementation SPTestSpyNavigator
- (SPRoute *)currentRoute { return [SPRoute home]; }
- (BOOL)canGoBack { return NO; }
- (BOOL)canGoForward { return NO; }
- (BOOL)queueDrawerOpen { return NO; }
- (BOOL)inspectorOpen { return NO; }
- (void)openHome {}
- (void)openSearchWithQuery:(NSString *)q focus:(BOOL)f { (void)q; (void)f; }
- (void)openQueue {}
- (void)openSpeakers {}
- (void)openProfile {}
- (void)openFavorites {}
- (void)openAlbums {}
- (void)openArtists {}
- (void)openPlaylists {}
- (void)openAlbumWithID:(NSString *)a { (void)a; }
- (void)openArtistWithID:(NSString *)a { _lastOpenedArtistID = [a copy]; }
- (void)openPlaylistWithID:(NSString *)p { (void)p; }
- (void)goBack {}
- (void)goForward {}
- (void)playTrack:(SPTrack *)track inContextURI:(NSString *)contextURI trackIndex:(NSInteger)trackIndex fallbackURIs:(NSArray<NSString *> *)fallbackURIs {
    (void)fallbackURIs;
    _playCallCount++;
    _lastPlayedTrackID = [track.trackID copy];
    _lastContextURI = [contextURI copy];
    _lastTrackIndex = trackIndex;
}
- (void)playTrackWithRadio:(SPTrack *)track fallbackURIs:(NSArray<NSString *> *)fallbackURIs {
    (void)fallbackURIs;
    _playCallCount++;
    _lastPlayedTrackID = [track.trackID copy];
    _lastContextURI = nil;
    _lastTrackIndex = -1;
}
- (void)playTrackURIs:(NSArray<NSString *> *)uris {
    _playCallCount++;
    _lastPlayedTrackID = uris.firstObject;
}
- (void)playContextURI:(NSString *)uri {
    _playCallCount++;
    _lastContextURI = [uri copy];
}
- (void)togglePlayPause {}
- (void)skipNext {}
- (void)skipPrevious {}
- (void)seekToMs:(int64_t)ms { (void)ms; }
- (void)toggleShuffle {}
- (void)setShuffleEnabled:(BOOL)e { (void)e; }
- (void)cycleRepeatMode {}
- (void)previewVolumePercent:(NSInteger)p { (void)p; }
- (void)setVolumePercent:(NSInteger)p { (void)p; }
- (void)toggleMute {}
- (void)toggleFavoriteTrackID:(NSString *)tid { (void)tid; }
- (void)addTrackToQueue:(SPTrack *)t { (void)t; }
- (void)skipToQueueIndex:(NSInteger)queueIndex {
    _skipQueueCallCount++;
    _lastSkippedQueueIndex = queueIndex;
}
- (void)promptCreatePlaylist {}
- (void)createPlaylistWithName:(NSString *)n description:(NSString *)d { (void)n; (void)d; }
- (void)renamePlaylistID:(NSString *)p toName:(NSString *)n { (void)p; (void)n; }
- (void)deletePlaylistID:(NSString *)p { (void)p; }
- (void)addTrack:(SPTrack *)track toPlaylistID:(NSString *)playlistID {
    _lastAddedTrackID = [track.trackID copy];
    _lastAddedPlaylistID = [playlistID copy];
}
- (void)removeTrackID:(NSString *)tid fromPlaylistID:(NSString *)pid {
    [self removeTrackID:tid uid:nil atIndex:-1 fromPlaylistID:pid];
}
- (void)removeTrackID:(NSString *)tid uid:(NSString *)uid fromPlaylistID:(NSString *)pid {
    [self removeTrackID:tid uid:uid atIndex:-1 fromPlaylistID:pid];
}
- (void)removeTrackID:(NSString *)tid uid:(NSString *)uid atIndex:(NSInteger)idx fromPlaylistID:(NSString *)pid {
    (void)pid;
    _lastRemovedTrackID = [tid copy];
    _lastRemovedUID = [uid copy];
    _lastRemovedIndex = idx;
}
- (void)toggleSaveAlbumID:(NSString *)a { (void)a; }
- (void)toggleFollowArtistID:(NSString *)a { (void)a; }
- (void)toggleFollowPlaylistID:(NSString *)p { (void)p; }
- (void)toggleQueueDrawer {}
- (void)toggleMiniPlayer {}
- (void)toggleInspector {}
- (void)toggleSpeakersPopoverFromView:(NSView *)v { (void)v; }
- (void)transferPlaybackToDeviceID:(NSString *)d { (void)d; }
- (void)reconnectSpotify {}
- (void)refreshCurrentSection {}
- (void)requestTopContentForRange:(NSString *)r { (void)r; }
- (void)openPreferences {}
- (void)signOut {}
- (void)focusSearchFieldSelectingAll:(BOOL)s { (void)s; }
- (void)setSearchQuery:(NSString *)q { (void)q; }
- (void)requestSearchCategory:(NSInteger)c { (void)c; }
@end

static NSView *SPFindFirstSubviewNamed(NSView *root, NSString *className) {
    if ([NSStringFromClass(root.class) isEqualToString:className]) return root;
    for (NSView *sub in root.subviews) {
        NSView *found = SPFindFirstSubviewNamed(sub, className);
        if (found) return found;
    }
    return nil;
}

static CGFloat SPRelativeLuminance(NSColor *color) {
    NSColor *srgb = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!srgb) return 1.0;
    return 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent;
}

#pragma mark - UI: Cmd+H -> Home Shortcut & Stale Search Text Clearing

SP_TEST(UICmdHHomeShortcutAndSearchClearing) {
    SPStore *store = MakeSampleStore(8);
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new]];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:nil connectClient:nil defaults:nil];
    SPWindow *win = [shell ensureWindow];
    [win.contentView layoutSubtreeIfNeeded];

    // Focus search field and type query so window is actively editing inside Search route.
    [shell.toolbarSearchField focusSelectingAll:NO];
    [shell.toolbarSearchField typeString:@"daft"];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteSearch, "in Search route after typing");
    SPExpect(win.isEditingText, @"search field is focused");
    SPExpectEqualStr(shell.toolbarSearchField.stringValue, @"daft", "search text active");

    // Plain Cmd+H intercepts via performKeyEquivalent: even while search field is focused,
    // navigates to Home, resigns focus, and clears stale search text.
    NSEvent *cmdH = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                     location:NSZeroPoint
                                modifierFlags:NSEventModifierFlagCommand
                                    timestamp:0
                                 windowNumber:win.windowNumber
                                      context:nil
                                   characters:@"h"
                  charactersIgnoringModifiers:@"h"
                                    isARepeat:NO
                                      keyCode:4];
    SPExpect([win performKeyEquivalent:cmdH], @"Cmd+H intercepted by SPWindow performKeyEquivalent:");
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "Cmd+H navigated directly to Home");
    SPExpect(!win.isEditingText, @"Cmd+H resigned search field focus");
    SPExpectEqualStr(shell.toolbarSearchField.stringValue, @"", "navigating from Search to Home cleared stale search text");

    // Cmd+Option+H (Hide Others) must NOT be hijacked by Home shortcut.
    [shell openFavorites];
    NSEvent *cmdOptH = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                        location:NSZeroPoint
                                   modifierFlags:(NSEventModifierFlagCommand | NSEventModifierFlagOption)
                                       timestamp:0
                                    windowNumber:win.windowNumber
                                         context:nil
                                      characters:@"h"
                     charactersIgnoringModifiers:@"h"
                                       isARepeat:NO
                                         keyCode:4];
    SPExpect(![win performKeyEquivalent:cmdOptH], @"Cmd+Option+H not intercepted as Home");
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteFavorites, "route unchanged on Cmd+Option+H");

    // Cmd+1 still navigates to Home.
    NSEvent *cmd1 = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                     location:NSZeroPoint
                                modifierFlags:NSEventModifierFlagCommand
                                    timestamp:0
                                 windowNumber:win.windowNumber
                                      context:nil
                                   characters:@"1"
                  charactersIgnoringModifiers:@"1"
                                    isARepeat:NO
                                      keyCode:18];
    SPExpect([win performKeyEquivalent:cmd1], @"Cmd+1 handled by SPWindow");
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "Cmd+1 navigated to Home");

    // App-level Cmd+H monitor and mainMenu dispatch navigate to Home across responders,
    // exit mini player so Home is visible, and leave Cmd+Option+H untouched.
    SPAppController *app = [SPAppController new];
    NSMenu *mainMenu = [app buildMainMenu];
    NSMenu *viewMenu = [mainMenu itemWithTitle:@"View"].submenu;
    NSMenuItem *homeItem = [viewMenu itemWithTitle:@"Home"];
    SPExpect(![app validateMenuItem:homeItem], @"Home menu item disabled when no shell is attached");
    [app attachShell:shell];
    SPExpect([app validateMenuItem:homeItem], @"Home menu item enabled when shell is attached");

    // Search focused + Mini Player active -> app-level Cmd+H exits mini player, resigns focus, clears search, opens Home.
    [shell.toolbarSearchField focusSelectingAll:NO];
    [shell.toolbarSearchField typeString:@"daft"];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteSearch, "in Search before app-level Cmd+H");
    [shell toggleMiniPlayer];
    SPExpect(shell.playerBarView.miniPlayer, @"mini player active");
    SPExpect([app handleLocalKeyDownEvent:cmdH] == nil, @"app local monitor consumes plain Cmd+H");
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "app-level Cmd+H navigated to Home");
    SPExpect(!shell.playerBarView.miniPlayer, @"Cmd+H exited mini player so Home is visible");
    SPExpect(!win.isEditingText, @"app-level Cmd+H resigned search focus");
    SPExpectEqualStr(shell.toolbarSearchField.stringValue, @"", "app-level Cmd+H cleared search text");

    // Sidebar / Detail responder + non-Latin keyCode 4 + mainMenu performKeyEquivalent:.
    [shell openAlbumWithID:@"alb1"];
    [win makeFirstResponder:shell.sidebarView];
    NSEvent *cmdNonLatinH = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                             location:NSZeroPoint
                                        modifierFlags:NSEventModifierFlagCommand
                                            timestamp:0
                                         windowNumber:win.windowNumber
                                              context:nil
                                           characters:@"р"
                          charactersIgnoringModifiers:@"р"
                                            isARepeat:NO
                                              keyCode:4];
    SPExpect([app handleLocalKeyDownEvent:cmdNonLatinH] == nil, @"non-Latin Cmd+H (keyCode 4) consumed");
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "non-Latin Cmd+H navigated to Home");

    [shell openFavorites];
    SPExpect([app handleLocalKeyDownEvent:cmdOptH] == cmdOptH, @"app monitor passes Cmd+Option+H through for Hide Others");
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteFavorites, "route unchanged after Cmd+Option+H");

    SPExpect([mainMenu performKeyEquivalent:cmdH], @"mainMenu performKeyEquivalent dispatches View -> Home");
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteHome, "mainMenu Cmd+H navigated to Home");

    [app attachShell:nil];
    [shell closeWindowReleasingViews];
}

#pragma mark - UI: Single-Click Track Play Everywhere, Double-Click Guard & Filtered Liked Songs

SP_TEST(UITrackSingleClickPlayEverywhereDoubleClickGuardAndFilteredFavorites) {
    SPStore *store = MakeSampleStore(8);
    SPTestSpyNavigator *spy = [SPTestSpyNavigator new];

    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 900, 640)
                                                styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.releasedWhenClosed = NO;

    // 1. SPTrackListView: single-click on track title plays ONCE; double-click does NOT double-trigger; Heart/More strip ignored.
    SPTrackListView *trackList = [[SPTrackListView alloc] initWithFrame:NSMakeRect(0, 0, 900, 400) store:store navigator:spy];
    trackList.tracks = store.libraryTracks;
    trackList.contextURI = @"spotify:album:alb1";
    [win.contentView addSubview:trackList];
    [trackList layoutSubtreeIfNeeded];

    NSRect row1Rect = [trackList rectOfIndex:1];
    NSPoint titlePt = [trackList.documentView convertPoint:NSMakePoint(180.0, NSMidY(row1Rect)) toView:nil];
    NSEvent *click1 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:titlePt modifierFlags:0
                                        timestamp:1.0 windowNumber:win.windowNumber context:nil eventNumber:1
                                       clickCount:1 pressure:1.0];
    NSEvent *click2 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:titlePt modifierFlags:0
                                        timestamp:1.1 windowNumber:win.windowNumber context:nil eventNumber:2
                                       clickCount:2 pressure:1.0];
    [trackList mouseDown:click1];
    SPExpectEqualInt(spy.playCallCount, 1, "single-click on track title in SPTrackListView played immediately");
    SPExpectEqualStr(spy.lastPlayedTrackID, @"t-1", "played row 1 track");
    [trackList mouseDown:click2];
    SPExpectEqualInt(spy.playCallCount, 1, "double-click clickCount==2 did NOT double-trigger playback");

    // Clicking inside trailing Heart/More action button strip must NOT play track.
    NSPoint actionPt = [trackList.documentView convertPoint:NSMakePoint(860.0, NSMidY(row1Rect)) toView:nil];
    NSEvent *actionClick = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:actionPt modifierFlags:0
                                             timestamp:2.0 windowNumber:win.windowNumber context:nil eventNumber:3
                                            clickCount:1 pressure:1.0];
    [trackList mouseDown:actionClick];
    SPExpectEqualInt(spy.playCallCount, 1, "clicking trailing action strip did not trigger row playback");

    // 2. SPHomeView Top Tracks: single-click on title plays ONCE; double-click does NOT double-trigger.
    spy.playCallCount = 0;
    SPHomeView *home = [[SPHomeView alloc] initWithFrame:NSMakeRect(0, 0, 900, 640) store:store navigator:spy];
    win.contentView = home;
    [home layoutSubtreeIfNeeded];
    NSView *topCell = SPFindFirstSubviewNamed(home, @"SPTopTrackCellView");
    SPExpect(topCell != nil, @"SPHomeView mounted SPTopTrackCellView");
    NSPoint topTitlePt = [topCell convertPoint:NSMakePoint(120.0, NSMidY(topCell.bounds)) toView:nil];
    NSEvent *topClick1 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:topTitlePt modifierFlags:0
                                           timestamp:3.0 windowNumber:win.windowNumber context:nil eventNumber:4
                                          clickCount:1 pressure:1.0];
    NSEvent *topClick2 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:topTitlePt modifierFlags:0
                                           timestamp:3.1 windowNumber:win.windowNumber context:nil eventNumber:5
                                          clickCount:2 pressure:1.0];
    [topCell mouseDown:topClick1];
    SPExpectEqualInt(spy.playCallCount, 1, "single-click on Home Top Track title played immediately");
    [topCell mouseDown:topClick2];
    SPExpectEqualInt(spy.playCallCount, 1, "double-click on Home Top Track did NOT double-trigger");

    // 3. SPQueuePageListView: single-click plays ONCE, double-click guarded, counts match visible items, context menu populated, readable badge tags.
    SPQueueTrack *qt1 = [[SPQueueTrack alloc] initWithURI:@"spotify:track:t-1" uid:@"q1" provider:@"queue" isHidden:NO];
    SPQueueTrack *qt2 = [[SPQueueTrack alloc] initWithURI:@"spotify:track:t-2" uid:@"q2" provider:@"context" isHidden:NO];
    SPQueueTrack *qtMissing = [[SPQueueTrack alloc] initWithURI:@"spotify:track:not-in-store" uid:@"q3" provider:@"context" isHidden:NO];
    SPPlaybackState *pb = [[SPPlaybackState alloc] initWithActiveDeviceID:@"dev1"
                                                               contextURI:@"spotify:album:alb1"
                                                              contextName:@"Discovery"
                                                          currentTrackURI:@"spotify:track:t-0"
                                                              timestampMs:0
                                                  positionAsOfTimestampMs:10000
                                                               durationMs:210000
                                                                isPlaying:YES
                                                                 isPaused:NO
                                                                shuffling:NO
                                                               repeatMode:SPRepeatOff
                                                              canSkipNext:YES
                                                               canShuffle:YES
                                                         canRepeatContext:YES
                                                           canRepeatTrack:YES
                                                               prevTracks:@[]
                                                               nextTracks:@[ qt1, qt2, qtMissing ]];
    [store setPlaybackState:pb];
    SPFlushChanges();

    SPQueuePageView *queuePage = [[SPQueuePageView alloc] initWithFrame:NSMakeRect(0, 0, 900, 640) store:store navigator:spy];
    win.contentView = queuePage;
    [queuePage layoutSubtreeIfNeeded];
    SPExpectEqualInt(queuePage.totalRowCount, 3, "Queue page has 1 current + 2 visible upcoming rows");
    SPExpectEqualInt(queuePage.upcomingRowCount, 2, "Queue header upcoming count matches visible upcoming rows (excludes unhydrated item)");
    SPExpect(queuePage.upcomingRowCount <= queuePage.totalRowCount, @"Queue header count never contradicts total");

    SPListView *qList = (SPListView *)queuePage.queueListView;
    SPTrackRowView *qRow1 = (SPTrackRowView *)[qList rowAtIndex:1];
    SPExpect(qRow1 != nil && [qRow1.badgeTag isEqualToString:@"Next in Queue"],
             @"Queue row uses readable badge tag instead of cryptic single letter (got '%@')", qRow1.badgeTag);
    SPTrackRowView *qRow2 = (SPTrackRowView *)[qList rowAtIndex:2];
    SPExpect(qRow2 != nil && [qRow2.badgeTag isEqualToString:@"Next Up"],
             @"Context queue row uses readable 'Next Up' badge tag (got '%@')", qRow2.badgeTag);

    NSRect qRow1Rect = [qList rectOfIndex:1];
    NSPoint qTitlePt = [qList.documentView convertPoint:NSMakePoint(180.0, NSMidY(qRow1Rect)) toView:nil];
    NSEvent *qClick1 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:qTitlePt modifierFlags:0
                                         timestamp:4.0 windowNumber:win.windowNumber context:nil eventNumber:6
                                        clickCount:1 pressure:1.0];
    NSEvent *qClick2 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:qTitlePt modifierFlags:0
                                         timestamp:4.1 windowNumber:win.windowNumber context:nil eventNumber:7
                                        clickCount:2 pressure:1.0];
    [qList mouseDown:qClick1];
    SPExpectEqualInt(spy.skipQueueCallCount, 1, "single-click on Queue row played immediately");
    SPExpectEqualInt(spy.lastSkippedQueueIndex, 0, "skipped to first upcoming queue index");
    [qList mouseDown:qClick2];
    SPExpectEqualInt(spy.skipQueueCallCount, 1, "double-click on Queue row did NOT double-trigger");

    NSMenu *qMenu = [qList contextMenuForIndex:1];
    SPExpect(qMenu != nil, @"Queue row exposes context menu");
    SPExpect([qMenu itemWithTitle:@"Play Now"] != nil, @"Queue menu includes Play Now");
    SPExpect([qMenu itemWithTitle:@"Add to Queue"] != nil, @"Queue menu includes Add to Queue");
    SPExpect([qMenu itemWithTitle:@"Remove from Liked Songs"] != nil, @"Queue menu includes Liked Songs toggle");
    SPExpect([qMenu itemWithTitle:@"Add to Playlist"] != nil, @"Queue menu includes Add to Playlist submenu");
    SPExpect([qMenu itemWithTitle:@"Go to Artist"] != nil, @"Queue menu includes Go to Artist");
    SPExpect([qMenu itemWithTitle:@"Go to Album"] != nil, @"Queue menu includes Go to Album");
    SPExpect([qMenu itemWithTitle:@"Copy Link"] != nil, @"Queue menu includes Copy Link");

    // 4. Search results are rows: a click on an artist's row opens the artist and keeps the query; its Play plays the artist.
    spy.playCallCount = 0;
    SPSearchView *sv = [[SPSearchView alloc] initWithFrame:NSMakeRect(0, 0, 900, 640) store:store navigator:spy];
    win.contentView = sv;
    SPArtist *foundArtist = [[SPArtist alloc] initWithArtistID:@"ar-found" uri:@"spotify:artist:ar-found" name:@"Around Band"
                                                    artworkURL:nil artworkSmallURL:nil albumIDs:@[] topTrackIDs:@[] detailsLoaded:NO];
    SPSearchResults *sr = [[SPSearchResults alloc] initWithQuery:@"around"
                                                         topHits:@[]
                                                          tracks:@[ store.libraryTracks[0] ]
                                                          albums:@[]
                                                         artists:@[ foundArtist ]
                                                       playlists:@[]
                                                     tracksTotal:1
                                                     albumsTotal:0
                                                    artistsTotal:1
                                                  playlistsTotal:0
                                                     suggestions:@[]
                                                     isLocalOnly:NO];
    [sv applyResults:sr remotePending:NO];
    [sv layoutSubtreeIfNeeded];
    SPEntityListView *artistRows = sv.artistsList;
    SPExpect(!artistRows.hidden && artistRows.entries.count == 1, @"the found artist is a row under Artists");
    NSRect artistRow0 = [artistRows rectOfIndex:0];
    NSPoint artistPt = [artistRows.documentView convertPoint:NSMakePoint(180.0, NSMidY(artistRow0)) toView:nil];
    NSEvent *artistClick = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:artistPt modifierFlags:0
                                             timestamp:5.0 windowNumber:win.windowNumber context:nil eventNumber:8
                                            clickCount:1 pressure:1.0];
    [artistRows mouseDown:artistClick];
    SPExpectEqualStr(spy.lastOpenedArtistID, @"ar-found", "clicking the artist's row opens the artist");
    SPExpect([store artistWithID:@"ar-found"] != nil, @"the opened result is kept for its page to find");
    SPExpectEqualInt(spy.playCallCount, 0, "opening a result plays nothing");
    SPExpect([store.recentSearches containsObject:@"around"], @"opening a result recorded the query in recent searches");
    artistRows.onPlayEntry(artistRows.entries[0]);
    SPExpectEqualInt(spy.playCallCount, 1, "the row's Play plays once");
    SPExpectEqualStr(spy.lastContextURI, @"spotify:artist:ar-found", "and plays the artist");

    // 5. Filtered SPFavoritesView plays the EXACT filtered track index, not filtered index 0!
    spy.playCallCount = 0;
    SPFavoritesView *fav = [[SPFavoritesView alloc] initWithFrame:NSMakeRect(0, 0, 900, 640) store:store navigator:spy];
    win.contentView = fav;
    fav.filterText = @"Track 4";
    [fav layoutSubtreeIfNeeded];
    SPExpectEqualInt(fav.trackList.tracks.count, 1, "filtered Liked Songs shows only Track 4");
    SPExpectEqualStr(fav.trackList.tracks[0].trackID, @"t-4", "filtered row 0 is t-4");
    NSRect favRow0 = [fav.trackList rectOfIndex:0];
    NSPoint favClickPt = [fav.trackList.documentView convertPoint:NSMakePoint(180.0, NSMidY(favRow0)) toView:nil];
    NSEvent *favClick = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:favClickPt modifierFlags:0
                                          timestamp:6.0 windowNumber:win.windowNumber context:nil eventNumber:10
                                         clickCount:1 pressure:1.0];
    [fav.trackList mouseDown:favClick];
    SPExpectEqualInt(spy.playCallCount, 1, "filtered Liked Songs click played");
    SPExpectEqualStr(spy.lastPlayedTrackID, @"t-4", "filtered Liked Songs played exact track t-4");
    SPExpectEqualInt(spy.lastTrackIndex, 4, "filtered Liked Songs resolved true context index 4 in libraryTracks (not 0)");

    [win close];
}

#pragma mark - UI: Search Pending State (No False "No Results" Flash) & Recent Search on Click

SP_TEST(UISearchPendingNoFlashAndRecentSearchOnClick) {
    SPMockHTTPServer *server = [SPMockHTTPServer new];
    SPExpect([server start], @"mock search pending server started");
    server.handler = ^SPMockResponse *(SPMockRequest *req) {
        (void)req;
        SPMockResponse *resp = [SPMockResponse responseWithStatus:200 json:@{
            @"data" : @{
                @"searchV2" : @{
                    @"tracksV2" : @{ @"totalCount" : @0, @"items" : @[] },
                    @"artists" : @{ @"totalCount" : @0, @"items" : @[] },
                    @"albumsV2" : @{ @"totalCount" : @0, @"items" : @[] },
                    @"playlists" : @{ @"totalCount" : @0, @"items" : @[] },
                    @"topResultsV2" : @{ @"itemsV2" : @[] },
                }
            }
        }];
        resp.delaySeconds = 0.12;
        return resp;
    };

    SPStore *store = MakeSampleStore(6);
    SPSessionBlob *sess = [[SPSessionBlob alloc] initWithAccessToken:@"tok" refreshToken:@"ref"
                                                accessTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                            username:@"alice" deviceID:[SPPKCE generateDeviceID]
                                                         clientToken:@"ct" clientTokenExpiresAt:NSDate.date.timeIntervalSince1970 + 3600
                                                          soloistKey:nil];
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new] session:sess urlSession:nil];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    net.pathfinderURL = [server urlForPath:@"/pathfinder/v2/query"];
    net.retryDelays = @[];

    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:net connectClient:nil defaults:nil];
    shell.searchController.debounceInterval = 0.04;
    SPWindow *win = [shell ensureWindow];
    [win.contentView layoutSubtreeIfNeeded];

    // Type a query with 0 local matches: must show Searching state (NOT "No Results") while remote is pending.
    [shell.toolbarSearchField focusSelectingAll:NO];
    [shell.toolbarSearchField typeString:@"zzzz-no-local-match"];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteSearch, "switched to Search route");
    SPSearchView *sv = (SPSearchView *)shell.currentContentView;
    SPExpect([sv isKindOfClass:SPSearchView.class], @"SPSearchView mounted");
    SPExpect(shell.searchController.isRemoteSearchPending, @"isRemoteSearchPending is YES while debounce/request in flight");
    SPExpect(sv.isShowingSearchingState, @"Search view shows Searching state while remote search is pending");
    SPExpect(!sv.isShowingNoResultsState, @"Search view does NOT flash No Results while remote is pending");

    // Once remote search finishes with 0 results, transitions cleanly to No Results.
    SPExpect(SPWaitUntil(2.0, ^BOOL { return !shell.searchController.isRemoteSearchPending; }),
             @"remote search completed");
    SPExpect(!sv.isShowingSearchingState, @"Searching state cleared after remote response");
    SPExpect(sv.isShowingNoResultsState, @"No Results shown only after remote returned empty");

    // Clicking a song in Search results records current query in recentSearches without pressing Enter.
    [shell setSearchQuery:@"daft"];
    [win.contentView layoutSubtreeIfNeeded];
    sv = (SPSearchView *)shell.currentContentView;
    SPExpect(sv.songsList.tracks.count > 0, @"local tracks matched 'daft'");
    NSRect sRow0 = [sv.songsList rectOfIndex:0];
    NSPoint sClickPt = [sv.songsList.documentView convertPoint:NSMakePoint(180.0, NSMidY(sRow0)) toView:nil];
    NSEvent *sClick = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:sClickPt modifierFlags:0
                                        timestamp:1.0 windowNumber:win.windowNumber context:nil eventNumber:11
                                       clickCount:1 pressure:1.0];
    [sv.songsList mouseDown:sClick];
    SPExpect([store.recentSearches containsObject:@"daft"], @"clicking a song search result recorded recent search");

    // Navigating away from Search clears toolbar search text cleanly without re-triggering Search.
    [shell openAlbumWithID:@"alb1"];
    SPExpectEqualInt(shell.currentRoute.kind, SPRouteAlbumDetail, "navigated to Album Detail");
    SPExpectEqualStr(shell.toolbarSearchField.stringValue, @"", "stale search query cleared on route change");

    [shell closeWindowReleasingViews];
    [server stop];
}

#pragma mark - UI: Contrast, Alignment, Mute Slider Sync, Playlist Ownership/Sorted Removal, Sidebar Skip & Menus

SP_TEST(UISpotifyVisualParityContrastAlignmentMuteQueueOwnershipAndSidebar) {
    // 1. WCAG contrast on Spotify green: dark/black foreground (luminance < 0.15).
    SPExpect(SPRelativeLuminance(SPOnAccentColor()) < 0.15, @"SPOnAccentColor luminance < 0.15");
    SPButton *primaryBtn = [SPButton pillButtonWithTitle:@"Play" style:SPButtonStylePrimary frame:NSMakeRect(0, 0, 80, 30)];
    SPButton *circlePlay = [SPButton iconButton:SPIconPlay size:14 frame:NSMakeRect(0, 0, 36, 36)];
    circlePlay.style = SPButtonStyleCirclePlay;
    SPExpect(SPRelativeLuminance(primaryBtn.resolvedForegroundColor) < 0.15,
             @"Primary green Play button uses black foreground (luminance < 0.15)");
    SPExpect(SPRelativeLuminance(circlePlay.resolvedForegroundColor) < 0.15,
             @"Green circle Play button uses black foreground (luminance < 0.15)");
    SPExpectEqualInt(SPThemeDarkPalette()->textOnAccent.hex, 0x000000, "dark textOnAccent is pure black");
    SPExpectEqualInt(SPThemeLightPalette()->textOnAccent.hex, 0x000000, "light textOnAccent is pure black");

    // 2. "Album" table header X aligns with row album X within 1pt (both with and without artwork).
    SPTrackColumnLayout colsArt = SPComputeTrackColumns(920.0, YES, YES, NO);
    SPTrackColumnLayout colsNoArt = SPComputeTrackColumns(920.0, NO, YES, NO);
    SPExpect(colsArt.showAlbum && colsNoArt.showAlbum, @"album column visible at w=920");
    SPExpect(fabs(colsArt.albumX - (94.0 + colsArt.titleW + 14.0)) < 0.5,
             @"album header X matches artwork row album X exactly");
    SPExpect(fabs(colsNoArt.albumX - (52.0 + colsNoArt.titleW + 14.0)) < 0.5,
             @"album header X matches no-artwork row album X exactly");
    SPExpect(fabs(colsArt.albumX - colsNoArt.albumX) > 15.0,
             @"artwork offset accounted for in shared column math (eliminating 18.5pt drift)");

    // 3. Setup shell with user profile "alice", owned playlist (with duplicate track) + non-owned playlist ("bob").
    SPStore *store = MakeSampleStore(6);
    SPUserProfile *alice = [[SPUserProfile alloc] initWithUsername:@"alice" displayName:@"Alice" uri:@"spotify:user:alice" avatarURL:nil];
    [store setUserProfile:alice];

    SPTrack *tZ = MakeUITrack(@"t-z", @"Zebra Song", @"Artist", @"Album Z");
    SPTrack *tA = MakeUITrack(@"t-a", @"Alpha Song", @"Artist", @"Album A");
    [store upsertTracks:@[ tZ, tA ]];

    SPPlaylist *ownedPl = [[SPPlaylist alloc] initWithPlaylistID:@"pl-owned"
                                                             uri:@"spotify:playlist:pl-owned"
                                                            name:@"Alice Mix"
                                             playlistDescription:nil
                                                         ownerID:@"alice"
                                                       ownerName:@"Alice"
                                                      artworkURL:nil
                                                 artworkSmallURL:nil
                                                        isPublic:YES
                                                           items:@[
                                                               [[SPPlaylistItem alloc] initWithTrackID:@"t-z" uid:@"u0" addedAt:1],
                                                               [[SPPlaylistItem alloc] initWithTrackID:@"t-a" uid:@"u1" addedAt:2],
                                                               [[SPPlaylistItem alloc] initWithTrackID:@"t-a" uid:@"u2" addedAt:3],
                                                           ]
                                                 totalTrackCount:3
                                                   detailsLoaded:YES];
    SPPlaylist *otherPl = [[SPPlaylist alloc] initWithPlaylistID:@"pl-other"
                                                             uri:@"spotify:playlist:pl-other"
                                                            name:@"Bob Mix"
                                             playlistDescription:nil
                                                         ownerID:@"bob"
                                                       ownerName:@"Bob"
                                                      artworkURL:nil
                                                 artworkSmallURL:nil
                                                        isPublic:YES
                                                           items:@[ [[SPPlaylistItem alloc] initWithTrackID:@"t-0" uid:@"b0" addedAt:1] ]
                                                 totalTrackCount:1
                                                   detailsLoaded:YES];
    [store upsertPlaylists:@[ ownedPl, otherPl ]];
    [store setLibraryPlaylistIDs:@[ @"pl-owned", @"pl-other" ]];
    SPFlushChanges();

    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new]];
    SPNetClient *net = [[SPNetClient alloc] initWithAuth:auth];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:net store:store];
    engine.dryRunMode = YES;
    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:nil connectClient:nil defaults:nil];
    SPWindow *win = [shell ensureWindow];
    [win.contentView layoutSubtreeIfNeeded];

    // 4. The sidebar floats in a glass panel inset from the window's edges; the player capsule floats over the content.
    NSRect sidebarFrame = [shell.sidebarView convertRect:shell.sidebarView.bounds toView:win.contentView];
    SPExpect(shell.sidebarView.superview != win.contentView && sidebarFrame.origin.x > 0.0, @"sidebar sits in a floating panel");
    SPListView *sidebarList = (SPListView *)SPFindFirstSubviewOfClass(shell.sidebarView, SPListView.class);
    CGFloat listTop = [sidebarList convertRect:sidebarList.bounds toView:win.contentView].origin.y;
    SPExpect(listTop >= 52.0, @"sidebar rows clear the traffic lights (y=%.1f)", listTop);
    NSRect barFrame = shell.playerBarView.frame, contentFrame = [shell.currentContentView convertRect:shell.currentContentView.bounds toView:win.contentView];
    SPExpect(win.contentView.bounds.size.height - NSMaxY(sidebarFrame) < 12.0, @"the sidebar panel runs to the window's bottom");
    SPExpect(barFrame.size.width <= SPThemeMetrics()->nowPlayingBarMaxWidth + 0.5 && fabs(barFrame.size.height - 64.0) < 0.5,
             @"the capsule is 64 pt tall and at most 780 wide (%@)", NSStringFromRect(barFrame));
    SPExpect(NSMinX(barFrame) >= NSMinX(contentFrame) + 19.5 && NSMaxX(barFrame) <= NSMaxX(contentFrame) - 19.5 &&
                 fabs(NSMidX(barFrame) - NSMidX(contentFrame)) <= 1.0,
             @"the capsule is centred over the content, never over the sidebar (%@ in %@)", NSStringFromRect(barFrame), NSStringFromRect(contentFrame));
    SPExpect(fabs(win.contentView.bounds.size.height - NSMaxY(barFrame) - 14.0) < 0.5, @"the capsule floats 14 pt above the window's bottom");
    SPExpect(NSMaxY(contentFrame) > NSMaxY(barFrame), @"the page runs under the capsule to the window's bottom");

    // 5. Sidebar arrow keys skip "Library" section header (index 4).
    [sidebarList syncSelectedIndexWithoutCallback:3]; // "Connect to a device" right above "Library" header
    unichar downCh = NSDownArrowFunctionKey;
    NSEvent *downEv = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
                                   windowNumber:win.windowNumber context:nil
                                     characters:[NSString stringWithCharacters:&downCh length:1]
                    charactersIgnoringModifiers:[NSString stringWithCharacters:&downCh length:1]
                                      isARepeat:NO keyCode:125];
    [sidebarList keyDown:downEv];
    SPExpectEqualInt(sidebarList.selectedIndex, 5, "Down arrow skipped Library section header (3 -> 5)");
    unichar upCh = NSUpArrowFunctionKey;
    NSEvent *upEv = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0
                                 windowNumber:win.windowNumber context:nil
                                   characters:[NSString stringWithCharacters:&upCh length:1]
                  charactersIgnoringModifiers:[NSString stringWithCharacters:&upCh length:1]
                                    isARepeat:NO keyCode:126];
    [sidebarList keyDown:upEv];
    SPExpectEqualInt(sidebarList.selectedIndex, 3, "Up arrow skipped Library section header (5 -> 3)");

    // 6. toggleMute syncs player bar volume slider to 0 on mute and restores prior level on unmute.
    [shell setVolumePercent:72];
    SPExpect(fabs(shell.playerBarView.displayedVolumeSliderValue - 72.0) < 0.5, @"volume slider starts at 72");
    [shell toggleMute];
    SPExpect(shell.playerBarView.muted, @"player bar muted");
    SPExpect(fabs(shell.playerBarView.displayedVolumeSliderValue - 0.0) < 0.5, @"toggleMute synced volume slider to 0");
    [shell toggleMute];
    SPExpect(!shell.playerBarView.muted, @"player bar unmuted");
    SPExpect(fabs(shell.playerBarView.displayedVolumeSliderValue - 72.0) < 0.5, @"unmute restored volume slider to 72");

    // 7. Non-owned playlist hides Edit Details & Remove from this Playlist; owned playlist shows them
    //    AND removing a duplicate track while sorted removes the EXACT original unsorted index!
    [shell openPlaylistWithID:@"pl-other"];
    [win.contentView layoutSubtreeIfNeeded];
    SPPlaylistDetailView *otherView = (SPPlaylistDetailView *)shell.currentContentView;
    SPExpect([otherView isKindOfClass:SPPlaylistDetailView.class], @"non-owned playlist mounted");
    NSMenu *otherOpts = [otherView buildPlaylistOptionsMenu];
    SPExpect([otherOpts itemWithTitle:@"Edit Details..."] == nil, @"non-owned playlist hides Edit Details...");
    NSMenu *otherRowMenu = [otherView.trackList contextMenuForIndex:0];
    SPExpect([otherRowMenu itemWithTitle:@"Remove from this Playlist"] == nil,
             @"non-owned playlist hides Remove from this Playlist");
    NSMenuItem *addPlItem = [otherRowMenu itemWithTitle:@"Add to Playlist"];
    SPExpect(addPlItem != nil && addPlItem.submenu != nil, @"track context menu includes Add to Playlist submenu");
    SPExpect([addPlItem.submenu itemWithTitle:@"Alice Mix"] != nil, @"Add to Playlist lists user-owned playlist");
    SPExpect([addPlItem.submenu itemWithTitle:@"Bob Mix"] == nil, @"Add to Playlist omits non-owned playlist");

    [shell openPlaylistWithID:@"pl-owned"];
    [win.contentView layoutSubtreeIfNeeded];
    SPPlaylistDetailView *ownedView = (SPPlaylistDetailView *)shell.currentContentView;
    NSMenu *ownedOpts = [ownedView buildPlaylistOptionsMenu];
    SPExpect([ownedOpts itemWithTitle:@"Edit Details..."] != nil, @"owned playlist shows Edit Details...");

    // Sort owned playlist by Title ascending: display order becomes [t-a (orig 1, u1), t-a (orig 2, u2), t-z (orig 0, u0)].
    [ownedView.trackList toggleSortColumn:SPTrackSortTitle];
    SPExpectEqualStr(ownedView.trackList.tracks[0].trackID, @"t-a", "sorted row 0 is t-a");
    SPExpectEqualStr(ownedView.trackList.tracks[1].trackID, @"t-a", "sorted row 1 is duplicate t-a");
    SPExpectEqualStr(ownedView.trackList.tracks[2].trackID, @"t-z", "sorted row 2 is t-z");
    SPExpectEqualInt([ownedView.trackList sourceIndexForDisplayIndex:1], 2, "sorted row 1 maps to original index 2");

    NSMenu *ownedRow1Menu = [ownedView.trackList contextMenuForIndex:1];
    NSMenuItem *remItem = [ownedRow1Menu itemWithTitle:@"Remove from this Playlist"];
    SPExpect(remItem != nil, @"owned playlist shows Remove from this Playlist");
    [NSApp sendAction:remItem.action to:remItem.target from:remItem];
    SPFlushChanges();
    SPPlaylist *afterRemove = [store playlistWithID:@"pl-owned"];
    SPExpectEqualInt(afterRemove.items.count, 2, "owned playlist has 2 items after removal");
    SPExpectEqualStr(afterRemove.items[0].uid, @"u0", "original index 0 (u0) intact");
    SPExpectEqualStr(afterRemove.items[1].uid, @"u1", "original index 1 (u1) intact; duplicate u2 at original index 2 was removed");

    // 8. Add to Playlist action appends track to owned playlist.
    [shell addTrack:store.libraryTracks[0] toPlaylistID:@"pl-owned"];
    SPFlushChanges();
    SPExpectEqualInt([store playlistWithID:@"pl-owned"].items.count, 3, "Add to Playlist appended track to owned playlist");

    // 9. Library master list rows expose right-click context menus.
    SPLibraryListView *libCol = (SPLibraryListView *)SPFindFirstSubviewOfClass(win.contentView, SPLibraryListView.class);
    SPExpect(libCol != nil, @"3-column SPLibraryListView mounted");
    SPListView *libList = (SPListView *)SPFindFirstSubviewOfClass(libCol, SPListView.class);
    NSMenu *libMenu = [libList contextMenuForIndex:0];
    SPExpect(libMenu != nil && [libMenu itemWithTitle:@"Play"] != nil && [libMenu itemWithTitle:@"Copy Link"] != nil,
             @"3-column library row exposes Play and Copy Link context menu");

    [shell closeWindowReleasingViews];
}

#pragma mark - UI: Traffic Lights Concentric With Floating Glass Sidebar

SP_TEST(UIWindowTrafficLightsConcentricWithGlassSidebar) {
    SPStore *store = MakeSampleStore(4);
    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new]];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:[[SPNetClient alloc] initWithAuth:auth] store:store];
    engine.dryRunMode = YES;
    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:nil connectClient:nil defaults:nil];
    SPWindow *win = [shell ensureWindow];
    [win layoutIfNeeded];

    NSButton *closeBtn = [win standardWindowButton:NSWindowCloseButton];
    NSButton *miniBtn = [win standardWindowButton:NSWindowMiniaturizeButton];
    NSButton *zoomBtn = [win standardWindowButton:NSWindowZoomButton];
    SPExpect(closeBtn && miniBtn && zoomBtn, @"standard window traffic light buttons present");

    void (^expectFullInset)(NSString *) = ^(NSString *phase) {
        CGFloat winH = win.frame.size.height;
        NSRect cR = [closeBtn convertRect:closeBtn.bounds toView:nil];
        NSRect mR = [miniBtn convertRect:miniBtn.bounds toView:nil];
        NSRect zR = [zoomBtn convertRect:zoomBtn.bounds toView:nil];
        CGFloat cTop = winH - NSMaxY(cR);
        CGFloat mTop = winH - NSMaxY(mR);
        CGFloat zTop = winH - NSMaxY(zR);
        CGFloat cCenterY = winH - NSMidY(cR);
        SPExpect(fabs(cR.origin.x - kSPTrafficLightsInset) <= 1.0, @"%@: close x==19 (got %.1f)", phase, cR.origin.x);
        SPExpect(fabs(cTop - kSPTrafficLightsInset) <= 1.0, @"%@: close top==19 (got %.1f)", phase, cTop);
        SPExpect(fabs(mTop - kSPTrafficLightsInset) <= 1.0 && fabs(zTop - kSPTrafficLightsInset) <= 1.0,
                 @"%@: mini/zoom aligned at top==19", phase);
        SPExpect(fabs(cCenterY - SPThemeMetrics()->toolbarHeight * 0.5) <= 1.0,
                 @"%@: traffic lights centered in 52pt header (got %.1f)", phase, cCenterY);
        SPExpect(mR.origin.x > NSMaxX(cR) && zR.origin.x > NSMaxX(mR),
                 @"%@: traffic lights ordered left-to-right without overlap", phase);
    };

    expectFullInset(@"initial");

    // Route transitions mutate window.title; traffic lights must not snap back to AppKit's (9, 9) default.
    [shell openSearchWithQuery:@"daft" focus:NO];
    [win layoutIfNeeded];
    expectFullInset(@"after Search route title change");

    [shell openFavorites];
    [win setFrame:NSMakeRect(40.0, 40.0, 1040.0, 680.0) display:NO];
    [win layoutIfNeeded];
    expectFullInset(@"after Favorites + resize");

    // Collapsed sidebar: header's sidebar toggle button must clear zoom button with comfortable gap.
    [shell toggleSidebar];
    [win.contentView layoutSubtreeIfNeeded];
    SPHeaderBarView *header = (SPHeaderBarView *)SPFindFirstSubviewOfClass(win.contentView, SPHeaderBarView.class);
    SPExpect(header != nil, @"SPHeaderBarView found");
    SPButton *toggleBtn = nil;
    for (NSView *sub in header.subviews) {
        if ([sub isKindOfClass:SPButton.class] && [sub.toolTip isEqualToString:@"Toggle Sidebar"]) {
            toggleBtn = (SPButton *)sub;
            break;
        }
    }
    SPExpect(toggleBtn != nil, @"Toggle Sidebar button found");
    NSRect zR = [zoomBtn convertRect:zoomBtn.bounds toView:nil];
    NSRect tR = [toggleBtn convertRect:toggleBtn.bounds toView:nil];
    SPExpect(tR.origin.x >= NSMaxX(zR) + 12.0,
             @"collapsed sidebar toggle (%.1f) clears zoom button (%.1f)", tR.origin.x, NSMaxX(zR));

    // Mini player releases the 19pt inset so traffic lights stay above the 64pt player bar, then restores on exit.
    [shell toggleMiniPlayer];
    [win layoutIfNeeded];
    SPExpect(win.trafficLightsInset == 0.0, @"mini player clears 19pt traffic light inset");
    NSRect miniCloseR = [closeBtn convertRect:closeBtn.bounds toView:nil];
    CGFloat miniCloseBottom = win.frame.size.height - NSMinY(miniCloseR);
    NSRect barInWin = [shell.playerBarView convertRect:shell.playerBarView.bounds toView:nil];
    CGFloat barTop = win.frame.size.height - NSMaxY(barInWin);
    SPExpect(miniCloseBottom <= barTop + 0.5,
             @"mini player traffic lights (bottom %.1f) clear bar (top %.1f)", miniCloseBottom, barTop);

    [shell toggleMiniPlayer];
    [win layoutIfNeeded];
    SPExpect(win.trafficLightsInset == kSPTrafficLightsInset, @"exiting mini player restores 19pt traffic light inset");
    expectFullInset(@"after exiting mini player");

    [shell closeWindowReleasingViews];
}

#pragma mark - Visual preview (manual)

static NSData *MakeTintedPNG(NSUInteger seed) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, 96, 96, 8, 96 * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    NSColor *c = [[NSColor colorWithHue:(CGFloat)(seed * 37 % 360) / 360.0 saturation:0.65 brightness:0.85 alpha:1.0]
        colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    CGContextSetRGBFillColor(ctx, c.redComponent, c.greenComponent, c.blueComponent, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, 96, 96));
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 0.35);
    CGContextFillEllipseInRect(ctx, CGRectMake(24, 24, 48, 48));
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    NSMutableData *png = [NSMutableData new];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    CGImageDestinationAddImage(dest, img, NULL);
    CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(img);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    return png;
}

// Not a check. With SP_PREVIEW=<liked|home|search|artists|albums|playlists|queue|speakers|profile> and SP_PREVIEW_OUT=<file.png> it
// puts the shell on screen behind every other window, on a made-up library and nothing of the
// user's (no sign-in, no Connect, no database), and captures that window: Liquid Glass only
// renders in a real window. SP_PREVIEW_SIZE=<width>x<height>, SP_PREVIEW_INSPECTOR=1,
// SP_PREVIEW_MINI=1 and SP_PREVIEW_LIGHT=1 vary it.
SP_TEST(UIPreviewWindowCapture) {
    const char *what = getenv("SP_PREVIEW"), *out = getenv("SP_PREVIEW_OUT");
    if (!what || !out) return;
    NSString *screen = @(what);
    NSAppearance *appearance = NSApp.appearance;
    if (getenv("SP_PREVIEW_LIGHT")) NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];

    SPSetImageFetcher(^(NSURL *url, void (^completion)(NSData *data)) {
        completion(MakeTintedPNG(url.absoluteString.hash % 97));
    });

    SPStore *store = [[SPStore alloc] initWithDatabase:nil];
    NSArray<NSString *> *names = @[ @"imaginary heart", @"New Computers", @"MONTAGEM TOZES ESPACIO - Super Slowed", @"~ghosted~",
                                   @"floatie", @"~garden~", @"FUNK RISKY - SUPER SLOWED", @"Self Aware", @"Reaching For a Star", @"just friends" ];
    NSMutableArray<SPTrack *> *tracks = [NSMutableArray new];
    NSMutableArray<NSString *> *trackIDs = [NSMutableArray new];
    NSMutableArray<SPArtist *> *artists = [NSMutableArray new];
    NSMutableArray<SPAlbum *> *albums = [NSMutableArray new];
    NSMutableArray<SPPlaylist *> *playlists = [NSMutableArray new];
    for (NSUInteger i = 0; i < 40; i++) {
        NSString *tid = [NSString stringWithFormat:@"pv-t%lu", (unsigned long)i];
        NSString *art = [NSString stringWithFormat:@"https://preview.invalid/art-%lu", (unsigned long)i];
        NSString *artistID = [NSString stringWithFormat:@"pv-ar%lu", (unsigned long)(i % 8)];
        NSString *artistName = [NSString stringWithFormat:@"Preview Artist %lu", (unsigned long)(i % 8)];
        NSString *albumID = [NSString stringWithFormat:@"pv-al%lu", (unsigned long)(i % 12)];
        [tracks addObject:[[SPTrack alloc] initWithTrackID:tid uri:[@"spotify:track:" stringByAppendingString:tid]
                                                      name:(i < names.count ? names[i] : [NSString stringWithFormat:@"Preview Song %lu", (unsigned long)i])
                                                   albumID:albumID albumName:[NSString stringWithFormat:@"Preview Album %lu", (unsigned long)(i % 12)]
                                                  artistID:artistID artistName:artistName artistNames:@[ artistName ]
                                                durationMs:134000 + (NSInteger)i * 3000 trackNumber:(NSInteger)i + 1 discNumber:1
                                                artworkURL:art artworkSmallURL:art playable:YES unplayableReason:nil]];
        [trackIDs addObject:tid];
        if (i < 8) {
            [artists addObject:[[SPArtist alloc] initWithArtistID:artistID uri:[@"spotify:artist:" stringByAppendingString:artistID] name:artistName
                                                       artworkURL:art artworkSmallURL:art albumIDs:@[] topTrackIDs:@[] detailsLoaded:NO]];
        }
        if (i < 12) {
            [albums addObject:[[SPAlbum alloc] initWithAlbumID:albumID uri:[@"spotify:album:" stringByAppendingString:albumID]
                                                          name:[NSString stringWithFormat:@"Preview Album %lu", (unsigned long)i] albumType:@"ALBUM"
                                                      artistID:artistID artistName:artistName artistNames:@[ artistName ]
                                                   releaseDate:@"2024-01-01" artworkURL:art artworkSmallURL:art
                                                      trackIDs:@[ tid ] totalTrackCount:1 totalDurationMs:180000 detailsLoaded:YES]];
            NSString *plID = [NSString stringWithFormat:@"pv-pl%lu", (unsigned long)i];
            [playlists addObject:[[SPPlaylist alloc] initWithPlaylistID:plID uri:[@"spotify:playlist:" stringByAppendingString:plID]
                                                                   name:[NSString stringWithFormat:@"Preview Mix %lu", (unsigned long)i]
                                                    playlistDescription:nil ownerID:@"preview" ownerName:@"Preview"
                                                             artworkURL:art artworkSmallURL:art isPublic:YES
                                                                  items:@[ [[SPPlaylistItem alloc] initWithTrackID:tid uid:@"u0" addedAt:1] ]
                                                        totalTrackCount:1 detailsLoaded:YES]];
        }
    }
    [store upsertTracks:tracks];
    [store upsertArtists:artists];
    [store upsertAlbums:albums];
    [store upsertPlaylists:playlists];
    [store setLibraryTrackIDs:trackIDs addedAtByID:nil];
    [store setLibraryArtistIDs:[artists valueForKey:@"artistID"]];
    [store setLibraryAlbumIDs:[albums valueForKey:@"albumID"] addedAtByID:nil];
    [store setLibraryPlaylistIDs:[playlists valueForKey:@"playlistID"]];
    [store setUserProfile:[[SPUserProfile alloc] initWithUsername:@"preview" displayName:@"Preview" uri:@"spotify:user:preview" avatarURL:nil]];
    int64_t nowMs = (int64_t)(NSDate.date.timeIntervalSince1970 * 1000.0);
    [store setPlaybackState:[[SPPlaybackState alloc] initWithActiveDeviceID:nil contextURI:nil contextName:nil
                                                            currentTrackURI:tracks[0].uri timestampMs:nowMs positionAsOfTimestampMs:75000
                                                                 durationMs:tracks[0].durationMs isPlaying:YES isPaused:NO shuffling:NO
                                                                 repeatMode:SPRepeatOff canSkipNext:YES canShuffle:YES canRepeatContext:YES
                                                             canRepeatTrack:YES prevTracks:@[] nextTracks:@[]]];
    SPFlushChanges();

    SPAuth *auth = [[SPAuth alloc] initWithSecretStore:[SPMemorySecretStore new]];
    SPFairPlayEngine *engine = [[SPFairPlayEngine alloc] initWithNetClient:[[SPNetClient alloc] initWithAuth:auth] store:store];
    engine.dryRunMode = YES;
    SPShell *shell = [[SPShell alloc] initWithStore:store audioEngine:engine netClient:nil connectClient:nil defaults:nil];
    SPWindow *win = [shell ensureWindow];
    if (getenv("SP_PREVIEW_INSPECTOR")) [shell toggleInspector];
    NSSize size = NSMakeSize(1260.0, 780.0);
    if (getenv("SP_PREVIEW_SIZE")) sscanf(getenv("SP_PREVIEW_SIZE"), "%lfx%lf", &size.width, &size.height);
    [win setFrame:NSMakeRect(60.0, 60.0, size.width, size.height) display:NO];

    if ([screen isEqualToString:@"home"]) [shell openHome];
    else if ([screen isEqualToString:@"artists"]) [shell openArtists];
    else if ([screen isEqualToString:@"speakers"]) [shell openSpeakers];
    else if ([screen isEqualToString:@"playlists"]) [shell openPlaylists];
    else if ([screen isEqualToString:@"albums"]) [shell openAlbums];
    else if ([screen isEqualToString:@"queue"]) [shell openQueue];
    else if ([screen isEqualToString:@"profile"]) [shell openProfile];
    else if ([screen hasPrefix:@"search"]) {
        [shell openSearchWithQuery:@"preview" focus:NO];
        if ([shell.currentContentView isKindOfClass:SPSearchView.class]) {
            NSArray *some = [tracks subarrayWithRange:NSMakeRange(0, 8)];
            [(SPSearchView *)shell.currentContentView applyResults:
                [[SPSearchResults alloc] initWithQuery:@"preview" topHits:@[] tracks:some albums:albums artists:artists playlists:playlists
                                           tracksTotal:8 albumsTotal:12 artistsTotal:8 playlistsTotal:12 suggestions:@[] isLocalOnly:NO]];
        }
    } else [shell openFavorites];

    if (getenv("SP_PREVIEW_MINI")) [shell toggleMiniPlayer];
    [win orderBack:nil];
    [win.contentView layoutSubtreeIfNeeded];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.2]];
    NSTask *capture = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"]
                                                  arguments:@[ @"-x", @"-o", @"-l", @(win.windowNumber).stringValue, @(out) ]
                                                      error:nil terminationHandler:nil];
    [capture waitUntilExit];
    [shell closeWindowReleasingViews];
    SPSetImageFetcher(nil);
    NSApp.appearance = appearance;
}
