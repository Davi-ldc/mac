// Virtualized track row, table header, and track list view.
#import "ui/kit/controls.h"
#import "render/images.h"
#import "render/waveform.h"
#import "theme/theme.h"

#import <math.h>

static const CGFloat kAddedColumnWidth = 104.0;

SPTrackColumnLayout SPComputeTrackColumns(CGFloat width, BOOL showArtwork, BOOL showAlbumColumn, BOOL showAddedColumn) {
    CGFloat contentX = showArtwork ? 94.0 : 52.0;
    CGFloat durationRight = width - 74.0;
    CGFloat rightEdge = durationRight - 54.0;
    // The columns go as the room does: the date first, then the album.
    BOOL drawAdded = showAddedColumn && (rightEdge - contentX > 420.0);
    CGFloat addedX = drawAdded ? rightEdge - kAddedColumnWidth : 0.0;
    if (drawAdded) rightEdge = addedX - 10.0;
    BOOL drawAlbum = showAlbumColumn && (rightEdge - contentX > 280.0);
    CGFloat titleW = drawAlbum ? floor((rightEdge - contentX) * 0.56) : MAX(40.0, rightEdge - contentX - 8.0);
    CGFloat albumX = drawAlbum ? (contentX + titleW + 14.0) : 0.0;
    CGFloat albumW = drawAlbum ? MAX(20.0, rightEdge - albumX - 8.0) : 0.0;
    return (SPTrackColumnLayout){
        .contentX = contentX,
        .titleW = titleW,
        .showAlbum = drawAlbum,
        .albumX = albumX,
        .albumW = albumW,
        .showAdded = drawAdded,
        .addedX = addedX,
        .durationRight = durationRight,
        .rightEdge = rightEdge,
    };
}

#pragma mark - SPTrackRowView

@implementation SPTrackRowView {
    SPHeartButton *_heartButton;
    SPButton *_moreButton;
    SPWaveformView *_waveform;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _showArtwork = YES;
    _showAlbumColumn = YES;

    _heartButton = [[SPHeartButton alloc] initWithFrame:NSZeroRect];
    _heartButton.iconPointSize = 12.5;
    __weak typeof(self) weakSelf = self;
    _heartButton.onToggle = ^{
        SPTrackRowView *s = weakSelf;
        if (s && s.track && s.onToggleFavorite) {
            s.onToggleFavorite(s.track);
        }
    };
    [self addSubview:_heartButton];

    _moreButton = [SPButton iconButton:SPIconMore size:13.0 frame:NSZeroRect];
    _moreButton.onClick = ^{
        SPTrackRowView *s = weakSelf;
        if (s && s.track && s.onMoreClick) {
            s.onMoreClick(s.track, s->_moreButton);
        }
    };
    [self addSubview:_moreButton];
    return self;
}

- (SPHeartButton *)heartButton { return _heartButton; }
- (BOOL)hasWaveformAttached { return _waveform != nil && _waveform.superview == self; }

- (void)setTrack:(SPTrack *)track {
    if (_track && ![_track.artworkSmallURL isEqualToString:track.artworkSmallURL] &&
        ![_track.artworkURL isEqualToString:track.artworkURL]) {
        [self.imageHolder removeAllImages];
    }
    _track = track;
    self.needsDisplay = YES;
}

- (void)setIsFavorited:(BOOL)isFavorited {
    _isFavorited = isFavorited;
    _heartButton.favorited = isFavorited;
}

- (void)setIsPlayingTrack:(BOOL)isPlayingTrack {
    if (_isPlayingTrack == isPlayingTrack) return;
    _isPlayingTrack = isPlayingTrack;
    [self syncWaveformAttachment];
    self.needsDisplay = YES;
}

- (void)setIsAudioPlaying:(BOOL)isAudioPlaying {
    if (_isAudioPlaying == isAudioPlaying) return;
    _isAudioPlaying = isAudioPlaying;
    _waveform.playing = _isPlayingTrack && _isAudioPlaying;
    self.needsDisplay = YES;
}

- (void)setIsDimmed:(BOOL)isDimmed {
    if (_isDimmed == isDimmed) return;
    _isDimmed = isDimmed;
    self.needsDisplay = YES;
}

- (void)setBadgeTag:(NSString *)badgeTag {
    if ([_badgeTag isEqualToString:badgeTag ?: @""]) return;
    _badgeTag = [badgeTag copy];
    self.needsDisplay = YES;
}

