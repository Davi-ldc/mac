// Now Playing Inspector, Connect to a device (Speakers) Page, and compatibility wrappers.
#import "ui/player/player_internal.h"
#import "render/icons.h"
#import "render/images.h"
#import "theme/theme.h"
#import "ui/kit/controls.h"
#import "ui/kit/list.h"

#import <QuartzCore/QuartzCore.h>

NSString *SPDeviceSymbolForType(SPDeviceType t) {
    switch (t) {
        case SPDeviceTypeComputer:
        case SPDeviceTypeChromebook: return @"laptopcomputer";
        case SPDeviceTypeSmartphone: return @"iphone";
        case SPDeviceTypeTablet: return @"ipad";
        case SPDeviceTypeTV:
        case SPDeviceTypeSTB:
        case SPDeviceTypeCastVideo: return @"tv";
        case SPDeviceTypeSpeaker:
        case SPDeviceTypeAVR:
        case SPDeviceTypeAudioDongle:
        case SPDeviceTypeCastAudio: return @"hifispeaker.fill";
        case SPDeviceTypeGameConsole: return @"gamecontroller.fill";
        case SPDeviceTypeAutomobile: return @"car.fill";
        case SPDeviceTypeSmartwatch: return @"applewatch";
        default: return @"hifispeaker.2";
    }
}

static NSString *SPDeviceLabelForType(SPDeviceType t) {
    switch (t) {
        case SPDeviceTypeComputer: return @"Computer";
        case SPDeviceTypeTablet: return @"Tablet";
        case SPDeviceTypeSmartphone: return @"Smartphone";
        case SPDeviceTypeSpeaker: return @"Speaker";
        case SPDeviceTypeTV: return @"TV";
        case SPDeviceTypeAVR: return @"AVR";
        case SPDeviceTypeSTB: return @"Set-Top Box";
        case SPDeviceTypeAudioDongle: return @"Audio Dongle";
        case SPDeviceTypeGameConsole: return @"Game Console";
        case SPDeviceTypeCastVideo: return @"Cast Video";
        case SPDeviceTypeCastAudio: return @"Cast Audio";
        case SPDeviceTypeAutomobile: return @"Car";
        case SPDeviceTypeSmartwatch: return @"Watch";
        case SPDeviceTypeChromebook: return @"Chromebook";
        default: return @"Device";
    }
}


#pragma mark - SPNowPlayingInspectorView (320pt Right Column matching Spotifly NowPlayingInspector.swift)

@interface SPUpNextRowView : SPListRowView
@property (nonatomic, strong, nullable) SPTrack *track;
@property (nonatomic, copy, nullable) NSString *fallbackTitle;
@end

