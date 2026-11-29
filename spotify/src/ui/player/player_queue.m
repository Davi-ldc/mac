// Full-page Queue screen (SPQueuePageView) with single-click playback, full context menu,
// accurate visible counts, and clean readable queue section tags.
#import "ui/player/player_internal.h"
#import "render/icons.h"
#import "render/images.h"
#import "theme/theme.h"
#import "ui/kit/controls.h"
#import "ui/kit/list.h"

@interface SPQueuePageEntry : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) SPQueueTrack *queueTrack;
@property (nonatomic, strong, nullable) SPTrack *track;
@property (nonatomic) BOOL isPast;
@property (nonatomic) BOOL isCurrent;
@property (nonatomic) NSInteger nextQueueIndex; // >= 0 for upcoming tracks
@end

@implementation SPQueuePageEntry
@end

@interface SPQueuePageListView : SPListView
@property (nonatomic, weak) SPStore *store;
@property (nonatomic, weak, nullable) id<SPNavigator> navigator;
@property (nonatomic, copy) NSArray<SPQueuePageEntry *> *entries;
@end

@implementation SPQueuePageListView {
    NSUInteger _lastSingleClickActivatedIndex;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _lastSingleClickActivatedIndex = NSNotFound;
    return self;
}

- (void)setEntries:(NSArray<SPQueuePageEntry *> *)entries {
    _lastSingleClickActivatedIndex = NSNotFound;
    _entries = [entries copy] ?: @[];
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:_entries.count];
    for (SPQueuePageEntry *e in _entries) [keys addObject:e.key];
    [self showKeys:keys];
}

- (SPListRowView *)makeRow {
    SPTrackRowView *row = [[SPTrackRowView alloc] initWithFrame:NSZeroRect];
    __weak typeof(self) weakSelf = self;
    row.onToggleFavorite = ^(SPTrack *track) {
        SPQueuePageListView *s = weakSelf;
        if (!s || !track.trackID.length) return;
        if (![s->_store trackWithID:track.trackID]) {
            [s->_store upsertTracks:@[ track ]];
        }
        [s.navigator toggleFavoriteTrackID:track.trackID];
    };
    row.onMoreClick = ^(SPTrack *track, NSView *anchor) {
        SPQueuePageListView *s = weakSelf;
        if (!s || !track) return;
        NSUInteger idx = NSNotFound;
        for (NSUInteger i = 0; i < s->_entries.count; i++) {
            if (s->_entries[i].track == track) { idx = i; break; }
        }
        if (idx == NSNotFound) {
            for (NSUInteger i = 0; i < s->_entries.count; i++) {
                if ([s->_entries[i].track.trackID isEqualToString:track.trackID]) { idx = i; break; }
            }
        }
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
    (void)index; (void)width;
    return SPThemeMetrics()->trackRowHeight;
}

- (void)showIndex:(NSUInteger)index inRow:(SPTrackRowView *)row {
    if (index >= _entries.count) return;
    SPQueuePageEntry *e = _entries[index];
    SPPlaybackState *pb = _store.playbackState;
    row.track = e.track;
    row.displayNumber = index + 1;
    row.showArtwork = YES;
    row.showAlbumColumn = NO;
    row.isFavorited = e.track ? [_store isFavoriteTrackID:e.track.trackID] : NO;
    row.isPlayingTrack = e.isCurrent;
    row.isAudioPlaying = pb.isPlaying;
    row.isDimmed = e.isPast;

    if (e.isCurrent || e.isPast) {
        row.badgeTag = nil;
    } else {
        NSString *prov = e.queueTrack.provider.lowercaseString ?: @"";
        if ([prov isEqualToString:@"queue"]) row.badgeTag = @"Next in Queue";
        else if ([prov isEqualToString:@"context"]) row.badgeTag = @"Next Up";
        else if ([prov containsString:@"autoplay"]) row.badgeTag = @"Autoplay";
        else row.badgeTag = nil;
    }
}

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    NSPoint docPt = [self.documentView convertPoint:event.locationInWindow fromView:nil];
    NSUInteger idx = [self indexAtY:docPt.y];
    if (idx == NSNotFound) return;
    self.selectedIndex = idx;

    // Exclude trailing Heart and More action buttons.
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
    if (index >= _entries.count) return;
    SPQueuePageEntry *e = _entries[index];
    if (e.nextQueueIndex >= 0) {
        [_navigator skipToQueueIndex:e.nextQueueIndex];
    } else if (e.track && e.track.playable && !e.isCurrent) {
        [_navigator playTrackWithRadio:e.track fallbackURIs:nil];
    }
}