- (void)syncWaveformAttachment {
    if (_isPlayingTrack) {
        if (!_waveform) {
            _waveform = [[SPWaveformView alloc] initWithFrame:NSMakeRect(22.0, 16.0, 14.0, 14.0)];
        }
        if (_waveform.superview != self) {
            [self addSubview:_waveform];
        }
        _waveform.playing = _isAudioPlaying;
        self.needsLayout = YES;
    } else if (_waveform) {
        _waveform.playing = NO;
        [_waveform removeFromSuperview];
        _waveform = nil;
    }
}

- (void)prepareForReuse {
    [super prepareForReuse];
    _track = nil;
    _isPlayingTrack = NO;
    _isAudioPlaying = NO;
    _isFavorited = NO;
    _isDimmed = NO;
    _badgeTag = nil;
    _heartButton.favorited = NO;
    if (_waveform) {
        _waveform.playing = NO;
        [_waveform removeFromSuperview];
        _waveform = nil;
    }
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    _moreButton.frame = NSMakeRect(w - 40.0, floor((h - 22.0) * 0.5), 22.0, 22.0);
    _heartButton.frame = NSMakeRect(w - 66.0, floor((h - 22.0) * 0.5), 22.0, 22.0);
    if (_waveform) {
        _waveform.frame = NSMakeRect(24.0, floor((h - 14.0) * 0.5), 14.0, 14.0);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!_track) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    const SPLayoutMetrics *m = SPThemeMetrics();

    NSRect b = self.bounds;
    if (self.isSelected || self.isHovered || _alternateBackground) {
        NSColor *rowBg = self.isSelected ? SPSelectedRowFillColor()
                       : self.isHovered ? SPHoverFillColor() : NSColor.alternatingContentBackgroundColors.lastObject;
        CGContextSetFillColorWithColor(ctx, rowBg.CGColor);
        CGPathRef p = CGPathCreateWithRoundedRect(NSInsetRect(b, 14.0, 0.0), 5.0, 5.0, NULL);
        CGContextAddPath(ctx, p);
        CGContextFillPath(ctx);
        CGPathRelease(p);
    }

    BOOL dimmed = (!_track.playable || _isDimmed);
    CGContextSaveGState(ctx);
    if (dimmed) CGContextSetAlpha(ctx, 0.50);

    // Column 1: # / waveform (drawn by subview when playing)
    if (!_isPlayingTrack) {
        if (self.isHovered && _track.playable) {
            SPDrawIconSemantic(SPIconPlay, CGRectMake(24.0, floor((b.size.height - 12.0) * 0.5), 12.0, 12.0),
                               11.0, NSFontWeightRegular, SPLabelColor());
        } else {
            NSString *num = [NSString stringWithFormat:@"%lu", (unsigned long)_displayNumber];
            NSDictionary *numAttrs = SPSemanticTextAttributes(typo->monoTime, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentRight);
            [num drawInRect:NSMakeRect(16.0, floor((b.size.height - 14.0) * 0.5), 26.0, 15.0) withAttributes:numAttrs];
        }
    }

    // Column 2: 32pt artwork
    if (_showArtwork) {
        CGRect artRect = CGRectMake(52.0, floor((b.size.height - 32.0) * 0.5), 32.0, 32.0);
        NSString *artStr = _track.artworkSmallURL.length ? _track.artworkSmallURL : _track.artworkURL;
        CGImageRef img = NULL;
        if (artStr.length) {
            NSURL *u = [NSURL URLWithString:artStr];
            if (u) {
                CGFloat scale = self.window.backingScaleFactor ?: 2.0;
                img = [self.imageHolder imageWithURL:u pixels:ceil(32.0 * scale)];
            }
        }
        SPDrawArtworkSemantic(ctx, img, artRect, m->radiusSM, NO, @"music.note", 13.0, 0.0);
    }

    SPTrackColumnLayout cols = SPComputeTrackColumns(b.size.width, _showArtwork, _showAlbumColumn, _addedText != nil);
    CGFloat x = cols.contentX;
    CGFloat titleW = cols.titleW;

    // Optional subtle queue section badge (dynamically sized to text)
    CGFloat tagW = 0.0;
    NSDictionary *tagAttrs = nil;
    if (_badgeTag.length) {
        SPTextStyle tagStyle = {9.5, NSFontWeightMedium, 12.0, 0.0, NO};
        tagAttrs = SPSemanticTextAttributes(tagStyle, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentCenter);
        NSSize tsz = [_badgeTag sizeWithAttributes:tagAttrs];
        tagW = MIN(104.0, MAX(24.0, ceil(tsz.width) + 10.0));
    }
    CGFloat tagReserve = (tagW > 0.0 && titleW > tagW + 64.0) ? (tagW + 8.0) : 0.0;

    NSColor *titleColor = _isPlayingTrack ? SPAccentColor() : SPLabelColor();
    SPTextStyle titleStyle = _isPlayingTrack ? typo->bodyMedium : typo->body;
    NSDictionary *titleAttrs = SPSemanticTextAttributes(titleStyle, titleColor, NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
    CGFloat textY = floor((b.size.height - 34.0) * 0.5);
    CGFloat maxTitleW = MAX(20.0, titleW - tagReserve);
    [_track.name drawInRect:NSMakeRect(x, textY, maxTitleW, 18.0) withAttributes:titleAttrs];

    if (tagReserve > 0.0 && tagAttrs) {
        NSSize nameSz = [_track.name sizeWithAttributes:titleAttrs];
        CGFloat tagX = MIN(x + titleW - tagW, x + ceil(nameSz.width) + 8.0);
        CGRect tagRect = CGRectMake(tagX, textY + 1.5, tagW, 15.0);
        CGContextSetFillColorWithColor(ctx, SPQuaternaryFillColor().CGColor);
        CGPathRef tp = CGPathCreateWithRoundedRect(tagRect, 4.0, 4.0, NULL);
        CGContextAddPath(ctx, tp);
        CGContextFillPath(ctx);
        CGPathRelease(tp);
        [_badgeTag drawInRect:CGRectMake(tagX, textY + 2.5, tagW, 13.0) withAttributes:tagAttrs];
    }

    if (_track.artistName.length) {
        NSDictionary *artAttrs = SPSemanticTextAttributes(typo->caption, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
        [_track.artistName drawInRect:NSMakeRect(x, textY + 18.0, titleW, 15.0) withAttributes:artAttrs];
    }

    // Album column
    if (cols.showAlbum && _track.albumName.length) {
        NSDictionary *albAttrs = SPSemanticTextAttributes(typo->callout, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
        [_track.albumName drawInRect:NSMakeRect(cols.albumX, floor((b.size.height - 16.0) * 0.5), cols.albumW, 17.0) withAttributes:albAttrs];
    }

    if (cols.showAdded && _addedText.length) {
        NSDictionary *addedAttrs = SPSemanticTextAttributes(typo->callout, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft);
        [_addedText drawInRect:NSMakeRect(cols.addedX, floor((b.size.height - 16.0) * 0.5), kAddedColumnWidth, 17.0) withAttributes:addedAttrs];
    }

    // Duration column
    NSString *dur = SPFormatDurationMs(_track.durationMs);
    NSDictionary *durAttrs = SPSemanticTextAttributes(typo->monoTime, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentRight);
    [dur drawInRect:NSMakeRect(cols.durationRight - 46.0, floor((b.size.height - 14.0) * 0.5), 44.0, 15.0) withAttributes:durAttrs];

    CGContextRestoreGState(ctx);
}

@end

#pragma mark - SPTrackTableHeaderView

@interface SPTrackTableHeaderView : NSView
@property (nonatomic) BOOL showArtwork;
@property (nonatomic) BOOL showAlbumColumn;
@property (nonatomic) BOOL showAddedColumn;
@property (nonatomic) BOOL sortable;
@property (nonatomic) SPTrackSortColumn sortColumn;
@property (nonatomic) BOOL sortAscending;
@property (nonatomic, copy, nullable) void (^onSortColumn)(SPTrackSortColumn col);
@end

@implementation SPTrackTableHeaderView

- (BOOL)isFlipped { return YES; }

- (void)mouseDown:(NSEvent *)event {
    if (!_sortable || !_onSortColumn) return;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    SPTrackColumnLayout cols = SPComputeTrackColumns(self.bounds.size.width, _showArtwork, _showAlbumColumn, _showAddedColumn);

    if (pt.x < 48.0) {
        _onSortColumn(SPTrackSortNumber);
    } else if (!cols.showAlbum ? (pt.x < cols.rightEdge) : (pt.x < cols.albumX - 6.0)) {
        _onSortColumn(SPTrackSortTitle);
    } else if (cols.showAlbum && pt.x < cols.rightEdge) {
        _onSortColumn(SPTrackSortAlbum);
    } else if (cols.showAdded && pt.x >= cols.addedX && pt.x < cols.addedX + kAddedColumnWidth) {
        _onSortColumn(SPTrackSortAdded);
    } else if (pt.x >= cols.durationRight - 52.0 && pt.x <= cols.durationRight + 4.0) {
        _onSortColumn(SPTrackSortDuration);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    SPTrackColumnLayout cols = SPComputeTrackColumns(w, _showArtwork, _showAlbumColumn, _showAddedColumn);
    SPTextStyle hdrStyle = {11.0, NSFontWeightMedium, 14.0, 0.0, NO};
    NSDictionary *leftAttrs = SPSemanticTextAttributes(hdrStyle, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft);
    NSDictionary *rightAttrs = SPSemanticTextAttributes(hdrStyle, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentRight);

    CGFloat y = floor((h - 14.0) * 0.5);
    NSString *numLabel = (_sortColumn == SPTrackSortNumber) ? (_sortAscending ? @"# ▴" : @"# ▾") : @"#";
    [numLabel drawInRect:NSMakeRect(16.0, y, 28.0, 14.0) withAttributes:rightAttrs];

    CGFloat titleHeaderW = cols.showAlbum ? MAX(40.0, cols.albumX - 52.0 - 10.0) : MAX(40.0, cols.rightEdge - 60.0);
    NSString *titleLabel = (_sortColumn == SPTrackSortTitle) ? (_sortAscending ? @"Title ▴" : @"Title ▾") : @"Title";
    [titleLabel drawInRect:NSMakeRect(52.0, y, titleHeaderW, 14.0) withAttributes:leftAttrs];

    if (cols.showAlbum) {
        NSString *albLabel = (_sortColumn == SPTrackSortAlbum) ? (_sortAscending ? @"Album ▴" : @"Album ▾") : @"Album";
        [albLabel drawInRect:NSMakeRect(cols.albumX, y, MAX(40.0, cols.rightEdge - cols.albumX), 14.0) withAttributes:leftAttrs];
    }

    if (cols.showAdded) {
        NSString *addedLabel = (_sortColumn == SPTrackSortAdded) ? (_sortAscending ? @"Date added ▴" : @"Date added ▾") : @"Date added";
        [addedLabel drawInRect:NSMakeRect(cols.addedX, y, kAddedColumnWidth, 14.0) withAttributes:leftAttrs];
    }

    NSString *durLabel = (_sortColumn == SPTrackSortDuration) ? (_sortAscending ? @"Duration ▴" : @"Duration ▾") : @"Duration";
    [durLabel drawInRect:NSMakeRect(cols.durationRight - 58.0, y, 56.0, 14.0) withAttributes:rightAttrs];

    CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextFillRect(ctx, CGRectMake(16.0, h - 1.0, MAX(0, w - 32.0), 1.0));
}

@end

#pragma mark - SPTrackListView

@implementation SPTrackListView {
    NSArray<SPTrack *> *_sourceTracks;
    NSArray<SPTrack *> *_tracks;
    NSArray<NSNumber *> *_displayToSourceIndex;
    /// Populated ONLY for trackIDs that appear more than once (e.g. duplicate tracks in a playlist).
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *_extraKeysByTrackID;
    NSString *_lastPlayingTrackID;
    BOOL _lastAudioPlaying;
    SPTrackTableHeaderView *_headerView;
    SPTrackSortColumn _sortColumn;
    BOOL _sortAscending;
    NSUInteger _lastSingleClickActivatedIndex;
}

- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _store = store;
    _navigator = navigator;
    _sourceTracks = @[];
    _tracks = @[];
    _displayToSourceIndex = @[];
    _showArtwork = YES;
    _showAlbumColumn = YES;
    _showColumnHeader = NO;
    _sortable = NO;
    _lastSingleClickActivatedIndex = NSNotFound;
    self.bottomInset = SPThemeMetrics()->nowPlayingContentClearance;
    return self;
}

- (NSArray<SPTrack *> *)tracks { return _tracks; }
- (NSView *)tableHeaderView { return _headerView; }

- (NSUInteger)sourceIndexForDisplayIndex:(NSUInteger)displayIndex {
    if (displayIndex < _displayToSourceIndex.count) {
        return _displayToSourceIndex[displayIndex].unsignedIntegerValue;
    }
    return displayIndex;
}

- (void)setShowColumnHeader:(BOOL)showColumnHeader {
    if (_showColumnHeader == showColumnHeader) return;
    _showColumnHeader = showColumnHeader;
    if (showColumnHeader && !_headerView) {
        _headerView = [[SPTrackTableHeaderView alloc] initWithFrame:NSZeroRect];
        _headerView.showArtwork = _showArtwork;
        _headerView.showAlbumColumn = _showAlbumColumn;
        _headerView.showAddedColumn = _addedAtByTrackID != nil;
        _headerView.sortable = _sortable;
        __weak typeof(self) weakSelf = self;
        _headerView.onSortColumn = ^(SPTrackSortColumn col) {
            [weakSelf toggleSortColumn:col];
        };
        [self addSubview:_headerView];
    } else if (!showColumnHeader && _headerView) {
        [_headerView removeFromSuperview];
        _headerView = nil;
    }
    self.needsLayout = YES;
}

- (void)setShowArtwork:(BOOL)showArtwork {
    _showArtwork = showArtwork;
    _headerView.showArtwork = showArtwork;
    _headerView.needsDisplay = YES;
}

- (void)setShowAlbumColumn:(BOOL)showAlbumColumn {
    _showAlbumColumn = showAlbumColumn;
    _headerView.showAlbumColumn = showAlbumColumn;
    _headerView.needsDisplay = YES;
}

- (void)setAddedAtByTrackID:(NSDictionary<NSString *, NSNumber *> *)addedAtByTrackID {
    _addedAtByTrackID = [addedAtByTrackID copy];
    _headerView.showAddedColumn = _addedAtByTrackID != nil;
    _headerView.needsDisplay = YES;
    [self refreshKeys:[NSSet setWithArray:self.keys]];
}

static NSString *AddedText(NSNumber *seconds) {
    if (seconds.doubleValue <= 0.0) return @"";
    static NSDateFormatter *formatter;
    if (!formatter) {
        formatter = [NSDateFormatter new];
        [formatter setLocalizedDateFormatFromTemplate:@"dMMMy"];
    }
    return [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:seconds.doubleValue]];
}

- (void)setSortable:(BOOL)sortable {
    _sortable = sortable;
    _headerView.sortable = sortable;
    _headerView.needsDisplay = YES;
}

- (void)layout {
    [super layout];
    if (_headerView) {
        CGFloat hdrH = 28.0;
        _headerView.frame = NSMakeRect(0.0, 0.0, self.bounds.size.width, hdrH);
        self.scrollView.frame = NSMakeRect(0.0, hdrH, self.bounds.size.width, MAX(0.0, self.bounds.size.height - hdrH));
    }
}

- (void)toggleSortColumn:(SPTrackSortColumn)col {
    if (!_sortable) return;
    if (_sortColumn == col) {
        _sortAscending = !_sortAscending;
    } else {
        _sortColumn = col;
        _sortAscending = YES;
    }
    _headerView.sortColumn = _sortColumn;
    _headerView.sortAscending = _sortAscending;
    _headerView.needsDisplay = YES;
    [self applySortedTracks];
}

- (void)setTracks:(NSArray<SPTrack *> *)tracks {
    _sourceTracks = [tracks copy] ?: @[];
    [self applySortedTracks];
}

- (void)applySortedTracks {
    _lastSingleClickActivatedIndex = NSNotFound;
    NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithCapacity:_sourceTracks.count];
    for (NSUInteger i = 0; i < _sourceTracks.count; i++) [order addObject:@(i)];

    if (_sortable && _sortColumn != SPTrackSortNone && _sourceTracks.count > 1) {
        if (_sortColumn == SPTrackSortNumber) {
            if (!_sortAscending) {
                order = [[order reverseObjectEnumerator].allObjects mutableCopy];
            }
        } else {
            SPTrackSortColumn col = _sortColumn;
            BOOL asc = _sortAscending;
            NSArray<SPTrack *> *src = _sourceTracks;
            [order sortUsingComparator:^NSComparisonResult(NSNumber *ia, NSNumber *ib) {
                SPTrack *a = src[ia.unsignedIntegerValue];
                SPTrack *b = src[ib.unsignedIntegerValue];
                NSComparisonResult r = NSOrderedSame;
                if (col == SPTrackSortTitle) {
                    r = [a.name localizedCaseInsensitiveCompare:b.name];
                } else if (col == SPTrackSortAlbum) {
                    r = [(a.albumName ?: @"") localizedCaseInsensitiveCompare:(b.albumName ?: @"")];
                } else if (col == SPTrackSortAdded) {
                    r = [(self->_addedAtByTrackID[a.trackID] ?: @0) compare:(self->_addedAtByTrackID[b.trackID] ?: @0)];
                } else if (col == SPTrackSortDuration) {
                    r = (a.durationMs < b.durationMs) ? NSOrderedAscending : (a.durationMs > b.durationMs ? NSOrderedDescending : NSOrderedSame);
                }
                if (r == NSOrderedSame) {
                    return [ia compare:ib];
                }
                return asc ? r : -r;
            }];
        }
    }

    NSMutableArray<SPTrack *> *display = [NSMutableArray arrayWithCapacity:order.count];
    for (NSNumber *n in order) [display addObject:_sourceTracks[n.unsignedIntegerValue]];
    _displayToSourceIndex = [order copy];
    _tracks = [display copy];
    _extraKeysByTrackID = nil;
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:_tracks.count];
    NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:_tracks.count];
    for (NSUInteger i = 0; i < _tracks.count; i++) {
        NSString *tid = _tracks[i].trackID;
        BOOL dup = [seen containsObject:tid];
        NSString *k = dup ? [NSString stringWithFormat:@"%@#%lu", tid, (unsigned long)i] : tid;
        if (dup) {
            if (tid.length) {
                if (!_extraKeysByTrackID) _extraKeysByTrackID = [NSMutableDictionary new];
                NSMutableArray<NSString *> *arr = _extraKeysByTrackID[tid];
                if (!arr) {
                    arr = [NSMutableArray arrayWithCapacity:2];
                    _extraKeysByTrackID[tid] = arr;
                }
                [arr addObject:k];
            }
        } else {
            [seen addObject:tid];
        }
        [keys addObject:k];
    }
    _lastPlayingTrackID = _store.playbackState.currentTrackID;
    _lastAudioPlaying = _store.playbackState.isPlaying;
    [self showKeys:keys];
}

