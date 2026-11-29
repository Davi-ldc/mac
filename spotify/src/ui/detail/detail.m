// Spotifly 1:1 Album, Artist, Playlist, and User Profile detail views using SPDetailHeaderView and virtualized tables/grids.
#import "ui/detail/detail.h"
#import "render/icons.h"
#import "render/images.h"
#import "theme/theme.h"

#pragma mark - SPAlbumDetailView

@implementation SPAlbumDetailView {
    SPStore *_store;
    SPDetailHeaderView *_headerView;
    SPTrackListView *_trackList;
}

- (instancetype)initWithFrame:(NSRect)frame albumID:(NSString *)albumID store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _albumID = [albumID copy];
    _store = store;
    _navigator = navigator;

    _headerView = [[SPDetailHeaderView alloc] initWithFrame:NSZeroRect];
    _headerView.placeholderSymbol = @"music.note";
    _headerView.showPlayButton = YES;
    _headerView.showShuffleButton = YES;
    _headerView.showLibraryButton = YES;
    _headerView.libraryOnTitle = @"In Library";
    _headerView.libraryOffTitle = @"Add to Library";
    __weak typeof(self) weakSelf = self;
    _headerView.onPlay = ^{
        SPAlbumDetailView *s = weakSelf;
        if (!s) return;
        SPAlbum *al = [s->_store albumWithID:s->_albumID];
        if (al.uri.length) [s.navigator playContextURI:al.uri];
    };
    _headerView.onShuffle = ^{
        SPAlbumDetailView *s = weakSelf;
        if (!s) return;
        [s.navigator setShuffleEnabled:YES];
        SPAlbum *al = [s->_store albumWithID:s->_albumID];
        if (al.uri.length) [s.navigator playContextURI:al.uri];
    };
    _headerView.onLibraryToggle = ^{
        SPAlbumDetailView *s = weakSelf;
        if (!s) return;
        [s.navigator toggleSaveAlbumID:s->_albumID];
    };
    _headerView.onMetadataLink = ^{
        SPAlbumDetailView *s = weakSelf;
        if (!s) return;
        SPAlbum *al = [s->_store albumWithID:s->_albumID];
        if (al.artistID.length) [s.navigator openArtistWithID:al.artistID];
    };
    [self addSubview:_headerView];

    _trackList = [[SPTrackListView alloc] initWithFrame:NSZeroRect store:store navigator:navigator];
    _trackList.showArtwork = NO;
    _trackList.showAlbumColumn = NO;
    _trackList.showColumnHeader = YES;
    _trackList.sortable = NO;
    _trackList.playWithSongRadio = NO;
    _trackList.topInset = 2.0;
    _trackList.bottomInset = SPThemeMetrics()->nowPlayingContentClearance;
    [self addSubview:_trackList];

    [_store addObserver:self];
    [self reloadData];
    return self;
}

- (void)dealloc { [_store removeObserver:self]; }
- (BOOL)isFlipped { return YES; }
- (SPTrackListView *)trackList { return _trackList; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) SPReleaseViewImages(self);
}

- (BOOL)isAlbumSaved {
    for (SPAlbum *a in _store.libraryAlbums) {
        if ([a.albumID isEqualToString:_albumID]) return YES;
    }
    return NO;
}

