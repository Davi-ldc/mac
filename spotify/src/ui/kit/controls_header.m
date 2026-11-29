// Detail view hero header (artwork, metadata, primary actions).
#import "ui/kit/controls.h"
#import "render/images.h"
#import "theme/theme.h"

#import <math.h>

#pragma mark - SPDetailHeaderView

@implementation SPDetailHeaderView {
    SPButton *_playBtn;
    SPButton *_shuffleBtn;
    SPButton *_libraryBtn;
    NSRect _linkRect;
    NSTrackingArea *_tracking;
    BOOL _linkHovered;
}

+ (CGFloat)preferredHeightForWidth:(CGFloat)width hasDescription:(BOOL)hasDescription {
    BOOL narrow = (width > 0.0 && width < 520.0);
    if (narrow) {
        return 132.0 + 12.0 + 132.0 + (hasDescription ? 22.0 : 0.0);
    }
    return 162.0;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _kindText = @"";
    _titleText = @"";
    _placeholderSymbol = @"music.note";
    _showPlayButton = YES;
    _playEnabled = YES;
    _libraryOnTitle = @"In Library";
    _libraryOffTitle = @"Add to Library";

    __weak typeof(self) weakSelf = self;

    _playBtn = [SPButton pillButtonWithTitle:@"Play" style:SPButtonStylePrimary frame:NSZeroRect];
    _playBtn.icon = SPIconPlay;
    _playBtn.iconSize = 12.0;
    _playBtn.onClick = ^{ if (weakSelf.onPlay) weakSelf.onPlay(); };
    [self addSubview:_playBtn];

    _shuffleBtn = [SPButton pillButtonWithTitle:@"Shuffle" style:SPButtonStyleSecondary frame:NSZeroRect];
    _shuffleBtn.icon = SPIconShuffle;
    _shuffleBtn.iconSize = 12.0;
    _shuffleBtn.hidden = YES;
    _shuffleBtn.onClick = ^{ if (weakSelf.onShuffle) weakSelf.onShuffle(); };
    [self addSubview:_shuffleBtn];

    _libraryBtn = [SPButton pillButtonWithTitle:@"Add to Library" style:SPButtonStyleSecondary frame:NSZeroRect];
    _libraryBtn.icon = SPIconPlus;
    _libraryBtn.iconSize = 11.5;
    _libraryBtn.hidden = YES;
    _libraryBtn.onClick = ^{ if (weakSelf.onLibraryToggle) weakSelf.onLibraryToggle(); };
    [self addSubview:_libraryBtn];


    return self;
}

- (BOOL)isFlipped { return YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window) SPReleaseViewImages(self);
}

- (void)setArtworkURL:(NSString *)artworkURL {
    if ([_artworkURL isEqualToString:artworkURL ?: @""]) return;
    [self.imageHolder removeAllImages];
    _artworkURL = [artworkURL copy];
    self.needsDisplay = YES;
}

- (void)setKindText:(NSString *)kindText { _kindText = [kindText copy] ?: @""; self.needsDisplay = YES; }
- (void)setTitleText:(NSString *)titleText { _titleText = [titleText copy] ?: @""; self.needsDisplay = YES; }
- (void)setDescriptionText:(NSString *)descriptionText { _descriptionText = [descriptionText copy]; self.needsLayout = YES; self.needsDisplay = YES; }
- (void)setMetadataLinkText:(NSString *)metadataLinkText { _metadataLinkText = [metadataLinkText copy]; self.needsDisplay = YES; }
- (void)setMetadataText:(NSString *)metadataText { _metadataText = [metadataText copy]; self.needsDisplay = YES; }
- (void)setIsFavoritesHeader:(BOOL)isFavoritesHeader { _isFavoritesHeader = isFavoritesHeader; self.needsDisplay = YES; }
- (void)setArtworkCircular:(BOOL)artworkCircular { _artworkCircular = artworkCircular; self.needsDisplay = YES; }

- (void)setShowPlayButton:(BOOL)showPlayButton { _showPlayButton = showPlayButton; _playBtn.hidden = !showPlayButton; self.needsLayout = YES; }
- (void)setPlayEnabled:(BOOL)playEnabled { _playEnabled = playEnabled; _playBtn.enabled = playEnabled; _shuffleBtn.enabled = playEnabled; }
- (void)setShowShuffleButton:(BOOL)showShuffleButton { _showShuffleButton = showShuffleButton; _shuffleBtn.hidden = !showShuffleButton; self.needsLayout = YES; }

- (void)setShowLibraryButton:(BOOL)showLibraryButton {
    _showLibraryButton = showLibraryButton;
    _libraryBtn.hidden = !showLibraryButton;
    self.needsLayout = YES;
}

- (void)setLibraryButtonOn:(BOOL)libraryButtonOn {
    _libraryButtonOn = libraryButtonOn;
    [self syncLibraryButton];
}

- (void)setLibraryOnTitle:(NSString *)libraryOnTitle { _libraryOnTitle = [libraryOnTitle copy] ?: @"In Library"; [self syncLibraryButton]; }
- (void)setLibraryOffTitle:(NSString *)libraryOffTitle { _libraryOffTitle = [libraryOffTitle copy] ?: @"Add to Library"; [self syncLibraryButton]; }