- (void)refreshTrackIDs:(NSSet<NSString *> *)trackIDs {
    if (!trackIDs.count) return;
    if (!_extraKeysByTrackID.count) {
        [self refreshKeys:trackIDs];
        return;
    }
    NSMutableSet<NSString *> *expanded = [NSMutableSet setWithCapacity:trackIDs.count];
    for (NSString *tid in trackIDs) {
        [expanded addObject:tid];
        NSArray<NSString *> *extras = _extraKeysByTrackID[tid];
        if (extras.count) [expanded addObjectsFromArray:extras];
    }
    [self refreshKeys:expanded];
}

- (SPListRowView *)makeRow {
    SPTrackRowView *row = [[SPTrackRowView alloc] initWithFrame:NSZeroRect];
    __weak typeof(self) weakSelf = self;
    row.onToggleFavorite = ^(SPTrack *track) {
        SPTrackListView *s = weakSelf;
        if (!s || !track.trackID.length) return;
        if (![s->_store trackWithID:track.trackID]) {
            [s->_store upsertTracks:@[ track ]];
        }
        [s.navigator toggleFavoriteTrackID:track.trackID];
    };
    row.onMoreClick = ^(SPTrack *track, NSView *anchor) {
        SPTrackListView *s = weakSelf;
        if (!s) return;
        NSUInteger idx = [s->_tracks indexOfObjectIdenticalTo:track];
        if (idx == NSNotFound) idx = [s indexOfKey:track.trackID];
        if (idx != NSNotFound) {
            NSMenu *menu = [s contextMenuForIndex:idx];
            if (menu) {
                [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0.0, anchor.bounds.size.height + 2.0) inView:anchor];
            }
        }
    };
    return row;
}

