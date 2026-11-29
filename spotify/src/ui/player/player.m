// Floating Liquid Glass Now Playing capsule (SPPlayerBarView), laid out as Spotifly's NowPlayingBarView:
// transport | artwork, title and artist with the time beside them and the seek slider under | track and output controls.
#import "ui/player/player.h"
#import "render/icons.h"
#import "render/images.h"
#import "theme/theme.h"
#import "ui/kit/controls.h"

#import <math.h>

// Spotifly's headline, subheadline and caption.
static SPTextStyle BarTitleStyle(void)  { return (SPTextStyle){13.0, NSFontWeightSemibold, 16.0, -0.1, NO}; }
static SPTextStyle BarArtistStyle(void) { return (SPTextStyle){11.0, NSFontWeightRegular,  14.0,  0.0, NO}; }
static SPTextStyle BarTimeStyle(void)   { return (SPTextStyle){10.0, NSFontWeightRegular,  13.0,  0.0, YES}; }

static NSString *BarTimeText(int64_t positionMs, int64_t durationMs, BOOL remaining) {
    NSString *end = remaining ? [@"-" stringByAppendingString:SPFormatDurationMs(MAX(0, durationMs - positionMs))]
                              : SPFormatDurationMs(durationMs);
    return [NSString stringWithFormat:@"%@ / %@", SPFormatDurationMs(positionMs), end];
}

#pragma mark - SPPlayerBarContentView

/// What the capsule draws itself: artwork, title, artist (or an error in their place) and the time.
@interface SPPlayerBarContentView : NSView
@property (nonatomic, strong, nullable) SPTrack *track;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic) int64_t displayedPositionMs;
@property (nonatomic) int64_t displayedDurationMs;
@property (nonatomic) BOOL showRemaining;
@property (nonatomic) NSRect artRect;
@property (nonatomic) NSRect titleRect;
@property (nonatomic) NSRect artistRect;
/// Empty when the capsule has no room for the time.
@property (nonatomic) NSRect timeRect;
@property (nonatomic, copy, nullable) void (^onClickTitle)(void);
@property (nonatomic, copy, nullable) void (^onClickArtist)(void);
@property (nonatomic, copy, nullable) void (^onClickTime)(void);
@end

@implementation SPPlayerBarContentView {
    NSString *_lastArtURL;
}

- (BOOL)isFlipped { return YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) SPReleaseViewImages(self);
}

- (void)setTrack:(SPTrack *)track {
    NSString *url = track.artworkSmallURL.length ? track.artworkSmallURL : track.artworkURL;
    if (![_lastArtURL isEqualToString:url ?: @""]) {
        [self.imageHolder removeAllImages];
        _lastArtURL = [url copy];
    }
    _track = track;
    self.needsDisplay = YES;
}