- (void)syncLibraryButton {
    _libraryBtn.title = _libraryButtonOn ? _libraryOnTitle : _libraryOffTitle;
    _libraryBtn.icon = _libraryButtonOn ? SPIconCheck : SPIconPlus;
    self.needsLayout = YES;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                             options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BOOL over = !NSIsEmptyRect(_linkRect) && NSPointInRect(pt, _linkRect);
    if (over != _linkHovered) {
        _linkHovered = over;
        self.needsDisplay = YES;
    }
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    if (_linkHovered) { _linkHovered = NO; self.needsDisplay = YES; }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSIsEmptyRect(_linkRect) && NSPointInRect(pt, _linkRect) && _onMetadataLink) {
        _onMetadataLink();
        return;
    }
    [super mouseDown:event];
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    BOOL narrow = (w > 0.0 && w < 520.0);
    CGFloat padX = narrow ? 20.0 : 28.0;
    CGFloat btnH = 30.0;
    CGFloat btnY = narrow ? (self.bounds.size.height - btnH - 14.0) : (10.0 + 132.0 - btnH);
    CGFloat x = narrow ? padX : (padX + 132.0 + 22.0);

    if (!_playBtn.hidden) {
        _playBtn.frame = NSMakeRect(x, btnY, 82.0, btnH);
        x += 82.0 + 8.0;
    }
    if (!_shuffleBtn.hidden) {
        _shuffleBtn.frame = NSMakeRect(x, btnY, 94.0, btnH);
        x += 94.0 + 8.0;
    }
    if (!_libraryBtn.hidden) {
        NSString *t = _libraryBtn.title ?: @"";
        CGFloat lw = MAX(100.0, ceil([t sizeWithAttributes:@{NSFontAttributeName: SPNSFont(SPThemeTypography()->bodyMedium)}].width) + 38.0);
        _libraryBtn.frame = NSMakeRect(x, btnY, lw, btnH);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    CGFloat w = self.bounds.size.width;
    BOOL narrow = (w > 0.0 && w < 520.0);
    CGFloat padX = narrow ? 20.0 : 28.0;
    CGRect artRect = CGRectMake(padX, 10.0, 132.0, 132.0);

    if (_isFavoritesHeader) {
        SPDrawLikedSongsTile(ctx, artRect, 10.0, YES);
    } else {
        CGImageRef img = NULL;
        if (_artworkURL.length) {
            NSURL *u = [NSURL URLWithString:_artworkURL];
            if (u) {
                CGFloat scale = self.window.backingScaleFactor ?: 2.0;
                img = [self.imageHolder imageWithURL:u pixels:ceil(132.0 * scale)];
            }
        }
        SPDrawArtworkSemantic(ctx, img, artRect, 10.0, _artworkCircular, _placeholderSymbol, 44.0, 2.0);
    }

    CGFloat tx = narrow ? padX : (padX + 132.0 + 22.0);
    CGFloat tw = MAX(80.0, w - tx - padX);
    CGFloat y = narrow ? (CGRectGetMaxY(artRect) + 12.0) : 14.0;

    if (_kindText.length) {
        SPTextStyle kindStyle = {12.0, NSFontWeightSemibold, 15.0, 0.0, NO};
        [_kindText drawInRect:NSMakeRect(tx, y, tw, 16.0)
               withAttributes:SPSemanticTextAttributes(kindStyle, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
        y += 18.0;
    }

    SPTextStyle titleStyle = typo->display;
    if (narrow) titleStyle.size = 24.0;
    [_titleText drawInRect:NSMakeRect(tx, y, tw, narrow ? 30.0 : 36.0)
            withAttributes:SPSemanticTextAttributes(titleStyle, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    y += (narrow ? 30.0 : 38.0);

    if (_descriptionText.length) {
        [_descriptionText drawInRect:NSMakeRect(tx, y, tw, 18.0)
                      withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
        y += 20.0;
    }

    _linkRect = NSZeroRect;
    CGFloat mx = tx;
    if (_metadataLinkText.length) {
        SPTextStyle linkStyle = {13.0, NSFontWeightSemibold, 17.0, 0.0, NO};
        NSColor *linkCol = _onMetadataLink ? NSColor.linkColor : SPSecondaryLabelColor();
        NSMutableDictionary *attrs = [SPSemanticTextAttributes(linkStyle, linkCol, NSLineBreakByTruncatingTail, NSTextAlignmentLeft) mutableCopy];
        if (_linkHovered && _onMetadataLink) {
            attrs[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
        }
        NSSize lsz = [_metadataLinkText sizeWithAttributes:attrs];
        CGFloat lw = MIN(tw * 0.65, ceil(lsz.width + 2.0));
        _linkRect = NSMakeRect(mx, y, lw, 18.0);
        [_metadataLinkText drawInRect:_linkRect withAttributes:attrs];
        mx += lw + 4.0;
    }
    if (_metadataText.length) {
        CGFloat mw = MAX(20.0, tx + tw - mx);
        [_metadataText drawInRect:NSMakeRect(mx, y, mw, 18.0)
                   withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    }

    // Subtle bottom hairline
    CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
    CGContextFillRect(ctx, CGRectMake(0.0, self.bounds.size.height - 1.0, w, 1.0));
}

@end