- (CGFloat)heightOfIndex:(NSUInteger)index width:(CGFloat)width {
    (void)index;
    (void)width;
    return SPThemeMetrics()->trackRowHeight;
}

- (void)showIndex:(NSUInteger)index inRow:(SPTrackRowView *)row {
    if (index >= _tracks.count) return;
    SPTrack *t = _tracks[index];
    SPPlaybackState *pb = _store.playbackState;
    row.track = t;
    row.displayNumber = index + 1;
    row.showArtwork = _showArtwork;
    row.showAlbumColumn = _showAlbumColumn;
    row.isFavorited = [_store isFavoriteTrackID:t.trackID];
    row.isPlayingTrack = (pb.currentTrackID.length > 0 && [pb.currentTrackID isEqualToString:t.trackID]);
    row.isAudioPlaying = pb.isPlaying;
    row.isDimmed = NO;
    row.badgeTag = nil;
    row.alternateBackground = _showColumnHeader && index % 2 == 1;
    row.addedText = _addedAtByTrackID ? AddedText(_addedAtByTrackID[t.trackID]) : nil;
}

- (void)applyStoreChange:(SPChange *)change {
    if (change.favorites.count > 0) {
        [self refreshTrackIDs:change.favorites];
    }
    if (change.tracks.count > 0) {
        [self refreshTrackIDs:change.tracks];
    }
    if (change.playback) {
        [self syncPlaybackState];
    }
}