- (void)mouseDown:(NSEvent *)event {
    if ([self.window.firstResponder isKindOfClass:NSText.class]) {
        [self.window makeFirstResponder:nil];
    }
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(pt, _timeRect) && _onClickTime) {
        _onClickTime();
        return;
    }
    if (NSPointInRect(pt, _titleRect) && _onClickTitle) {
        _onClickTitle();
        return;
    }
    if (NSPointInRect(pt, _artistRect) && _onClickArtist) {
        _onClickArtist();
        return;
    }
    [super mouseDown:event];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    if (!NSIsEmptyRect(_artRect)) {
        CGImageRef img = NULL;
        if (_lastArtURL.length) {
            NSURL *u = [NSURL URLWithString:_lastArtURL];
            if (u) {
                CGFloat scale = self.window.backingScaleFactor ?: 2.0;
                img = [self.imageHolder imageWithURL:u pixels:ceil(_artRect.size.width * scale)];
            }
        }
        SPDrawArtworkSemantic(ctx, img, _artRect, 6.0, NO, @"music.note", 17.0, 0.0);
    }

    if (_titleRect.size.width <= 12.0) return;
    if (_errorMessage.length) {
        // Two caption lines in the title's and artist's place, as Spotifly shows a playback error.
        NSRect lines = NSUnionRect(_titleRect, _artistRect);
        SPDrawSFSymbol(@"exclamationmark.triangle.fill", CGRectMake(lines.origin.x, lines.origin.y + 1.0, 14.0, 14.0),
                       11.0, NSFontWeightMedium, NSColor.systemRedColor);
        lines.origin.x += 18.0;
        lines.size.width -= 18.0;
        [_errorMessage drawInRect:lines
                   withAttributes:SPSemanticTextAttributes(BarArtistStyle(), NSColor.systemRedColor, NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    } else if (_track) {
        [_track.name drawInRect:_titleRect
                 withAttributes:SPSemanticTextAttributes(BarTitleStyle(), SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
        if (_track.artistName.length) {
            [_track.artistName drawInRect:_artistRect
                           withAttributes:SPSemanticTextAttributes(BarArtistStyle(), SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
        }
    } else {
        [@"Nothing Playing" drawInRect:_titleRect
                        withAttributes:SPSemanticTextAttributes(BarTitleStyle(), SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    }

    if (!NSIsEmptyRect(_timeRect)) {
        [BarTimeText(_displayedPositionMs, _displayedDurationMs, _showRemaining)
                drawInRect:_timeRect
            withAttributes:SPSemanticTextAttributes(BarTimeStyle(), SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentRight)];
    }
}

@end

#pragma mark - SPPlayerBarView

@implementation SPPlayerBarView {
    SPStore *_store;
    NSView *_glass;
    SPPlayerBarContentView *_content;

    SPButton *_shuffleBtn;
    SPButton *_prevBtn;
    SPButton *_playPauseBtn;
    SPButton *_nextBtn;
    SPButton *_repeatBtn;
    SPSlider *_scrubSlider;
    SPHeartButton *_heartBtn;
    SPButton *_moreBtn;
    SPButton *_speakersBtn;
    SPButton *_muteBtn;
    SPSlider *_volumeSlider;
    SPButton *_inspectorBtn;

    NSTimer *_progressTimer;
    NSTimer *_errorClearTimer;
    BOOL _showRemaining;
    int64_t _displayedPositionMs;
    int64_t _displayedDurationMs;
}

- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _store = store;
    _navigator = navigator;
    _volumePercent = 80;

    _content = [[SPPlayerBarContentView alloc] initWithFrame:self.bounds];

    __weak typeof(self) weakSelf = self;
    _content.onClickTitle = ^{
        SPPlayerBarView *s = weakSelf;
        if (!s) return;
        SPTrack *t = s->_content.track;
        if (t.albumID.length) [s.navigator openAlbumWithID:t.albumID];
    };
    _content.onClickArtist = ^{
        SPPlayerBarView *s = weakSelf;
        if (!s) return;
        SPTrack *t = s->_content.track;
        if (t.artistID.length) [s.navigator openArtistWithID:t.artistID];
    };
    _content.onClickTime = ^{
        SPPlayerBarView *s = weakSelf;
        if (!s) return;
        s->_showRemaining = !s->_showRemaining;
        s->_content.showRemaining = s->_showRemaining;
        s.needsLayout = YES;
    };

    // Leading transport: Shuffle, Previous, Play/Pause, Next, Repeat.
    _shuffleBtn = [SPButton iconButton:SPIconShuffle size:13.0 frame:NSZeroRect];
    _shuffleBtn.toolTip = @"Shuffle";
    _shuffleBtn.onClick = ^{ [weakSelf.navigator toggleShuffle]; };
    [_content addSubview:_shuffleBtn];

    _prevBtn = [SPButton iconButton:SPIconPrevious size:14.0 frame:NSZeroRect];
    _prevBtn.primaryWhenIdle = YES;
    _prevBtn.toolTip = @"Previous Track";
    _prevBtn.onClick = ^{ [weakSelf.navigator skipPrevious]; };
    [_content addSubview:_prevBtn];

    _playPauseBtn = [SPButton iconButton:SPIconPlay size:22.0 frame:NSZeroRect];
    _playPauseBtn.primaryWhenIdle = YES;
    _playPauseBtn.pillShape = YES;
    _playPauseBtn.toolTip = @"Play / Pause";
    _playPauseBtn.onClick = ^{ [weakSelf.navigator togglePlayPause]; };
    [_content addSubview:_playPauseBtn];

    _nextBtn = [SPButton iconButton:SPIconNext size:14.0 frame:NSZeroRect];
    _nextBtn.primaryWhenIdle = YES;
    _nextBtn.toolTip = @"Next Track";
    _nextBtn.onClick = ^{ [weakSelf.navigator skipNext]; };
    [_content addSubview:_nextBtn];

    _repeatBtn = [SPButton iconButton:SPIconRepeat size:13.0 frame:NSZeroRect];
    _repeatBtn.toolTip = @"Repeat";
    _repeatBtn.onClick = ^{ [weakSelf.navigator cycleRepeatMode]; };
    [_content addSubview:_repeatBtn];

    // Seek slider under the title and artist
    _scrubSlider = [[SPSlider alloc] initWithFrame:NSZeroRect];
    _scrubSlider.controlSize = NSControlSizeMini;
    _scrubSlider.minValue = 0.0;
    _scrubSlider.maxValue = 1.0;
    _scrubSlider.accentFill = YES;
    _scrubSlider.alwaysShowKnob = YES;
    _scrubSlider.onChange = ^(double val) {
        SPPlayerBarView *s = weakSelf;
        if (!s) return;
        s->_displayedPositionMs = (int64_t)llround(val);
        s->_content.displayedPositionMs = s->_displayedPositionMs;
        s->_content.needsDisplay = YES;
    };
    _scrubSlider.onCommit = ^(double val) {
        SPPlayerBarView *s = weakSelf;
        if (!s) return;
        s->_displayedPositionMs = (int64_t)llround(val);
        s->_content.displayedPositionMs = s->_displayedPositionMs;
        s->_content.needsDisplay = YES;
        [s.navigator seekToMs:s->_displayedPositionMs];
    };
    [_content addSubview:_scrubSlider];

    // Trailing track controls: Like heart + More options
    _heartBtn = [[SPHeartButton alloc] initWithFrame:NSZeroRect];
    _heartBtn.primaryWhenUnfavorited = YES;
    _heartBtn.iconPointSize = 13.5;
    _heartBtn.toolTip = @"Save to Liked Songs";
    _heartBtn.onToggle = ^{
        SPPlayerBarView *s = weakSelf;
        if (!s) return;
        NSString *tid = s->_store.playbackState.currentTrackID;
        if (tid.length) [s.navigator toggleFavoriteTrackID:tid];
    };
    [_content addSubview:_heartBtn];

    _moreBtn = [SPButton iconButton:SPIconMore size:14.0 frame:NSZeroRect];
    _moreBtn.toolTip = @"More Options";
    _moreBtn.onClick = ^{ [weakSelf showCurrentTrackMenu]; };
    [_content addSubview:_moreBtn];

    // Trailing output controls: Connect/Devices, Mute, Volume slider, Now Playing inspector toggle
    _inspectorBtn = [SPButton iconButton:SPIconInspector size:14.0 frame:NSZeroRect];
    _inspectorBtn.toolTip = @"Now Playing";
    _inspectorBtn.onClick = ^{
        SPPlayerBarView *s = weakSelf;
        if (s.miniPlayer) [s.navigator toggleMiniPlayer];
        else [s.navigator toggleInspector];
    };
    [_content addSubview:_inspectorBtn];

    _speakersBtn = [SPButton iconButton:SPIconDevicesOutline size:14.0 frame:NSZeroRect];
    _speakersBtn.toolTip = @"Connect to a device";
    _speakersBtn.onClick = ^{ [weakSelf.navigator openSpeakers]; };
    [_content addSubview:_speakersBtn];

    _muteBtn = [SPButton iconButton:SPIconSpeakerMed size:12.0 frame:NSZeroRect];
    _muteBtn.toolTip = @"Mute";
    _muteBtn.onClick = ^{ [weakSelf.navigator toggleMute]; };
    [_content addSubview:_muteBtn];

    _volumeSlider = [[SPSlider alloc] initWithFrame:NSZeroRect];
    _volumeSlider.controlSize = NSControlSizeSmall;
    _volumeSlider.minValue = 0.0;
    _volumeSlider.maxValue = 100.0;
    _volumeSlider.doubleValue = (double)_volumePercent;
    _volumeSlider.accentFill = YES;
    _volumeSlider.alwaysShowKnob = YES;
    _volumeSlider.onChange = ^(double val) {
        SPPlayerBarView *s = weakSelf;
        if (!s) return;
        NSInteger pct = MIN(100, MAX(0, (NSInteger)llround(val)));
        s->_volumePercent = pct;
        s->_muted = (pct == 0);
        [s syncVolumeIcon];
        [s.navigator previewVolumePercent:pct];
    };
    _volumeSlider.onCommit = ^(double val) {
        SPPlayerBarView *s = weakSelf;
        if (!s) return;
        NSInteger pct = MIN(100, MAX(0, (NSInteger)llround(val)));
        s->_volumePercent = pct;
        s->_muted = (pct == 0);
        [s syncVolumeIcon];
        [s.navigator setVolumePercent:pct];
    };
    [_content addSubview:_volumeSlider];

    // Real Liquid Glass (NSGlassEffectView) where the system has it; the capsule's shape is the glass's.
    _glass = SPCreateGlassSurfaceView(self.bounds, self.bounds.size.height * 0.5, SPGlassSurfaceRegular, _content);
    [self addSubview:_glass];

    // Spotifly's lift off the page: black 15 %, radius 8, 4 pt down.
    self.wantsLayer = YES;
    self.layer.shadowColor = NSColor.blackColor.CGColor;
    self.layer.shadowOpacity = 0.15;
    self.layer.shadowRadius = 8.0;
    self.layer.shadowOffset = CGSizeMake(0.0, 4.0);

    [_store addObserver:self];
    [self syncFromStore];
    return self;
}

- (void)dealloc {
    [self stopProgressTimer];
    [_errorClearTimer invalidate];
    _errorClearTimer = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [_store removeObserver:self];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)progressTimerRunning { return _progressTimer != nil; }
- (double)displayedVolumeSliderValue { return _volumeSlider.doubleValue; }

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    if (self.window) {
        [NSNotificationCenter.defaultCenter removeObserver:self
                                                      name:NSWindowDidChangeOcclusionStateNotification
                                                    object:self.window];
    }
    if (!newWindow) {
        [self stopProgressTimer];
        SPReleaseViewImages(_content);
    }
    [super viewWillMoveToWindow:newWindow];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window) {
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(windowOcclusionChanged:)
                                                   name:NSWindowDidChangeOcclusionStateNotification
                                                 object:self.window];
    }
    [self updateProgressTimerState];
}

// The capsule floats over the page, so the wheel over it scrolls what lies under it.
- (void)scrollWheel:(NSEvent *)event {
    NSPoint point = [self.superview convertPoint:event.locationInWindow fromView:nil];
    for (NSView *sibling in self.superview.subviews.reverseObjectEnumerator) {
        NSView *under = (sibling == self) ? nil : [sibling hitTest:point];
        if (under) return [under scrollWheel:event];
    }
}

- (void)windowOcclusionChanged:(NSNotification *)note {
    (void)note;
    [self updateProgressTimerState];
}

- (void)setErrorMessage:(NSString *)errorMessage {
    [_errorClearTimer invalidate];
    _errorClearTimer = nil;
    _errorMessage = [errorMessage copy];
    _content.errorMessage = _errorMessage;
    _content.needsDisplay = YES;
    if (_errorMessage.length) {
        NSString *captured = _errorMessage;
        __weak typeof(self) weakSelf = self;
        _errorClearTimer = [NSTimer scheduledTimerWithTimeInterval:5.0 repeats:NO block:^(NSTimer *t) {
            (void)t;
            SPPlayerBarView *s = weakSelf;
            if (s && [s->_errorMessage isEqualToString:captured]) {
                s.errorMessage = nil;
            }
        }];
    }
}

- (void)setVolumePercent:(NSInteger)volumePercent {
    _volumePercent = MIN(100, MAX(0, volumePercent));
    if (!_volumeSlider.isDragging) {
        _volumeSlider.doubleValue = _muted ? 0.0 : (double)_volumePercent;
    }
    [self syncVolumeIcon];
}

- (void)setMuted:(BOOL)muted {
    _muted = muted;
    if (!_volumeSlider.isDragging) {
        _volumeSlider.doubleValue = _muted ? 0.0 : (double)_volumePercent;
    }
    [self syncVolumeIcon];
}

- (void)setQueueOpen:(BOOL)queueOpen {
    _queueOpen = queueOpen;
}

- (void)setMiniPlayer:(BOOL)miniPlayer {
    _miniPlayer = miniPlayer;
    _inspectorBtn.icon = miniPlayer ? SPIconArrowUpRight : SPIconInspector;
    _inspectorBtn.toolTip = miniPlayer ? @"Full Window" : @"Now Playing";
    _inspectorBtn.active = !miniPlayer && _inspectorOpen;
}

- (void)setInspectorOpen:(BOOL)inspectorOpen {
    _inspectorOpen = inspectorOpen;
    _inspectorBtn.active = inspectorOpen;
}

- (void)syncVolumeIcon {
    if (_muted || _volumePercent == 0) _muteBtn.icon = SPIconSpeakerMute;
    else if (_volumePercent < 45) _muteBtn.icon = SPIconSpeakerLow;
    else if (_volumePercent < 80) _muteBtn.icon = SPIconSpeakerMed;
    else _muteBtn.icon = SPIconSpeaker;
}

- (void)showCurrentTrackMenu {
    SPTrack *track = _content.track;
    if (!track) return;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];

    NSMenuItem *q = [[NSMenuItem alloc] initWithTitle:@"Play Next" action:@selector(menuAddToQueue:) keyEquivalent:@""];
    q.target = self;
    q.representedObject = track;
    q.image = SPSFSymbolImage(@"text.line.first.and.arrowtriangle.forward", 12.0, NSFontWeightRegular, nil);
    [menu addItem:q];

    NSMenuItem *radio = [[NSMenuItem alloc] initWithTitle:@"Start Song Radio" action:@selector(menuStartRadio:) keyEquivalent:@""];
    radio.target = self;
    radio.representedObject = track;
    radio.image = SPSFSymbolImage(@"dot.radiowaves.left.and.right", 12.0, NSFontWeightRegular, nil);
    [menu addItem:radio];

    [menu addItem:[NSMenuItem separatorItem]];

    BOOL fav = [_store isFavoriteTrackID:track.trackID];
    NSMenuItem *like = [[NSMenuItem alloc] initWithTitle:fav ? @"Remove from Liked Songs" : @"Add to Liked Songs"
                                                  action:@selector(menuToggleFav:)
                                           keyEquivalent:@""];
    like.target = self;
    like.representedObject = track;
    like.image = SPSFSymbolImage(fav ? @"heart.slash" : @"heart", 12.0, NSFontWeightRegular, nil);
    [menu addItem:like];

    NSMenuItem *addPl = SPBuildAddToPlaylistSubmenuItem(_store, track, _navigator);
    if (addPl) [menu addItem:addPl];

    if (track.artistID.length || track.albumID.length) [menu addItem:[NSMenuItem separatorItem]];
    if (track.artistID.length) {
        NSMenuItem *ar = [[NSMenuItem alloc] initWithTitle:@"Go to Artist" action:@selector(menuGoArtist:) keyEquivalent:@""];
        ar.target = self;
        ar.representedObject = track;
        [menu addItem:ar];
    }
    if (track.albumID.length) {
        NSMenuItem *al = [[NSMenuItem alloc] initWithTitle:@"Go to Album" action:@selector(menuGoAlbum:) keyEquivalent:@""];
        al.target = self;
        al.representedObject = track;
        [menu addItem:al];
    }

    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *copy = [[NSMenuItem alloc] initWithTitle:@"Copy Link" action:@selector(menuCopyLink:) keyEquivalent:@""];
    copy.target = self;
    copy.representedObject = track;
    copy.image = SPSFSymbolImage(@"link", 12.0, NSFontWeightRegular, nil);
    [menu addItem:copy];

    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0.0, _moreBtn.bounds.size.height + 4.0) inView:_moreBtn];
}