- (void)reloadData {
    SPAlbum *album = [_store albumWithID:_albumID];
    _trackList.contextURI = album.uri;
    NSMutableArray<SPTrack *> *tracks = [NSMutableArray new];
    int64_t totalMs = 0;
    for (NSString *tid in album.trackIDs) {
        SPTrack *t = [_store trackWithID:tid];
        if (t) {
            [tracks addObject:t];
            totalMs += MAX(0, t.durationMs);
        }
    }
    if (tracks.count == 0) {
        for (SPTrack *t in _store.libraryTracks) {
            if ([t.albumID isEqualToString:_albumID]) {
                [tracks addObject:t];
                totalMs += MAX(0, t.durationMs);
            }
        }
    }
    _trackList.tracks = tracks;

    NSString *year = album.releaseDate.length >= 4 ? [album.releaseDate substringToIndex:4] : nil;
    _headerView.kindText = year.length ? [NSString stringWithFormat:@"Album · %@", year] : @"Album";
    _headerView.titleText = album.name.length ? album.name : @"Album";
    _headerView.artworkURL = album.artworkURL.length ? album.artworkURL : album.artworkSmallURL;
    _headerView.metadataLinkText = album.artistName;
    NSInteger cnt = album.totalTrackCount > 0 ? album.totalTrackCount : (NSInteger)tracks.count;
    NSString *countStr = (cnt == 1) ? @"1 song" : [NSString stringWithFormat:@"%ld songs", (long)cnt];
    NSString *durStr = SPFormatTotalDurationMs(totalMs > 0 ? totalMs : album.totalDurationMs);
    _headerView.metadataText = durStr.length
        ? [NSString stringWithFormat:@"· %@ · %@", countStr, durStr]
        : [NSString stringWithFormat:@"· %@", countStr];
    _headerView.playEnabled = (tracks.count > 0 || album.uri.length > 0);
    _headerView.libraryButtonOn = [self isAlbumSaved];
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat headerH = [SPDetailHeaderView preferredHeightForWidth:w hasDescription:NO];
    NSRect headerFrame = NSMakeRect(0.0, 0.0, w, headerH);
    NSRect listFrame = NSMakeRect(0.0, headerH, w, MAX(0.0, h - headerH));
    if (!NSEqualRects(_headerView.frame, headerFrame)) _headerView.frame = headerFrame;
    if (!NSEqualRects(_trackList.frame, listFrame)) _trackList.frame = listFrame;
}

- (void)storeChanged:(SPChange *)change {
    if ([change.albums containsObject:_albumID] || change.libraryLists || change.tracks.count > 0) {
        [self reloadData];
    } else {
        [_trackList applyStoreChange:change];
    }
}

@end

#pragma mark - SPArtistDetailView

typedef NS_ENUM(NSInteger, SPDiscographyGroup) {
    SPDiscographyAlbums = 0,
    SPDiscographySingles,
    SPDiscographyCompilations,
};

@interface SPArtistDocumentView : NSView
@property (nonatomic) BOOL showPopular;
@property (nonatomic) CGFloat popularHeadingY;
@property (nonatomic) CGFloat discographyHeadingY;
@property (nonatomic) CGFloat discographyHeadingMaxX;
@property (nonatomic) BOOL discographyEmpty;
@end