- (void)syncPlaybackState {
    SPPlaybackState *pb = _store.playbackState;
    NSString *curID = pb.currentTrackID;
    BOOL playing = pb.isPlaying;
    NSMutableSet<NSString *> *dirty = [NSMutableSet new];
    if (_lastPlayingTrackID.length && ![_lastPlayingTrackID isEqualToString:curID ?: @""]) {
        [dirty addObject:_lastPlayingTrackID];
    }
    if (curID.length && (![curID isEqualToString:_lastPlayingTrackID ?: @""] || playing != _lastAudioPlaying)) {
        [dirty addObject:curID];
    }
    _lastPlayingTrackID = [curID copy];
    _lastAudioPlaying = playing;
    if (dirty.count > 0) {
        [self refreshTrackIDs:dirty];
    }
}

- (NSArray<NSString *> *)fallbackURIsAfterIndex:(NSUInteger)index {
    NSMutableArray<NSString *> *uris = [NSMutableArray new];
    NSUInteger limit = MIN(_tracks.count, index + 25);
    for (NSUInteger i = index + 1; i < limit; i++) {
        if (_tracks[i].uri.length) [uris addObject:_tracks[i].uri];
    }
    return uris;
}

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    NSPoint docPt = [self.documentView convertPoint:event.locationInWindow fromView:nil];
    NSUInteger idx = [self indexAtY:docPt.y];
    if (idx == NSNotFound) return;
    self.selectedIndex = idx;

    // Exclude the trailing Heart and More action button strip so clicking them never plays the track.
    CGFloat rowW = self.documentView.bounds.size.width;
    if (rowW > 80.0 && docPt.x >= rowW - 70.0) return;

    if (event.clickCount <= 1) {
        _lastSingleClickActivatedIndex = idx;
        [self didActivateIndex:idx];
    } else if (_lastSingleClickActivatedIndex != idx) {
        [self didActivateIndex:idx];
    }
}