- (void)menuAddToQueue:(NSMenuItem *)sender { [_navigator addTrackToQueue:(SPTrack *)sender.representedObject]; }
- (void)menuStartRadio:(NSMenuItem *)sender { [_navigator playTrackWithRadio:(SPTrack *)sender.representedObject fallbackURIs:nil]; }
- (void)menuToggleFav:(NSMenuItem *)sender { [_navigator toggleFavoriteTrackID:((SPTrack *)sender.representedObject).trackID]; }
- (void)menuGoArtist:(NSMenuItem *)sender { SPTrack *t = sender.representedObject; if (t.artistID.length) [_navigator openArtistWithID:t.artistID]; }
- (void)menuGoAlbum:(NSMenuItem *)sender { SPTrack *t = sender.representedObject; if (t.albumID.length) [_navigator openAlbumWithID:t.albumID]; }
- (void)menuCopyLink:(NSMenuItem *)sender {
    SPTrack *t = sender.representedObject;
    if (!t.trackID.length) return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:[NSString stringWithFormat:@"https://open.spotify.com/track/%@", t.trackID]
                                      forType:NSPasteboardTypeString];
}

- (void)stopProgressTimer {
    [_progressTimer invalidate];
    _progressTimer = nil;
}

- (void)updateProgressTimerState {
    SPPlaybackState *pb = _store.playbackState;
    BOOL visible = (self.window != nil) && ((self.window.occlusionState & NSWindowOcclusionStateVisible) != 0);
    BOOL shouldRun = pb.isPlaying && visible;
    if (shouldRun && !_progressTimer) {
        __weak typeof(self) weakSelf = self;
        _progressTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
            (void)timer;
            [weakSelf tickProgress];
        }];
        _progressTimer.tolerance = 0.15;
    } else if (!shouldRun && _progressTimer) {
        [self stopProgressTimer];
    }
}