@implementation SPArtistDocumentView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    const SPTypographyScale *typo = SPThemeTypography();
    CGFloat padX = SPThemeMetrics()->pageInset;

    if (_showPopular) {
        [@"Popular" drawInRect:NSMakeRect(padX, _popularHeadingY, 200.0, 24.0)
                withAttributes:SPSemanticTextAttributes(typo->title2, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
    }
    CGFloat discogTitleW = (_discographyHeadingMaxX > padX + 20.0)
        ? MIN(200.0, _discographyHeadingMaxX - padX)
        : 200.0;
    [@"Discography" drawInRect:NSMakeRect(padX, _discographyHeadingY, discogTitleW, 24.0)
                withAttributes:SPSemanticTextAttributes(typo->title2, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    if (_discographyEmpty) {
        [@"No releases in this section." drawInRect:NSMakeRect(padX, _discographyHeadingY + 34.0, 260.0, 18.0)
                                    withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    }
}

@end

@implementation SPArtistDetailView {
    SPStore *_store;
    NSScrollView *_scroll;
    SPArtistDocumentView *_doc;
    SPDetailHeaderView *_headerView;
    SPTrackListView *_topTracksList;
    SPSegmentedControl *_discogPicker;
    SPCardGridView *_discographyGrid;
    SPDiscographyGroup _selectedGroup;
    BOOL _userPickedGroup;
}

- (instancetype)initWithFrame:(NSRect)frame artistID:(NSString *)artistID store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _artistID = [artistID copy];
    _store = store;
    _navigator = navigator;

    _scroll = [[NSScrollView alloc] initWithFrame:self.bounds];
    _scroll.drawsBackground = NO;
    _scroll.hasVerticalScroller = YES;
    _scroll.hasHorizontalScroller = NO;
    _scroll.scrollerStyle = NSScrollerStyleOverlay;
    _scroll.autohidesScrollers = YES;
    _scroll.automaticallyAdjustsContentInsets = NO;

    _doc = [[SPArtistDocumentView alloc] initWithFrame:self.bounds];
    _scroll.documentView = _doc;
    [self addSubview:_scroll];

    _headerView = [[SPDetailHeaderView alloc] initWithFrame:NSZeroRect];
    _headerView.artworkCircular = YES;
    _headerView.placeholderSymbol = @"person.fill";
    _headerView.kindText = @"Artist";
    _headerView.showPlayButton = YES;
    _headerView.showShuffleButton = NO;
    _headerView.showLibraryButton = YES;
    _headerView.libraryOnTitle = @"Following";
    _headerView.libraryOffTitle = @"Follow";
    __weak typeof(self) weakSelf = self;
    _headerView.onPlay = ^{
        SPArtistDetailView *s = weakSelf;
        if (!s) return;
        SPArtist *ar = [s->_store artistWithID:s->_artistID];
        if (ar.uri.length) [s.navigator playContextURI:ar.uri];
    };
    _headerView.onLibraryToggle = ^{
        SPArtistDetailView *s = weakSelf;
        if (!s) return;
        [s.navigator toggleFollowArtistID:s->_artistID];
    };
    [_doc addSubview:_headerView];

    _topTracksList = [[SPTrackListView alloc] initWithFrame:NSZeroRect store:store navigator:navigator];
    _topTracksList.showArtwork = YES;
    _topTracksList.showAlbumColumn = YES;
    _topTracksList.playWithSongRadio = YES;
    _topTracksList.scrollingEnabled = NO;
    _topTracksList.bottomInset = 4.0;
    [_doc addSubview:_topTracksList];

    _discogPicker = [SPSegmentedControl segmentedControlWithLabels:@[ @"Albums", @"Singles & EPs", @"Compilations" ]];
    _discogPicker.selectedSegment = 0;
    _discogPicker.onSelectSegment = ^(NSInteger seg) {
        SPArtistDetailView *s = weakSelf;
        if (!s) return;
        s->_userPickedGroup = YES;
        s->_selectedGroup = (SPDiscographyGroup)seg;
        [s reloadData];
    };
    [_doc addSubview:_discogPicker];

    _discographyGrid = [[SPCardGridView alloc] initWithFrame:NSZeroRect];
    _discographyGrid.topPadding = 8.0;
    _discographyGrid.bottomPadding = SPThemeMetrics()->nowPlayingContentClearance;
    _discographyGrid.scrollingEnabled = NO;
    _discographyGrid.onSelectItem = ^(SPCardItem *item) {
        SPAlbum *al = (SPAlbum *)item.representedObject;
        if (al.albumID.length) [weakSelf.navigator openAlbumWithID:al.albumID];
    };
    _discographyGrid.onPlayItem = ^(SPCardItem *item) {
        if (item.contextURI.length) [weakSelf.navigator playContextURI:item.contextURI];
    };
    _discographyGrid.contextMenuProvider = ^NSMenu *(SPCardItem *item) {
        SPArtistDetailView *s = weakSelf;
        return s ? SPBuildEntityContextMenu(item.representedObject, NO, item.contextURI, s->_store, s.navigator) : nil;
    };
    [_doc addSubview:_discographyGrid];

    [_store addObserver:self];
    [self reloadData];
    return self;
}

- (void)dealloc { [_store removeObserver:self]; }
- (BOOL)isFlipped { return YES; }
- (SPTrackListView *)topTracksList { return _topTracksList; }
- (SPCardGridView *)discographyGrid { return _discographyGrid; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) SPReleaseViewImages(self);
}

- (BOOL)isArtistFollowed {
    for (SPArtist *a in _store.libraryArtists) {
        if ([a.artistID isEqualToString:_artistID]) return YES;
    }
    return NO;
}

+ (SPDiscographyGroup)groupForAlbum:(SPAlbum *)al {
    NSString *t = al.albumType.lowercaseString ?: @"";
    if ([t isEqualToString:@"single"] || [t isEqualToString:@"ep"]) return SPDiscographySingles;
    if ([t isEqualToString:@"compilation"]) return SPDiscographyCompilations;
    return SPDiscographyAlbums;
}

- (void)reloadData {
    SPArtist *artist = [_store artistWithID:_artistID];
    _headerView.titleText = artist.name.length ? artist.name : @"Artist";
    _headerView.artworkURL = artist.artworkURL.length ? artist.artworkURL : artist.artworkSmallURL;
    _headerView.libraryButtonOn = [self isArtistFollowed];

    // Popular tracks
    NSMutableArray<SPTrack *> *topTracks = [NSMutableArray new];
    for (NSString *tid in artist.topTrackIDs) {
        SPTrack *t = [_store trackWithID:tid];
        if (t) [topTracks addObject:t];
    }
    if (topTracks.count == 0) {
        for (SPTrack *t in _store.libraryTracks) {
            if ([t.artistID isEqualToString:_artistID]) {
                [topTracks addObject:t];
                if (topTracks.count >= 5) break;
            }
        }
    }
    _topTracksList.tracks = topTracks;

    // Collect all discography albums
    NSMutableArray<SPAlbum *> *allAlbums = [NSMutableArray new];
    NSMutableSet<NSString *> *seen = [NSMutableSet new];
    for (NSString *alID in artist.albumIDs) {
        SPAlbum *al = [_store albumWithID:alID];
        if (al && ![seen containsObject:al.albumID]) {
            [seen addObject:al.albumID];
            [allAlbums addObject:al];
        }
    }
    if (allAlbums.count == 0) {
        for (SPAlbum *al in _store.libraryAlbums) {
            if ([al.artistID isEqualToString:_artistID] && ![seen containsObject:al.albumID]) {
                [seen addObject:al.albumID];
                [allAlbums addObject:al];
            }
        }
    }

    if (!_userPickedGroup && allAlbums.count > 0) {
        // Default to first group that has releases (matching Spotifly ArtistDetailView)
        SPDiscographyGroup best = SPDiscographyAlbums;
        BOOL hasAlbums = NO, hasSingles = NO, hasComps = NO;
        for (SPAlbum *al in allAlbums) {
            SPDiscographyGroup g = [SPArtistDetailView groupForAlbum:al];
            if (g == SPDiscographyAlbums) hasAlbums = YES;
            else if (g == SPDiscographySingles) hasSingles = YES;
            else hasComps = YES;
        }
        if (hasAlbums) best = SPDiscographyAlbums;
        else if (hasSingles) best = SPDiscographySingles;
        else if (hasComps) best = SPDiscographyCompilations;
        _selectedGroup = best;
        _discogPicker.selectedSegment = (NSInteger)best;
    }

    NSMutableArray<SPCardItem *> *discog = [NSMutableArray new];
    for (SPAlbum *al in allAlbums) {
        if ([SPArtistDetailView groupForAlbum:al] != _selectedGroup) continue;
        SPCardItem *card = [[SPCardItem alloc] initWithKey:al.albumID
                                                     title:al.name
                                                  subtitle:(al.releaseDate.length >= 4 ? [al.releaseDate substringToIndex:4] : @"")
                                                artworkURL:al.artworkSmallURL ?: al.artworkURL
                                                  circular:NO
                                                contextURI:al.uri
                                         representedObject:al];
        card.placeholderSymbol = @"opticaldisc";
        [discog addObject:card];
    }
    _discographyGrid.items = discog;
    _doc.discographyEmpty = (discog.count == 0);
    self.needsLayout = YES;
    _doc.needsDisplay = YES;
}

- (void)layout {
    [super layout];
    if (!NSEqualRects(_scroll.frame, self.bounds)) {
        _scroll.frame = self.bounds;
    }
    CGFloat w = MAX(320.0, self.bounds.size.width);
    CGFloat padX = SPThemeMetrics()->pageInset;

    CGFloat headerH = [SPDetailHeaderView preferredHeightForWidth:w hasDescription:NO];
    NSRect headerFrame = NSMakeRect(0.0, 0.0, w, headerH);
    if (!NSEqualRects(_headerView.frame, headerFrame)) _headerView.frame = headerFrame;

    BOOL prevShowPopular = _doc.showPopular;
    CGFloat prevPopularY = _doc.popularHeadingY;
    CGFloat prevDiscogY = _doc.discographyHeadingY;

    CGFloat y = headerH + 18.0;
    CGFloat topTracksH = _topTracksList.tracks.count > 0
        ? ((CGFloat)_topTracksList.tracks.count * SPThemeMetrics()->trackRowHeight + 8.0)
        : 0.0;
    if (topTracksH > 0) {
        _doc.showPopular = YES;
        _doc.popularHeadingY = y;
        y += 30.0;
        _topTracksList.hidden = NO;
        NSRect tracksFrame = NSMakeRect(0.0, y, w, topTracksH);
        if (!NSEqualRects(_topTracksList.frame, tracksFrame)) _topTracksList.frame = tracksFrame;
        y += topTracksH + 18.0;
    } else {
        _doc.showPopular = NO;
        _topTracksList.hidden = YES;
    }

    _doc.discographyHeadingY = y;
    CGFloat maxContentW = MAX(0.0, w - padX * 2.0);
    [_discogPicker sizeToFit];
    CGFloat pw = MIN(_discogPicker.frame.size.width, maxContentW);
    CGFloat ph = _discogPicker.frame.size.height;
    CGFloat minPickerX = padX + 120.0;
    if (minPickerX + pw > w - padX) {
        CGFloat availAfterTitle = MAX(0.0, (w - padX) - minPickerX);
        if (availAfterTitle >= 150.0) {
            pw = MIN(pw, availAfterTitle);
        }
    }
    CGFloat px = MAX(padX, w - padX - pw);
    NSRect pickerFrame = NSMakeRect(px, y - 2.0, pw, ph);
    if (!NSEqualRects(_discogPicker.frame, pickerFrame)) _discogPicker.frame = pickerFrame;
    _doc.discographyHeadingMaxX = MAX(padX, px - 10.0);
    y += 32.0;

    // Guarantee >= 200pt discography height even at min window size (760x520).
    CGFloat discogH = _discographyGrid.items.count > 0
        ? MAX(220.0, [_discographyGrid contentHeightForWidth:w])
        : MAX(180.0, self.bounds.size.height - y);
    NSRect discogFrame = NSMakeRect(0.0, y, w, discogH);
    if (!NSEqualRects(_discographyGrid.frame, discogFrame)) _discographyGrid.frame = discogFrame;

    CGFloat minH = MAX(self.bounds.size.height, _scroll.contentView.bounds.size.height);
    NSSize docSize = NSMakeSize(w, MAX(minH, y + discogH));
    BOOL docChanged = !NSEqualSizes(_doc.frame.size, docSize);
    if (docChanged) {
        [_doc setFrameSize:docSize];
    }
    if (docChanged || prevShowPopular != _doc.showPopular ||
        fabs(prevPopularY - _doc.popularHeadingY) > 0.5 ||
        fabs(prevDiscogY - _doc.discographyHeadingY) > 0.5) {
        _doc.needsDisplay = YES;
    }
}

- (void)storeChanged:(SPChange *)change {
    BOOL relevantTrack = NO;
    if (change.tracks.count > 0) {
        SPArtist *ar = [_store artistWithID:_artistID];
        for (NSString *tid in ar.topTrackIDs) {
            if ([change.tracks containsObject:tid]) { relevantTrack = YES; break; }
        }
    }
    if ([change.artists containsObject:_artistID] || change.albums.count > 0 || change.libraryLists || relevantTrack) {
        [self reloadData];
    } else {
        [_topTracksList applyStoreChange:change];
    }
}

@end

#pragma mark - SPPlaylistDetailView

@implementation SPPlaylistDetailView {
    SPStore *_store;
    SPDetailHeaderView *_headerView;
    SPTrackListView *_trackList;
    NSArray<SPPlaylistItem *> *_sourcePlaylistItems;
    NSArray<NSNumber *> *_sourcePlaylistPositions;
}

- (instancetype)initWithFrame:(NSRect)frame playlistID:(NSString *)playlistID store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _playlistID = [playlistID copy];
    _store = store;
    _navigator = navigator;

    _headerView = [[SPDetailHeaderView alloc] initWithFrame:NSZeroRect];
    _headerView.placeholderSymbol = @"music.note.list";
    _headerView.showPlayButton = YES;
    _headerView.showShuffleButton = YES;
    _headerView.libraryOnTitle = @"In Library";
    _headerView.libraryOffTitle = @"Add to Library";
    __weak typeof(self) weakSelf = self;
    _headerView.onPlay = ^{
        SPPlaylistDetailView *s = weakSelf;
        if (!s) return;
        SPPlaylist *pl = [s->_store playlistWithID:s->_playlistID];
        if (pl.uri.length) [s.navigator playContextURI:pl.uri];
    };
    _headerView.onShuffle = ^{
        SPPlaylistDetailView *s = weakSelf;
        if (!s) return;
        [s.navigator setShuffleEnabled:YES];
        SPPlaylist *pl = [s->_store playlistWithID:s->_playlistID];
        if (pl.uri.length) [s.navigator playContextURI:pl.uri];
    };
    _headerView.onLibraryToggle = ^{
        SPPlaylistDetailView *s = weakSelf;
        if (!s) return;
        [s.navigator toggleFollowPlaylistID:s->_playlistID];
    };
    [self addSubview:_headerView];

    _trackList = [[SPTrackListView alloc] initWithFrame:NSZeroRect store:store navigator:navigator];
    _trackList.showArtwork = YES;
    _trackList.showAlbumColumn = YES;
    _trackList.showColumnHeader = YES;
    _trackList.sortable = YES;
    _trackList.playWithSongRadio = NO;
    _trackList.topInset = 2.0;
    _trackList.bottomInset = SPThemeMetrics()->nowPlayingContentClearance;
    _trackList.extraMenuItemsProvider = ^NSArray<NSMenuItem *> *(SPTrack *track, NSUInteger index) {
        SPPlaylistDetailView *s = weakSelf;
        if (!s) return nil;
        SPPlaylist *pl = [s->_store playlistWithID:s->_playlistID];
        if (!pl || ![s isOwnerOfPlaylist:pl]) return nil;

        NSUInteger srcIdx = [s->_trackList sourceIndexForDisplayIndex:index];
        NSString *uid = nil;
        NSInteger origPos = -1;
        if (srcIdx < s->_sourcePlaylistItems.count && srcIdx < s->_sourcePlaylistPositions.count) {
            SPPlaylistItem *item = s->_sourcePlaylistItems[srcIdx];
            if ([item.trackID isEqualToString:track.trackID]) {
                uid = item.uid;
                origPos = s->_sourcePlaylistPositions[srcIdx].integerValue;
            }
        }
        NSMenuItem *rem = [[NSMenuItem alloc] initWithTitle:@"Remove from this Playlist"
                                                     action:@selector(removeTrackFromPlaylist:)
                                              keyEquivalent:@""];
        rem.target = s;
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:track.trackID forKey:@"trackID"];
        if (uid.length) info[@"uid"] = uid;
        if (origPos >= 0) info[@"index"] = @(origPos);
        rem.representedObject = [info copy];
        rem.image = SPSFSymbolImage(@"trash", 12.0, NSFontWeightRegular, nil);
        return @[ rem ];
    };
    [self addSubview:_trackList];

    [_store addObserver:self];
    [self reloadData];
    return self;
}