- (void)keyDown:(NSEvent *)event {
    _lastSingleClickActivatedIndex = NSNotFound;
    [super keyDown:event];
}

- (void)didActivateIndex:(NSUInteger)index {
    if (index >= _tracks.count) return;
    SPTrack *track = _tracks[index];
    if (!track.playable) return;
    if (_onActivateTrack) _onActivateTrack(track, index);
    NSArray<NSString *> *fallback = [self fallbackURIsAfterIndex:index];
    if (_playWithSongRadio || !_contextURI.length) {
        [_navigator playTrackWithRadio:track fallbackURIs:fallback];
    } else {
        NSInteger ctxIdx = -1;
        if (_contextIndexResolver) {
            ctxIdx = _contextIndexResolver(track, index);
        }
        if (ctxIdx < 0) {
            ctxIdx = (NSInteger)[self sourceIndexForDisplayIndex:index];
        }
        [_navigator playTrack:track inContextURI:_contextURI trackIndex:ctxIdx fallbackURIs:fallback];
    }
}

- (NSMenu *)contextMenuForIndex:(NSUInteger)index {
    if (index >= _tracks.count) return nil;
    SPTrack *track = _tracks[index];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];

    NSMenuItem *play = [[NSMenuItem alloc] initWithTitle:@"Play" action:@selector(ctxPlay:) keyEquivalent:@""];
    play.target = self;
    play.representedObject = @(index);
    play.image = SPSFSymbolImage(@"play.fill", 12.0, NSFontWeightRegular, nil);
    [menu addItem:play];

    NSMenuItem *queue = [[NSMenuItem alloc] initWithTitle:@"Play Next" action:@selector(ctxQueue:) keyEquivalent:@""];
    queue.target = self;
    queue.representedObject = track;
    queue.image = SPSFSymbolImage(@"text.line.first.and.arrowtriangle.forward", 12.0, NSFontWeightRegular, nil);
    [menu addItem:queue];

    NSMenuItem *radio = [[NSMenuItem alloc] initWithTitle:@"Start Song Radio" action:@selector(ctxRadio:) keyEquivalent:@""];
    radio.target = self;
    radio.representedObject = @(index);
    radio.image = SPSFSymbolImage(@"dot.radiowaves.left.and.right", 12.0, NSFontWeightRegular, nil);
    [menu addItem:radio];

    [menu addItem:[NSMenuItem separatorItem]];

    BOOL fav = [_store isFavoriteTrackID:track.trackID];
    NSMenuItem *like = [[NSMenuItem alloc] initWithTitle:fav ? @"Remove from Liked Songs" : @"Add to Liked Songs"
                                                  action:@selector(ctxFavorite:)
                                           keyEquivalent:@""];
    like.target = self;
    like.representedObject = track;
    like.image = SPSFSymbolImage(fav ? @"heart.slash" : @"heart", 12.0, NSFontWeightRegular, nil);
    [menu addItem:like];

    NSMenuItem *addPl = SPBuildAddToPlaylistSubmenuItem(_store, track, _navigator);
    if (addPl) [menu addItem:addPl];

    if (track.albumID.length || track.artistID.length) {
        [menu addItem:[NSMenuItem separatorItem]];
    }
    if (track.artistID.length) {
        NSMenuItem *art = [[NSMenuItem alloc] initWithTitle:@"Go to Artist" action:@selector(ctxArtist:) keyEquivalent:@""];
        art.target = self;
        art.representedObject = track;
        art.image = SPSFSymbolImage(@"mic.fill", 12.0, NSFontWeightRegular, nil);
        [menu addItem:art];
    }
    if (track.albumID.length) {
        NSMenuItem *alb = [[NSMenuItem alloc] initWithTitle:@"Go to Album" action:@selector(ctxAlbum:) keyEquivalent:@""];
        alb.target = self;
        alb.representedObject = track;
        alb.image = SPSFSymbolImage(@"opticaldisc", 12.0, NSFontWeightRegular, nil);
        [menu addItem:alb];
    }

    if (_extraMenuItemsProvider) {
        NSArray<NSMenuItem *> *extras = _extraMenuItemsProvider(track, index);
        if (extras.count > 0) {
            [menu addItem:[NSMenuItem separatorItem]];
            for (NSMenuItem *item in extras) [menu addItem:item];
        }
    }

    if (track.trackID.length) {
        [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *copyLink = [[NSMenuItem alloc] initWithTitle:@"Copy Link" action:@selector(ctxCopyLink:) keyEquivalent:@""];
        copyLink.target = self;
        copyLink.representedObject = track;
        copyLink.image = SPSFSymbolImage(@"link", 12.0, NSFontWeightRegular, nil);
        [menu addItem:copyLink];
    }
    return menu;
}