- (void)tickProgress {
    SPPlaybackState *pb = _store.playbackState;
    if (!pb || !pb.isPlaying || _scrubSlider.isDragging) return;
    int64_t nowMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
    _displayedPositionMs = [pb interpolatedPositionMsAt:nowMs];
    _scrubSlider.doubleValue = (double)_displayedPositionMs;
    _content.displayedPositionMs = _displayedPositionMs;
    _content.needsDisplay = YES;
}

- (void)syncFromStore {
    SPPlaybackState *pb = _store.playbackState;
    SPTrack *track = pb.currentTrackID.length ? [_store trackWithID:pb.currentTrackID] : nil;
    BOOL hasPlayback = (pb.currentTrackURI.length > 0 || track != nil);

    _content.track = track;
    _playPauseBtn.icon = pb.isPlaying ? SPIconPause : SPIconPlay;
    _prevBtn.enabled = hasPlayback;
    _nextBtn.enabled = hasPlayback && (pb.canSkipNext || pb.nextTracks.count > 0);
    _shuffleBtn.active = pb.shuffling;
    _shuffleBtn.enabled = hasPlayback && pb.canShuffle;
    _repeatBtn.active = (pb.repeatMode != SPRepeatOff);
    _repeatBtn.icon = (pb.repeatMode == SPRepeatTrack) ? SPIconRepeatOne : SPIconRepeat;
    _repeatBtn.enabled = hasPlayback && (pb.repeatMode != SPRepeatOff || pb.canRepeatContext || pb.canRepeatTrack);

    _heartBtn.favorited = track ? [_store isFavoriteTrackID:track.trackID] : NO;

    BOOL remoteActive = NO;
    for (SPDevice *d in _store.devices) {
        if (d.isActive && d.deviceType != SPDeviceTypeComputer) { remoteActive = YES; break; }
    }
    _speakersBtn.active = remoteActive;

    int64_t durMs = pb.durationMs > 0 ? pb.durationMs : track.durationMs;
    _displayedDurationMs = MAX(0, durMs);
    _scrubSlider.enabled = (hasPlayback && _displayedDurationMs > 0);
    if (!_scrubSlider.isDragging) {
        int64_t nowMs = (int64_t)llround(NSDate.date.timeIntervalSince1970 * 1000.0);
        _displayedPositionMs = pb ? [pb interpolatedPositionMsAt:nowMs] : 0;
        _scrubSlider.maxValue = (double)MAX(1, _displayedDurationMs);
        _scrubSlider.doubleValue = (double)_displayedPositionMs;
    }
    _content.displayedPositionMs = _displayedPositionMs;
    _content.displayedDurationMs = _displayedDurationMs;

    [self updateProgressTimerState];
    self.needsLayout = YES;
    _content.needsDisplay = YES;
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    _glass.frame = self.bounds;
    SPUpdateGlassContainerCornerRadius(_glass, h * 0.5);
    // A path, or Core Animation derives the shadow from the glass's pixels on every frame.
    CGPathRef capsule = CGPathCreateWithRoundedRect(self.bounds, MIN(w, h) * 0.5, MIN(w, h) * 0.5, NULL);
    self.layer.shadowPath = capsule;
    CGPathRelease(capsule);

    SPTrack *track = _content.track;
    BOOL hasPlayback = (_store.playbackState.currentTrackURI.length > 0 || track != nil);

    // Spotifly's tiers: under 680 pt the volume goes, under 640 pt the time. An open inspector beside
    // a small window leaves less than Spotifly ever does, and then the secondary buttons go too.
    BOOL showVolume = (w >= 680.0);
    BOOL showTime = (w >= 640.0);
    BOOL showModes = (w >= 470.0);
    BOOL showMore = (w >= 420.0) && (track != nil);
    BOOL showHeart = (w >= 370.0) && hasPlayback;
    // The inspector's toggle stays to the last: narrowest is with the inspector open, and this closes it.
    BOOL showSpeakers = (w >= 320.0);

    _volumeSlider.hidden = _muteBtn.hidden = !showVolume;
    _shuffleBtn.hidden = _repeatBtn.hidden = !showModes;
    _moreBtn.hidden = !showMore;
    _heartBtn.hidden = !showHeart;
    _speakersBtn.hidden = !showSpeakers;

    CGFloat cy = floor(h * 0.5);
    const CGFloat btn = 26.0, gap = 2.0;

    // 1. Transport, from the leading edge
    CGFloat x = 14.0;
    if (showModes) {
        _shuffleBtn.frame = NSMakeRect(x, cy - btn * 0.5, btn, btn);
        x += btn + gap;
    }
    _prevBtn.frame = NSMakeRect(x, cy - btn * 0.5, btn, btn);
    x += btn + gap;
    _playPauseBtn.frame = NSMakeRect(x, cy - 19.0, 38.0, 38.0);
    x += 38.0 + gap;
    _nextBtn.frame = NSMakeRect(x, cy - btn * 0.5, btn, btn);
    x += btn + gap;
    if (showModes) {
        _repeatBtn.frame = NSMakeRect(x, cy - btn * 0.5, btn, btn);
        x += btn + gap;
    }
    CGFloat transportMaxX = x - gap;

    // 2. Track and output controls, from the trailing edge
    CGFloat rx = w - 18.0;
    _inspectorBtn.frame = NSMakeRect(rx - btn, cy - btn * 0.5, btn, btn);
    rx -= btn + gap;
    if (showVolume) {
        rx -= 4.0;
        _volumeSlider.frame = NSMakeRect(rx - 72.0, cy - 7.0, 72.0, 14.0);
        rx -= 72.0 + 4.0;
        _muteBtn.frame = NSMakeRect(rx - 20.0, cy - 11.0, 20.0, 22.0);
        rx -= 20.0 + 4.0 + gap;
    }
    if (showSpeakers) {
        _speakersBtn.frame = NSMakeRect(rx - btn, cy - btn * 0.5, btn, btn);
        rx -= btn + gap;
    }
    if (showMore) {
        _moreBtn.frame = NSMakeRect(rx - 24.0, cy - 12.0, 24.0, 24.0);
        rx -= 24.0 + gap;
    }
    if (showHeart) {
        _heartBtn.frame = NSMakeRect(rx - btn, cy - btn * 0.5, btn, btn);
        rx -= btn + gap;
    }
    CGFloat trailingMinX = rx + gap;

    // 3. The track between them: 40 pt artwork, then title and artist over the seek slider
    CGFloat blockX = transportMaxX + 6.0 + 10.0;
    CGFloat blockMaxX = trailingMinX - 6.0 - 10.0;
    _content.artRect = NSMakeRect(blockX, cy - 20.0, 40.0, 40.0);
    CGFloat infoX = blockX + 40.0 + 10.0;
    CGFloat infoW = MAX(0.0, blockMaxX - infoX);
    CGFloat top = cy - 22.0;

    // Wide enough for the longest time this track shows, so the title does not move as it plays.
    CGFloat timeW = 0.0;
    if (showTime && _displayedDurationMs > 0) {
        NSString *widest = BarTimeText(_displayedDurationMs, _showRemaining ? 0 : _displayedDurationMs, _showRemaining);
        NSDictionary *attrs = SPSemanticTextAttributes(BarTimeStyle(), SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentRight);
        timeW = ceil([widest sizeWithAttributes:attrs].width) + 2.0;
    }
    CGFloat textW = MAX(0.0, infoW - (timeW > 0.0 ? timeW + 8.0 : 0.0));
    _content.titleRect = NSMakeRect(infoX, top, textW, 17.0);
    _content.artistRect = NSMakeRect(infoX, top + 18.0, textW, 15.0);
    _content.timeRect = (timeW > 0.0) ? NSMakeRect(infoX + infoW - timeW, top + 3.0, timeW, 13.0) : NSZeroRect;
    _scrubSlider.frame = NSMakeRect(infoX, top + 33.0, infoW, 12.0);
    _scrubSlider.hidden = (infoW < 40.0);
    _content.needsDisplay = YES;
}

- (void)storeChanged:(SPChange *)change {
    if (change.playback || change.devices || change.favorites.count > 0 || change.tracks.count > 0) {
        [self syncFromStore];
    }
}

@end