- (void)dealloc { [_store removeObserver:self]; }
- (BOOL)isFlipped { return YES; }
- (SPTrackListView *)trackList { return _trackList; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) SPReleaseViewImages(self);
}

- (BOOL)isOwnerOfPlaylist:(SPPlaylist *)pl {
    if (!pl || !pl.ownerID.length) return NO;
    NSString *me = _store.userProfile.username;
    return (me.length > 0 && [pl.ownerID isEqualToString:me]);
}

- (BOOL)isFollowedPlaylist {
    for (SPPlaylist *p in _store.libraryPlaylists) {
        if ([p.playlistID isEqualToString:_playlistID]) return YES;
    }
    return NO;
}

- (NSMenu *)buildPlaylistOptionsMenu {
    SPPlaylist *pl = [_store playlistWithID:_playlistID];
    BOOL owner = [self isOwnerOfPlaylist:pl];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];

    if (owner) {
        NSMenuItem *rename = [[NSMenuItem alloc] initWithTitle:@"Edit Details..." action:@selector(renamePlaylistPrompt:) keyEquivalent:@""];
        rename.target = self;
        rename.image = SPSFSymbolImage(@"pencil", 12.0, NSFontWeightRegular, nil);
        [menu addItem:rename];
    }

    NSMenuItem *copyLink = [[NSMenuItem alloc] initWithTitle:@"Copy Link" action:@selector(copyPlaylistLink:) keyEquivalent:@""];
    copyLink.target = self;
    copyLink.image = SPSFSymbolImage(@"link", 12.0, NSFontWeightRegular, nil);
    [menu addItem:copyLink];

    [menu addItem:[NSMenuItem separatorItem]];

    NSString *delTitle = owner ? @"Delete Playlist" : @"Unfollow Playlist";
    NSMenuItem *del = [[NSMenuItem alloc] initWithTitle:delTitle action:@selector(deletePlaylistPrompt:) keyEquivalent:@""];
    del.target = self;
    del.image = SPSFSymbolImage(@"trash", 12.0, NSFontWeightRegular, nil);
    [menu addItem:del];
    return menu;
}