- (void)ctxPlay:(NSMenuItem *)sender {
    [self didActivateIndex:[sender.representedObject unsignedIntegerValue]];
}

- (void)ctxRadio:(NSMenuItem *)sender {
    NSUInteger idx = [sender.representedObject unsignedIntegerValue];
    if (idx < _tracks.count) {
        [_navigator playTrackWithRadio:_tracks[idx] fallbackURIs:[self fallbackURIsAfterIndex:idx]];
    }
}

- (void)ctxQueue:(NSMenuItem *)sender {
    [_navigator addTrackToQueue:(SPTrack *)sender.representedObject];
}

- (void)ctxFavorite:(NSMenuItem *)sender {
    SPTrack *t = (SPTrack *)sender.representedObject;
    if (!t.trackID.length) return;
    if (![_store trackWithID:t.trackID]) {
        [_store upsertTracks:@[ t ]];
    }
    [_navigator toggleFavoriteTrackID:t.trackID];
}

- (void)ctxAlbum:(NSMenuItem *)sender {
    SPTrack *t = (SPTrack *)sender.representedObject;
    if (t.albumID.length) [_navigator openAlbumWithID:t.albumID];
}

- (void)ctxArtist:(NSMenuItem *)sender {
    SPTrack *t = (SPTrack *)sender.representedObject;
    if (t.artistID.length) [_navigator openArtistWithID:t.artistID];
}

- (void)ctxCopyLink:(NSMenuItem *)sender {
    SPTrack *t = (SPTrack *)sender.representedObject;
    if (!t.trackID.length) return;
    NSString *url = [NSString stringWithFormat:@"https://open.spotify.com/track/%@", t.trackID];
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    [pb setString:url forType:NSPasteboardTypeString];
}

@end