@implementation SPUpNextRowView {
    NSString *_lastArtURL;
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

- (void)prepareForReuse {
    [super prepareForReuse];
    _track = nil;
    _fallbackTitle = nil;
    _lastArtURL = nil;
    [self.imageHolder removeAllImages];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    NSRect b = self.bounds;
    if (self.isHovered) {
        CGContextSetFillColorWithColor(ctx, SPHoverFillColor().CGColor);
        CGPathRef p = CGPathCreateWithRoundedRect(NSInsetRect(b, 8.0, 1.0), 6.0, 6.0, NULL);
        CGContextAddPath(ctx, p);
        CGContextFillPath(ctx);
        CGPathRelease(p);
    }

    CGRect artRect = CGRectMake(16.0, floor((b.size.height - 32.0) * 0.5), 32.0, 32.0);
    CGImageRef img = NULL;
    if (_lastArtURL.length) {
        NSURL *u = [NSURL URLWithString:_lastArtURL];
        if (u) img = [self.imageHolder imageWithURL:u pixels:ceil(32.0 * (self.window.backingScaleFactor ?: 2.0))];
    }
    SPDrawArtworkSemantic(ctx, img, artRect, 4.0, NO, @"music.note", 13.0, 0.0);

    NSString *title = _track.name.length ? _track.name : (_fallbackTitle ?: @"Loading...");
    NSString *artist = _track.artistName ?: @"";
    NSString *dur = _track ? SPFormatDurationMs(_track.durationMs) : @"";

    CGFloat tx = 58.0;
    CGFloat durW = 42.0;
    CGFloat tw = MAX(30.0, b.size.width - tx - durW - 22.0);
    CGFloat ty = floor((b.size.height - 32.0) * 0.5);
    [title drawInRect:NSMakeRect(tx, ty, tw, 16.0)
       withAttributes:SPSemanticTextAttributes(typo->body, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    if (artist.length) {
        [artist drawInRect:NSMakeRect(tx, ty + 17.0, tw, 15.0)
            withAttributes:SPSemanticTextAttributes(typo->callout, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    }
    if (dur.length) {
        [dur drawInRect:NSMakeRect(b.size.width - durW - 16.0, floor((b.size.height - 14.0) * 0.5), durW, 15.0)
         withAttributes:SPSemanticTextAttributes(typo->monoTime, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentRight)];
    }
}

@end

@interface SPUpNextListView : SPListView
@property (nonatomic, weak) SPStore *store;
@property (nonatomic, weak, nullable) id<SPNavigator> navigator;
@property (nonatomic, copy) NSArray<SPQueueTrack *> *items;
@end

@implementation SPUpNextListView
- (void)setItems:(NSArray<SPQueueTrack *> *)items {
    _items = [items copy] ?: @[];
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:_items.count];
    for (NSUInteger i = 0; i < _items.count; i++) {
        [keys addObject:[NSString stringWithFormat:@"%lu:%@", (unsigned long)i, _items[i].uid.length ? _items[i].uid : _items[i].uri]];
    }
    [self showKeys:keys];
}
- (SPListRowView *)makeRow { return [[SPUpNextRowView alloc] initWithFrame:NSZeroRect]; }
- (CGFloat)heightOfIndex:(NSUInteger)index width:(CGFloat)width { (void)index; (void)width; return 44.0; }
- (void)showIndex:(NSUInteger)index inRow:(SPUpNextRowView *)row {
    if (index >= _items.count) return;
    SPQueueTrack *qt = _items[index];
    row.track = qt.trackID.length ? [_store trackWithID:qt.trackID] : nil;
    row.fallbackTitle = row.track ? nil : @"Loading track...";
}
- (void)didSelectIndex:(NSUInteger)index {
    if (index < _items.count) [_navigator skipToQueueIndex:(NSInteger)index];
}
@end

@implementation SPNowPlayingInspectorView {
    SPStore *_store;
    SPUpNextListView *_upNextList;
    NSString *_lastCoverURL;
    NSUInteger _totalNextCount;
}

- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _store = store;
    _navigator = navigator;

    _upNextList = [[SPUpNextListView alloc] initWithFrame:NSZeroRect];
    _upNextList.store = store;
    _upNextList.navigator = navigator;
    _upNextList.topInset = 4.0;
    _upNextList.bottomInset = 16.0;
    [self addSubview:_upNextList];

    [_store addObserver:self];
    [self reloadInspector];
    return self;
}

- (void)dealloc { [_store removeObserver:self]; }
- (BOOL)isFlipped { return YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) SPReleaseViewImages(self);
}

- (void)reloadInspector {
    SPPlaybackState *pb = _store.playbackState;
    SPTrack *cur = pb.currentTrackID.length ? [_store trackWithID:pb.currentTrackID] : nil;
    NSString *url = cur.artworkURL.length ? cur.artworkURL : cur.artworkSmallURL;
    if (![_lastCoverURL isEqualToString:url ?: @""]) {
        [self.imageHolder removeAllImages];
        _lastCoverURL = [url copy];
    }

    NSMutableArray<SPQueueTrack *> *next = [NSMutableArray new];
    NSUInteger totalNext = 0;
    for (SPQueueTrack *qt in pb.nextTracks) {
        if (qt.isHidden || qt.isDelimiter) continue;
        totalNext++;
        if (next.count < 8) [next addObject:qt];
    }
    _totalNextCount = totalNext;
    _upNextList.items = next;
    _upNextList.hidden = (cur == nil);
    self.needsDisplay = YES;
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat listY = 448.0;
    _upNextList.frame = NSMakeRect(1.0, listY, MAX(0.0, w - 1.0), MAX(0.0, h - listY));
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    CGFloat w = self.bounds.size.width;

    // Opaque native window background + 1pt left divider (matching Spotifly NowPlayingInspector)
    CGContextSetFillColorWithColor(ctx, SPWindowBackgroundColor().CGColor);
    CGContextFillRect(ctx, self.bounds);
    CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextFillRect(ctx, CGRectMake(0.0, 0.0, 1.0, self.bounds.size.height));

    [@"Now Playing" drawInRect:NSMakeRect(16.0, 16.0, w - 32.0, 20.0)
                withAttributes:SPSemanticTextAttributes(typo->headline, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];

    SPPlaybackState *pb = _store.playbackState;
    SPTrack *cur = pb.currentTrackID.length ? [_store trackWithID:pb.currentTrackID] : nil;
    if (!cur) {
        CGFloat cy = floor(self.bounds.size.height * 0.45);
        SPDrawIconSemantic(SPIconMusicNote, CGRectMake(floor(w * 0.5) - 20.0, cy - 44.0, 40.0, 40.0),
                           34.0, NSFontWeightRegular, SPTertiaryLabelColor());
        [@"Nothing Playing" drawInRect:NSMakeRect(20.0, cy, w - 40.0, 20.0)
                        withAttributes:SPSemanticTextAttributes(typo->headline, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentCenter)];
        return;
    }

    // 280x280pt rounded (10pt) cover art
    CGFloat artDim = MIN(280.0, MAX(120.0, w - 40.0));
    CGRect artRect = CGRectMake(20.0, 52.0, artDim, artDim);
    CGImageRef img = NULL;
    if (_lastCoverURL.length) {
        NSURL *u = [NSURL URLWithString:_lastCoverURL];
        if (u) img = [self.imageHolder imageWithURL:u pixels:ceil(artDim * (self.window.backingScaleFactor ?: 2.0))];
    }
    SPDrawArtworkSemantic(ctx, img, artRect, 10.0, NO, @"music.note", 52.0, 2.0);

    CGFloat y = CGRectGetMaxY(artRect) + 14.0;
    [cur.name drawInRect:NSMakeRect(20.0, y, w - 40.0, 22.0)
          withAttributes:SPSemanticTextAttributes(typo->title2, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    y += 23.0;
    [cur.artistName drawInRect:NSMakeRect(20.0, y, w - 40.0, 18.0)
                withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    y += 18.0;
    if (cur.albumName.length) {
        [cur.albumName drawInRect:NSMakeRect(20.0, y, w - 40.0, 16.0)
                   withAttributes:SPSemanticTextAttributes(typo->callout, SPTertiaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    }

    // Divider + "Up Next" header
    CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextFillRect(ctx, CGRectMake(1.0, 412.0, w - 1.0, 1.0));

    [@"Up Next" drawInRect:NSMakeRect(16.0, 424.0, 120.0, 18.0)
            withAttributes:SPSemanticTextAttributes(typo->headline, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
    NSString *cntStr = (_totalNextCount == 1) ? @"1 song" : [NSString stringWithFormat:@"%lu songs", (unsigned long)_totalNextCount];
    [cntStr drawInRect:NSMakeRect(w - 116.0, 424.0, 100.0, 18.0)
        withAttributes:SPSemanticTextAttributes(typo->callout, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentRight)];
}

- (void)storeChanged:(SPChange *)change {
    if (change.playback || change.tracks.count > 0) [self reloadInspector];
}

@end

#pragma mark - SPSpeakersPageView (Connect to a device)

@interface SPSpeakerRowItemView : NSView
@property (nonatomic, strong) SPDevice *device;
@property (nonatomic) NSInteger volumePercent;
@property (nonatomic) BOOL showBottomDivider;
@property (nonatomic, copy, nullable) void (^onSelect)(SPDevice *d);
@property (nonatomic, copy, nullable) void (^onPreviewVolume)(NSInteger pct);
@property (nonatomic, copy, nullable) void (^onCommitVolume)(NSInteger pct);
@end

@implementation SPSpeakerRowItemView {
    SPSlider *_volSlider;
    NSTrackingArea *_tracking;
    BOOL _hovered;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _volSlider = [[SPSlider alloc] initWithFrame:NSZeroRect];
    _volSlider.minValue = 0.0;
    _volSlider.maxValue = 100.0;
    _volSlider.accentFill = YES;
    _volSlider.alwaysShowKnob = YES;
    __weak typeof(self) weakSelf = self;
    _volSlider.onChange = ^(double v) {
        SPSpeakerRowItemView *s = weakSelf;
        if (!s) return;
        s->_volumePercent = (NSInteger)llround(v);
        s.needsDisplay = YES;
        if (s.onPreviewVolume) s.onPreviewVolume(s->_volumePercent);
    };
    _volSlider.onCommit = ^(double v) {
        SPSpeakerRowItemView *s = weakSelf;
        if (!s) return;
        s->_volumePercent = (NSInteger)llround(v);
        s.needsDisplay = YES;
        if (s.onCommitVolume) s.onCommitVolume(s->_volumePercent);
    };
    [self addSubview:_volSlider];
    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)setDevice:(SPDevice *)device {
    _device = device;
    _volSlider.hidden = !device.isActive;
    _volSlider.enabled = !device.disableVolume;
    self.needsLayout = YES;
    self.needsDisplay = YES;
}

- (void)setVolumePercent:(NSInteger)volumePercent {
    _volumePercent = MIN(100, MAX(0, volumePercent));
    if (!_volSlider.isDragging) _volSlider.doubleValue = (double)_volumePercent;
    self.needsDisplay = YES;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                             options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *)event { (void)event; _hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { (void)event; _hovered = NO; self.needsDisplay = YES; }

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (pt.y <= 48.0 && _device && _onSelect) {
        _onSelect(_device);
        return;
    }
    [super mouseDown:event];
}

- (void)layout {
    [super layout];
    if (!_volSlider.hidden) {
        _volSlider.frame = NSMakeRect(76.0, 50.0, MAX(80.0, self.bounds.size.width - 132.0), 18.0);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!_device) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    CGFloat w = self.bounds.size.width;

    if (_hovered) {
        CGContextSetFillColorWithColor(ctx, SPHoverFillColor().CGColor);
        CGContextFillRect(ctx, NSMakeRect(0.0, 0.0, w, 48.0));
    }

    // 28x28pt rounded (7pt) icon tile: green accent when active, quaternary fill when inactive (Spotifly SpeakerRow)
    CGRect tile = CGRectMake(14.0, 10.0, 28.0, 28.0);
    CGPathRef tp = CGPathCreateWithRoundedRect(tile, 7.0, 7.0, NULL);
    CGContextSetFillColorWithColor(ctx, (_device.isActive ? SPAccentColor() : SPQuaternaryFillColor()).CGColor);
    CGContextAddPath(ctx, tp);
    CGContextFillPath(ctx);
    CGPathRelease(tp);

    SPDrawSFSymbol(SPDeviceSymbolForType(_device.deviceType), tile, 14.0, NSFontWeightRegular,
                   _device.isActive ? SPOnAccentColor() : SPLabelColor());

    [_device.name drawInRect:NSMakeRect(54.0, 8.0, MAX(40.0, w - 92.0), 18.0)
              withAttributes:SPSemanticTextAttributes(typo->body, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];

    NSString *typeStr = SPDeviceLabelForType(_device.deviceType);
    NSString *sub = _device.isActive ? [NSString stringWithFormat:@"%@ · Active", typeStr] : typeStr;
    [sub drawInRect:NSMakeRect(54.0, 26.0, MAX(40.0, w - 92.0), 15.0)
     withAttributes:SPSemanticTextAttributes(typo->caption, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];

    if (_device.isActive) {
        SPDrawIconSemantic(SPIconCheck, CGRectMake(w - 30.0, 16.0, 16.0, 16.0), 13.0, NSFontWeightSemibold, SPAccentColor());
        // Volume icon + percent around green slider
        SPDrawIconSemantic(SPIconSpeakerMed, CGRectMake(54.0, 52.0, 16.0, 14.0), 11.5, NSFontWeightRegular, SPSecondaryLabelColor());
        NSString *pct = [NSString stringWithFormat:@"%ld%%", (long)_volumePercent];
        [pct drawInRect:NSMakeRect(w - 50.0, 52.0, 36.0, 14.0)
         withAttributes:SPSemanticTextAttributes(typo->monoTime, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentRight)];
    }

    if (_showBottomDivider) {
        CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
        CGContextFillRect(ctx, CGRectMake(14.0, self.bounds.size.height - 1.0, MAX(0.0, w - 28.0), 1.0));
    }
}

@end

@interface SPSpeakersDocView : NSView
@property (nonatomic) NSRect devicesCardRect;
@property (nonatomic) NSRect connectionCardRect;
@property (nonatomic) BOOL isEmpty;
@property (nonatomic) BOOL isConnected;
@property (nonatomic, copy, nullable) NSString *activeDeviceID;
@end

@implementation SPSpeakersDocView

- (BOOL)isFlipped { return YES; }

- (void)drawCard:(CGContextRef)ctx rect:(CGRect)r {
    CGPathRef p = CGPathCreateWithRoundedRect(r, 10.0, 10.0, NULL);
    CGContextSetFillColorWithColor(ctx, SPCardSurfaceColor().CGColor);
    CGContextAddPath(ctx, p);
    CGContextFillPath(ctx);
    CGContextSetStrokeColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextSetLineWidth(ctx, 1.0);
    CGContextAddPath(ctx, p);
    CGContextStrokePath(ctx);
    CGPathRelease(p);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    SPTextStyle secStyle = {12.0, NSFontWeightSemibold, 16.0, 0.0, NO};

    [@"Spotify Connect" drawInRect:NSMakeRect(_devicesCardRect.origin.x + 12.0, _devicesCardRect.origin.y - 22.0, 220.0, 16.0)
                    withAttributes:SPSemanticTextAttributes(secStyle, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
    [self drawCard:ctx rect:_devicesCardRect];

    if (_isEmpty) {
        CGFloat cx = CGRectGetMidX(_devicesCardRect);
        CGFloat cy = CGRectGetMidY(_devicesCardRect);
        SPDrawSFSymbol(@"hifispeaker.slash", CGRectMake(cx - 18.0, cy - 32.0, 36.0, 36.0), 26.0, NSFontWeightRegular, SPSecondaryLabelColor());
        [@"No Devices Available" drawInRect:NSMakeRect(_devicesCardRect.origin.x + 16.0, cy + 8.0, _devicesCardRect.size.width - 32.0, 18.0)
                             withAttributes:SPSemanticTextAttributes(typo->headline, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentCenter)];
    }

    [@"Select a device to transfer playback. Playback continues seamlessly across Spotify Connect devices."
        drawInRect:NSMakeRect(_devicesCardRect.origin.x + 12.0, NSMaxY(_devicesCardRect) + 8.0, _devicesCardRect.size.width - 24.0, 28.0)
    withAttributes:SPSemanticTextAttributes(typo->caption, SPSecondaryLabelColor(), NSLineBreakByWordWrapping, NSTextAlignmentLeft)];

    [@"Spotify Connection" drawInRect:NSMakeRect(_connectionCardRect.origin.x + 12.0, _connectionCardRect.origin.y - 22.0, 220.0, 16.0)
                       withAttributes:SPSemanticTextAttributes(secStyle, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
    [self drawCard:ctx rect:_connectionCardRect];

    NSDictionary *lbl = SPSemanticTextAttributes(typo->body, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft);
    NSDictionary *val = SPSemanticTextAttributes(typo->body, _isConnected ? SPAccentColor() : SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentRight);
    [@"Status" drawInRect:NSMakeRect(_connectionCardRect.origin.x + 14.0, _connectionCardRect.origin.y + 12.0, 140.0, 18.0) withAttributes:lbl];
    [(_isConnected ? @"Connected" : @"Standby") drawInRect:NSMakeRect(_connectionCardRect.origin.x + 160.0, _connectionCardRect.origin.y + 12.0, _connectionCardRect.size.width - 174.0, 18.0)
                                            withAttributes:val];

    CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextFillRect(ctx, CGRectMake(_connectionCardRect.origin.x + 14.0, _connectionCardRect.origin.y + 42.0, _connectionCardRect.size.width - 28.0, 1.0));
    [@"Connection" drawInRect:NSMakeRect(_connectionCardRect.origin.x + 14.0, _connectionCardRect.origin.y + 54.0, 160.0, 18.0) withAttributes:lbl];
}

@end

@implementation SPSpeakersPageView {
    SPStore *_store;
    NSScrollView *_scroll;
    SPSpeakersDocView *_doc;
    NSMutableArray<SPSpeakerRowItemView *> *_deviceRows;
    SPButton *_reconnectBtn;
}

- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _store = store;
    _navigator = navigator;
    _volumePercent = 80;
    _deviceRows = [NSMutableArray new];

    _scroll = [[NSScrollView alloc] initWithFrame:self.bounds];
    _scroll.drawsBackground = NO;
    _scroll.hasVerticalScroller = YES;
    _scroll.scrollerStyle = NSScrollerStyleOverlay;
    _scroll.autohidesScrollers = YES;

    _doc = [[SPSpeakersDocView alloc] initWithFrame:self.bounds];
    _scroll.documentView = _doc;
    [self addSubview:_scroll];

    _reconnectBtn = [SPButton pillButtonWithTitle:@"Reconnect" style:SPButtonStyleSecondary frame:NSZeroRect];
    __weak typeof(self) weakSelf = self;
    _reconnectBtn.onClick = ^{ [weakSelf.navigator reconnectSpotify]; };
    [_doc addSubview:_reconnectBtn];

    [_store addObserver:self];
    [self reloadDevices];
    return self;
}

- (void)dealloc { [_store removeObserver:self]; }
- (BOOL)isFlipped { return YES; }

- (void)setVolumePercent:(NSInteger)volumePercent {
    _volumePercent = MIN(100, MAX(0, volumePercent));
    for (SPSpeakerRowItemView *row in _deviceRows) {
        if (row.device.isActive) row.volumePercent = _volumePercent;
    }
}

- (void)reloadDevices {
    for (SPSpeakerRowItemView *r in _deviceRows) [r removeFromSuperview];
    [_deviceRows removeAllObjects];

    NSArray<SPDevice *> *devices = _store.devices;
    _doc.isEmpty = (devices.count == 0);
    _doc.isConnected = _store.isConnected;
    _doc.activeDeviceID = _store.activeDeviceID;

    __weak typeof(self) weakSelf = self;
    for (NSUInteger i = 0; i < devices.count; i++) {
        SPDevice *d = devices[i];
        SPSpeakerRowItemView *row = [[SPSpeakerRowItemView alloc] initWithFrame:NSZeroRect];
        row.device = d;
        row.volumePercent = d.isActive ? _volumePercent : d.volumePercent;
        row.showBottomDivider = (i + 1 < devices.count);
        row.onSelect = ^(SPDevice *dev) {
            [weakSelf.navigator transferPlaybackToDeviceID:dev.deviceID];
        };
        row.onPreviewVolume = ^(NSInteger pct) {
            [weakSelf.navigator previewVolumePercent:pct];
        };
        row.onCommitVolume = ^(NSInteger pct) {
            [weakSelf.navigator setVolumePercent:pct];
        };
        [_doc addSubview:row];
        [_deviceRows addObject:row];
    }
    [self layoutDocument];
    _doc.needsDisplay = YES;
}

- (void)layoutDocument {
    CGFloat w = MAX(320.0, self.bounds.size.width);
    CGFloat cw = MIN(600.0, MAX(280.0, w - 56.0));
    CGFloat cx = floor((w - cw) * 0.5);

    CGFloat devY = 44.0;
    CGFloat devH = 0.0;
    if (_deviceRows.count == 0) {
        devH = 110.0;
    } else {
        CGFloat ry = devY;
        for (SPSpeakerRowItemView *row in _deviceRows) {
            CGFloat rh = row.device.isActive ? 78.0 : 48.0;
            row.frame = NSMakeRect(cx, ry, cw, rh);
            ry += rh;
        }
        devH = ry - devY;
    }
    _doc.devicesCardRect = NSMakeRect(cx, devY, cw, devH);

    CGFloat connY = devY + devH + 64.0;
    _doc.connectionCardRect = NSMakeRect(cx, connY, cw, 84.0);
    _reconnectBtn.frame = NSMakeRect(cx + cw - 108.0, connY + 49.0, 94.0, 28.0);

    CGFloat totalH = MAX(self.bounds.size.height, connY + 110.0 + SPThemeMetrics()->nowPlayingContentClearance);
    _doc.frame = NSMakeRect(0.0, 0.0, w, totalH);
}

- (void)layout {
    [super layout];
    _scroll.frame = self.bounds;
    [self layoutDocument];
}

- (void)storeChanged:(SPChange *)change {
    if (change.devices || change.connection) [self reloadDevices];
}

@end

#pragma mark - Legacy SPQueueDrawerView & SPSpeakersPopover (compatibility)

@implementation SPQueueDrawerView {
    SPNowPlayingInspectorView *_inspector;
}
- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    _navigator = navigator;
    _inspector = [[SPNowPlayingInspectorView alloc] initWithFrame:self.bounds store:store navigator:navigator];
    [self addSubview:_inspector];
    return self;
}
- (BOOL)isFlipped { return YES; }
- (void)layout { [super layout]; _inspector.frame = self.bounds; }
- (void)reloadQueue { [_inspector reloadInspector]; }
- (void)storeChanged:(SPChange *)change { (void)change; [_inspector reloadInspector]; }
@end

@implementation SPSpeakersPopover {
    SPStore *_store;
    __weak id<SPNavigator> _navigator;
    NSPopover *_popover;
}
- (instancetype)initWithStore:(SPStore *)store navigator:(id<SPNavigator>)navigator {
    if (!(self = [super init])) return nil;
    _store = store;
    _navigator = navigator;
    return self;
}
- (BOOL)isShown { return _popover.isShown; }
- (void)toggleFromView:(NSView *)anchorView {
    (void)anchorView;
    [_navigator openSpeakers];
}
- (void)close {
    [_popover close];
    _popover = nil;
}
@end