- (void)showPlaylistMenuFromView:(NSView *)anchor {
    NSMenu *menu = [self buildPlaylistOptionsMenu];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0.0, anchor.bounds.size.height + 4.0) inView:anchor];
}

- (void)copyPlaylistLink:(id)sender {
    (void)sender;
    if (!_playlistID.length) return;
    NSString *url = [NSString stringWithFormat:@"https://open.spotify.com/playlist/%@", _playlistID];
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:url forType:NSPasteboardTypeString];
}

- (void)renamePlaylistPrompt:(id)sender {
    (void)sender;
    SPPlaylist *pl = [_store playlistWithID:_playlistID];
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Edit Playlist Details";
    alert.informativeText = @"Enter a new name for this playlist:";
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    field.stringValue = pl.name ?: @"";
    alert.accessoryView = field;
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        NSString *trimmed = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (trimmed.length) [_navigator renamePlaylistID:_playlistID toName:trimmed];
    }
}

- (void)deletePlaylistPrompt:(id)sender {
    (void)sender;
    SPPlaylist *pl = [_store playlistWithID:_playlistID];
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = [NSString stringWithFormat:@"Delete \"%@\"?", pl.name ?: @"Playlist"];
    alert.informativeText = @"This removes the playlist from your library.";
    [alert addButtonWithTitle:@"Delete"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        [_navigator deletePlaylistID:_playlistID];
    }
}