- (NSMenu *)contextMenuForIndex:(NSUInteger)index {
    if (index >= _entries.count) return nil;
    SPQueuePageEntry *e = _entries[index];
    SPTrack *track = e.track;
    if (!track) return nil;

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];

    NSMenuItem *playNow = [[NSMenuItem alloc] initWithTitle:@"Play Now" action:@selector(ctxPlayNow:) keyEquivalent:@""];
    playNow.target = self;
    playNow.representedObject = @(index);
    playNow.image = SPSFSymbolImage(@"play.fill", 12.0, NSFontWeightRegular, nil);
    [menu addItem:playNow];

    NSMenuItem *addQueue = [[NSMenuItem alloc] initWithTitle:@"Add to Queue" action:@selector(ctxAddToQueue:) keyEquivalent:@""];
    addQueue.target = self;
    addQueue.representedObject = track;
    addQueue.image = SPSFSymbolImage(@"text.line.first.and.arrowtriangle.forward", 12.0, NSFontWeightRegular, nil);
    [menu addItem:addQueue];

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

    if (track.artistID.length || track.albumID.length) {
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

- (void)ctxPlayNow:(NSMenuItem *)sender {
    NSUInteger idx = [sender.representedObject unsignedIntegerValue];
    if (idx >= _entries.count) return;
    SPQueuePageEntry *e = _entries[idx];
    if (e.nextQueueIndex >= 0) {
        [_navigator skipToQueueIndex:e.nextQueueIndex];
    } else if (e.track && e.track.playable) {
        [_navigator playTrackWithRadio:e.track fallbackURIs:nil];
    }
}

- (void)ctxAddToQueue:(NSMenuItem *)sender {
    SPTrack *t = (SPTrack *)sender.representedObject;
    if (t) [_navigator addTrackToQueue:t];
}

- (void)ctxFavorite:(NSMenuItem *)sender {
    SPTrack *t = (SPTrack *)sender.representedObject;
    if (!t.trackID.length) return;
    if (![_store trackWithID:t.trackID]) [_store upsertTracks:@[ t ]];
    [_navigator toggleFavoriteTrackID:t.trackID];
}

- (void)ctxArtist:(NSMenuItem *)sender {
    SPTrack *t = (SPTrack *)sender.representedObject;
    if (t.artistID.length) [_navigator openArtistWithID:t.artistID];
}

- (void)ctxAlbum:(NSMenuItem *)sender {
    SPTrack *t = (SPTrack *)sender.representedObject;
    if (t.albumID.length) [_navigator openAlbumWithID:t.albumID];
}

- (void)ctxCopyLink:(NSMenuItem *)sender {
    SPTrack *t = (SPTrack *)sender.representedObject;
    if (!t.trackID.length) return;
    NSString *url = [NSString stringWithFormat:@"https://open.spotify.com/track/%@", t.trackID];
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:url forType:NSPasteboardTypeString];
}

@end

@implementation SPQueuePageView {
    SPStore *_store;
    SPQueuePageListView *_list;
    NSUInteger _currentRowIndex;
    NSUInteger _totalCount;
    NSUInteger _upcomingCount;
}

- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _store = store;
    _navigator = navigator;
    _currentRowIndex = NSNotFound;

    _list = [[SPQueuePageListView alloc] initWithFrame:NSZeroRect];
    _list.store = store;
    _list.navigator = navigator;
    _list.topInset = 2.0;
    _list.bottomInset = SPThemeMetrics()->nowPlayingContentClearance;
    [self addSubview:_list];

    [_store addObserver:self];
    [self reloadQueue];
    return self;
}

- (void)dealloc { [_store removeObserver:self]; }
- (BOOL)isFlipped { return YES; }
- (NSUInteger)totalRowCount { return _totalCount; }
- (NSUInteger)upcomingRowCount { return _upcomingCount; }
- (NSView *)queueListView { return _list; }

- (void)scrollToCurrentTrack {
    if (_currentRowIndex != NSNotFound) {
        [_list revealIndex:_currentRowIndex];
    }
}

