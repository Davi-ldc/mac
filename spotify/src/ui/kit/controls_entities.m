// Entity rows (playlist, album, artist) and their list view, as Spotifly's LibraryRow.
#import "ui/kit/controls.h"
#import "render/images.h"
#import "theme/theme.h"

static const CGFloat kEntityRowHeight = 46.0, kEntityArt = 36.0;

@implementation SPEntityEntry
@end

@interface SPEntityRowView : SPListRowView
@property (nonatomic, strong, nullable) SPEntityEntry *entry;
@property (nonatomic) BOOL isActiveEntity;
@property (nonatomic) CGFloat contentInset;
@property (nonatomic, copy, nullable) void (^onPlay)(SPEntityEntry *entry);
@end

@implementation SPEntityRowView {
    SPButton *_playBtn;
    NSString *_lastArtURL;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _playBtn = [SPButton iconButton:SPIconPlay size:11.5 frame:NSZeroRect];
    _playBtn.active = YES; // #1DB954 green tint matching Spotifly LibraryRow hover play
    _playBtn.hidden = YES;
    __weak typeof(self) weakSelf = self;
    _playBtn.onClick = ^{
        SPEntityRowView *s = weakSelf;
        if (s && s.entry && s.onPlay) s.onPlay(s.entry);
    };
    [self addSubview:_playBtn];
    return self;
}

- (void)setEntry:(SPEntityEntry *)entry {
    if (![_lastArtURL isEqualToString:entry.artworkURL ?: @""]) {
        [self.imageHolder removeAllImages];
        _lastArtURL = [entry.artworkURL copy];
    }
    _entry = entry;
    self.needsDisplay = YES;
}

- (void)setIsActiveEntity:(BOOL)isActiveEntity {
    if (_isActiveEntity == isActiveEntity) return;
    _isActiveEntity = isActiveEntity;
    self.needsDisplay = YES;
}

- (void)setHovered:(BOOL)hovered {
    [super setHovered:hovered];
    _playBtn.hidden = !hovered;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    _entry = nil;
    _lastArtURL = nil;
    _isActiveEntity = NO;
    _playBtn.hidden = YES;
}

- (void)layout {
    [super layout];
    CGFloat edge = MIN(14.0, _contentInset * 0.5);
    _playBtn.frame = NSMakeRect(self.bounds.size.width - edge - 24.0, floor((self.bounds.size.height - 22.0) * 0.5), 22.0, 22.0);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!_entry) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    NSRect b = self.bounds;
    CGFloat edge = MIN(14.0, _contentInset * 0.5);

    if (_isActiveEntity || self.isHovered) {
        NSColor *bg = _isActiveEntity ? SPSelectedRowFillColor() : SPHoverFillColor();
        CGContextSetFillColorWithColor(ctx, bg.CGColor);
        CGPathRef p = CGPathCreateWithRoundedRect(NSInsetRect(b, edge, 1.0), 7.0, 7.0, NULL);
        CGContextAddPath(ctx, p);
        CGContextFillPath(ctx);
        CGPathRelease(p);
    }

    CGRect artRect = CGRectMake(_contentInset, floor((b.size.height - kEntityArt) * 0.5), kEntityArt, kEntityArt);
    CGImageRef img = NULL;
    if (_lastArtURL.length) {
        NSURL *u = [NSURL URLWithString:_lastArtURL];
        if (u) {
            CGFloat scale = self.window.backingScaleFactor ?: 2.0;
            img = [self.imageHolder imageWithURL:u pixels:ceil(kEntityArt * scale)];
        }
    }
    SPDrawArtworkSemantic(ctx, img, artRect, 4.0, _entry.circular, _entry.placeholderSymbol, 15.0, 0.0);

    CGFloat tx = NSMaxX(artRect) + 10.0;
    CGFloat rightPad = edge + (self.isHovered ? 30.0 : 6.0);
    CGFloat tw = MAX(20.0, b.size.width - tx - rightPad);

    if (_entry.subtitle.length) {
        CGFloat ty = floor((b.size.height - 34.0) * 0.5);
        [_entry.name drawInRect:NSMakeRect(tx, ty, tw, 17.0)
                 withAttributes:SPSemanticTextAttributes(typo->body, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
        [_entry.subtitle drawInRect:NSMakeRect(tx, ty + 18.0, tw, 15.0)
                     withAttributes:SPSemanticTextAttributes(typo->callout, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    } else {
        [_entry.name drawInRect:NSMakeRect(tx, floor((b.size.height - 17.0) * 0.5), tw, 18.0)
                 withAttributes:SPSemanticTextAttributes(typo->body, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];
    }
}

@end

@implementation SPEntityListView

+ (CGFloat)rowHeight { return kEntityRowHeight; }

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _entries = @[];
    _contentInset = 16.0;
    return self;
}

- (void)setEntries:(NSArray<SPEntityEntry *> *)entries {
    _entries = [entries copy] ?: @[];
    [self showKeys:[_entries valueForKey:@"entityID"]];
}

- (SPListRowView *)makeRow {
    SPEntityRowView *row = [[SPEntityRowView alloc] initWithFrame:NSZeroRect];
    __weak typeof(self) weakSelf = self;
    row.onPlay = ^(SPEntityEntry *entry) {
        if (weakSelf.onPlayEntry) weakSelf.onPlayEntry(entry);
    };
    return row;
}

- (CGFloat)heightOfIndex:(NSUInteger)index width:(CGFloat)width {
    (void)index;
    (void)width;
    return kEntityRowHeight;
}

- (void)showIndex:(NSUInteger)index inRow:(SPEntityRowView *)row {
    if (index >= _entries.count) return;
    SPEntityEntry *e = _entries[index];
    row.contentInset = _contentInset;
    row.entry = e;
    row.isActiveEntity = (_selectedEntityID.length > 0 && [_selectedEntityID isEqualToString:e.entityID]);
}

- (void)didSelectIndex:(NSUInteger)index {
    if (index >= _entries.count) return;
    if (_onSelectEntry) _onSelectEntry(_entries[index]);
}

- (void)didActivateIndex:(NSUInteger)index {
    if (index >= _entries.count) return;
    if (_onPlayEntry) _onPlayEntry(_entries[index]);
}

- (NSMenu *)contextMenuForIndex:(NSUInteger)index {
    if (index >= _entries.count || !_contextMenuProvider) return nil;
    return _contextMenuProvider(_entries[index]);
}

@end