- (void)removeTrackFromPlaylist:(NSMenuItem *)sender {
    NSDictionary *info = (NSDictionary *)sender.representedObject;
    NSString *tid = info[@"trackID"];
    NSString *uid = info[@"uid"];
    NSNumber *idxNum = info[@"index"];
    NSInteger origPos = idxNum ? idxNum.integerValue : -1;
    if (tid.length) [_navigator removeTrackID:tid uid:uid atIndex:origPos fromPlaylistID:_playlistID];
}

- (void)reloadData {
    SPPlaylist *pl = [_store playlistWithID:_playlistID];
    _trackList.contextURI = pl.uri;
    NSMutableArray<SPTrack *> *tracks = [NSMutableArray arrayWithCapacity:pl.items.count];
    NSMutableArray<SPPlaylistItem *> *srcItems = [NSMutableArray arrayWithCapacity:pl.items.count];
    NSMutableArray<NSNumber *> *srcPos = [NSMutableArray arrayWithCapacity:pl.items.count];
    int64_t totalMs = 0;
    for (NSUInteger i = 0; i < pl.items.count; i++) {
        SPPlaylistItem *item = pl.items[i];
        SPTrack *t = [_store trackWithID:item.trackID];
        if (t) {
            [tracks addObject:t];
            [srcItems addObject:item];
            [srcPos addObject:@(i)];
            totalMs += MAX(0, t.durationMs);
        }
    }
    _sourcePlaylistItems = [srcItems copy];
    _sourcePlaylistPositions = [srcPos copy];
    NSMutableDictionary<NSString *, NSNumber *> *addedAt = [NSMutableDictionary dictionaryWithCapacity:srcItems.count];
    for (SPPlaylistItem *item in srcItems) addedAt[item.trackID] = @(item.addedAt);
    _trackList.addedAtByTrackID = addedAt;
    _trackList.tracks = tracks;

    BOOL owner = [self isOwnerOfPlaylist:pl];
    BOOL followed = [self isFollowedPlaylist];
    _headerView.kindText = (owner || !followed) ? @"Playlist" : @"Playlist · Following";
    _headerView.titleText = pl.name.length ? pl.name : @"Playlist";
    _headerView.descriptionText = pl.playlistDescription;
    _headerView.artworkURL = pl.artworkURL.length ? pl.artworkURL : pl.artworkSmallURL;
    _headerView.showLibraryButton = !owner;
    _headerView.libraryButtonOn = followed;

    NSInteger cnt = tracks.count > 0 ? (NSInteger)tracks.count : pl.totalTrackCount;
    NSString *countStr = (cnt == 1) ? @"1 song" : [NSString stringWithFormat:@"%ld songs", (long)cnt];
    NSString *durStr = SPFormatTotalDurationMs(totalMs);
    NSMutableArray<NSString *> *parts = [NSMutableArray new];
    if (pl.ownerName.length) [parts addObject:[NSString stringWithFormat:@"By %@", pl.ownerName]];
    [parts addObject:countStr];
    if (durStr.length) [parts addObject:durStr];
    _headerView.metadataText = [parts componentsJoinedByString:@" · "];
    _headerView.playEnabled = (tracks.count > 0 || pl.uri.length > 0);
    self.needsLayout = YES;
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    SPPlaylist *pl = [_store playlistWithID:_playlistID];
    CGFloat headerH = [SPDetailHeaderView preferredHeightForWidth:w hasDescription:(pl.playlistDescription.length > 0)];
    NSRect headerFrame = NSMakeRect(0.0, 0.0, w, headerH);
    NSRect listFrame = NSMakeRect(0.0, headerH, w, MAX(0.0, h - headerH));
    if (!NSEqualRects(_headerView.frame, headerFrame)) _headerView.frame = headerFrame;
    if (!NSEqualRects(_trackList.frame, listFrame)) _trackList.frame = listFrame;
}

- (void)storeChanged:(SPChange *)change {
    BOOL relevantTrack = NO;
    if (change.tracks.count > 0) {
        SPPlaylist *pl = [_store playlistWithID:_playlistID];
        for (SPPlaylistItem *item in pl.items) {
            if ([change.tracks containsObject:item.trackID]) { relevantTrack = YES; break; }
        }
    }
    if ([change.playlists containsObject:_playlistID] || change.libraryLists || relevantTrack) {
        [self reloadData];
    } else {
        [_trackList applyStoreChange:change];
    }
}

@end