- (void)reloadQueue {
    SPPlaybackState *pb = _store.playbackState;
    NSMutableArray<SPQueuePageEntry *> *rows = [NSMutableArray new];
    _currentRowIndex = NSNotFound;
    _upcomingCount = 0;

    for (NSUInteger i = 0; i < pb.prevTracks.count; i++) {
        SPQueueTrack *qt = pb.prevTracks[i];
        if (qt.isHidden || qt.isDelimiter) continue;
        SPTrack *t = qt.trackID.length ? [_store trackWithID:qt.trackID] : nil;
        if (!t) continue;
        SPQueuePageEntry *e = [SPQueuePageEntry new];
        e.key = [NSString stringWithFormat:@"p:%lu:%@", (unsigned long)i, qt.uid ?: qt.uri];
        e.queueTrack = qt;
        e.track = t;
        e.isPast = YES;
        e.nextQueueIndex = -1;
        [rows addObject:e];
    }

    if (pb.currentTrackID.length) {
        SPTrack *cur = [_store trackWithID:pb.currentTrackID];
        if (cur) {
            SPQueuePageEntry *e = [SPQueuePageEntry new];
            e.key = [NSString stringWithFormat:@"cur:%@", pb.currentTrackURI ?: cur.trackID];
            e.queueTrack = [[SPQueueTrack alloc] initWithURI:pb.currentTrackURI ?: cur.uri uid:@"current" provider:@"context" isHidden:NO];
            e.track = cur;
            e.isCurrent = YES;
            e.nextQueueIndex = -1;
            _currentRowIndex = rows.count;
            [rows addObject:e];
        }
    }

    NSInteger nextIdx = 0;
    for (NSUInteger i = 0; i < pb.nextTracks.count; i++) {
        SPQueueTrack *qt = pb.nextTracks[i];
        if (qt.isHidden || qt.isDelimiter) continue;
        SPTrack *t = qt.trackID.length ? [_store trackWithID:qt.trackID] : nil;
        if (t) {
            SPQueuePageEntry *e = [SPQueuePageEntry new];
            e.key = [NSString stringWithFormat:@"n:%lu:%@", (unsigned long)i, qt.uid ?: qt.uri];
            e.queueTrack = qt;
            e.track = t;
            e.nextQueueIndex = nextIdx;
            [rows addObject:e];
            _upcomingCount++;
        }
        nextIdx++;
    }

    _totalCount = rows.count;
    _list.entries = rows;
    _list.hidden = (rows.count == 0);
    self.needsDisplay = YES;
}

- (void)layout {
    [super layout];
    CGFloat headerH = 96.0;
    _list.frame = NSMakeRect(0.0, headerH, self.bounds.size.width, MAX(0.0, self.bounds.size.height - headerH));
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    CGFloat padX = SPThemeMetrics()->pageInset;
    CGFloat w = self.bounds.size.width;

    [@"Queue" drawInRect:NSMakeRect(padX, 10.0, w - padX * 2.0, 36.0)
          withAttributes:SPSemanticTextAttributes(typo->display, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];

    if (_totalCount > 0) {
        NSString *songsPart = (_totalCount == 1) ? @"1 song" : [NSString stringWithFormat:@"%lu songs", (unsigned long)_totalCount];
        NSString *meta = [NSString stringWithFormat:@"%@ · %lu up next", songsPart, (unsigned long)_upcomingCount];
        [meta drawInRect:NSMakeRect(padX, 48.0, w - padX * 2.0, 18.0)
          withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    }

    SPDevice *active = nil;
    for (SPDevice *d in _store.devices) { if (d.isActive) { active = d; break; } }
    if (active) {
        NSString *ctxName = _store.playbackState.contextName;
        NSString *line = ctxName.length
            ? [NSString stringWithFormat:@"Playing from %@ on %@", ctxName, active.name]
            : [NSString stringWithFormat:@"Playing on %@", active.name];
        SPDrawSFSymbol(SPDeviceSymbolForType(active.deviceType), CGRectMake(padX, 68.0, 15.0, 15.0),
                       12.5, NSFontWeightRegular, SPSecondaryLabelColor());
        [line drawInRect:NSMakeRect(padX + 20.0, 68.0, w - padX * 2.0 - 20.0, 18.0)
          withAttributes:SPSemanticTextAttributes(typo->callout, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    }

    CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextFillRect(ctx, CGRectMake(0.0, 95.0, w, 1.0));

    if (_totalCount == 0) {
        CGFloat cy = MAX(180.0, floor(self.bounds.size.height * 0.45));
        SPDrawSFSymbol(@"list.bullet", CGRectMake(floor(w * 0.5) - 22.0, cy - 50.0, 44.0, 44.0),
                       34.0, NSFontWeightRegular, SPSecondaryLabelColor());
        [@"Queue is Empty" drawInRect:NSMakeRect(24.0, cy, w - 48.0, 22.0)
                       withAttributes:SPSemanticTextAttributes(typo->title2, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentCenter)];
        [@"Play a song, album, or playlist to fill your queue."
            drawInRect:NSMakeRect(24.0, cy + 26.0, w - 48.0, 20.0)
        withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByWordWrapping, NSTextAlignmentCenter)];
    }
}

- (void)storeChanged:(SPChange *)change {
    if (change.playback || change.tracks.count > 0 || change.devices || change.favorites.count > 0) {
        [self reloadQueue];
    }
}

@end
