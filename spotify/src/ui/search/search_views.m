// Search subviews: Recent Searches row and Search document canvas.
#import "ui/search/search_internal.h"
#import "render/icons.h"
#import "theme/theme.h"

#pragma mark - SPRecentRowView

@implementation SPRecentRowView {
    SPButton *_removeBtn;
    NSTrackingArea *_tracking;
    BOOL _hovered;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _removeBtn = [SPButton iconButton:SPIconClose size:11.0 frame:NSZeroRect];
    _removeBtn.toolTip = @"Remove";
    __weak typeof(self) weakSelf = self;
    _removeBtn.onClick = ^{
        SPRecentRowView *s = weakSelf;
        if (s && s.queryText.length && s.onRemove) s.onRemove(s.queryText);
    };
    [self addSubview:_removeBtn];
    return self;
}

- (BOOL)isFlipped { return YES; }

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
    (void)event;
    if (_queryText.length && _onSelect) _onSelect(_queryText);
}

- (void)layout {
    [super layout];
    _removeBtn.frame = NSMakeRect(self.bounds.size.width - 32.0, floor((self.bounds.size.height - 22.0) * 0.5), 22.0, 22.0);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    if (_hovered) {
        CGContextSetFillColorWithColor(ctx, SPHoverFillColor().CGColor);
        CGContextFillRect(ctx, self.bounds);
    }

    [_queryText drawInRect:NSMakeRect(14.0, floor((self.bounds.size.height - 17.0) * 0.5), MAX(40.0, self.bounds.size.width - 54.0), 18.0)
            withAttributes:SPSemanticTextAttributes(SPThemeTypography()->body, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentLeft)];

    if (_showBottomDivider) {
        CGContextSetFillColorWithColor(ctx, SPSeparatorColor().CGColor);
        CGContextFillRect(ctx, CGRectMake(14.0, self.bounds.size.height - 1.0, MAX(0, self.bounds.size.width - 28.0), 1.0));
    }
}

@end

#pragma mark - SPSearchDocumentView

@implementation SPSearchDocumentView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const SPTypographyScale *typo = SPThemeTypography();
    CGFloat w = self.bounds.size.width;

    if (_showEmptyHome) {
        if (!_hasRecentSearches) {
            CGFloat cy = MAX(100.0, floor(self.bounds.size.height * 0.36));
            SPDrawIconSemantic(SPIconSearch, CGRectMake(floor(w * 0.5) - 22.0, cy - 52.0, 44.0, 44.0),
                               36.0, NSFontWeightRegular, SPSecondaryLabelColor());
            [@"No Recent Searches" drawInRect:NSMakeRect(24.0, cy, w - 48.0, 22.0)
                               withAttributes:SPSemanticTextAttributes(typo->title2, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentCenter)];
            [@"Search for songs, artists, albums and playlists."
                drawInRect:NSMakeRect(24.0, cy + 26.0, w - 48.0, 20.0)
            withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByWordWrapping, NSTextAlignmentCenter)];
            return;
        }

        SPTextStyle secStyle = {12.0, NSFontWeightSemibold, 16.0, 0.0, NO};
        [@"Recent Searches" drawInRect:NSMakeRect(_recentCardRect.origin.x + 12.0, _recentCardRect.origin.y - 22.0, 200.0, 16.0)
                        withAttributes:SPSemanticTextAttributes(secStyle, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];

        CGPathRef p = CGPathCreateWithRoundedRect(_recentCardRect, 10.0, 10.0, NULL);
        CGContextSetFillColorWithColor(ctx, SPCardSurfaceColor().CGColor);
        CGContextAddPath(ctx, p);
        CGContextFillPath(ctx);
        CGContextSetStrokeColorWithColor(ctx, SPSeparatorColor().CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextAddPath(ctx, p);
        CGContextStrokePath(ctx);
        CGPathRelease(p);

        [@"Kept on this Mac only." drawInRect:NSMakeRect(_recentCardRect.origin.x + 12.0, NSMaxY(_recentCardRect) + 10.0, 240.0, 16.0)
                               withAttributes:SPSemanticTextAttributes(typo->caption, SPSecondaryLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
        return;
    }

    if (_showSearching) {
        CGFloat cy = MAX(140.0, floor(self.bounds.size.height * 0.36));
        SPDrawIconSemantic(SPIconSearch, CGRectMake(floor(w * 0.5) - 20.0, cy - 48.0, 40.0, 40.0),
                           32.0, NSFontWeightRegular, SPSecondaryLabelColor());
        [@"Searching..." drawInRect:NSMakeRect(24.0, cy, w - 48.0, 24.0)
                     withAttributes:SPSemanticTextAttributes(typo->title2, SPSecondaryLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentCenter)];
        return;
    }

    if (_showNoResults) {
        CGFloat cy = MAX(140.0, floor(self.bounds.size.height * 0.36));
        SPDrawIconSemantic(SPIconSearch, CGRectMake(floor(w * 0.5) - 22.0, cy - 52.0, 44.0, 44.0),
                           36.0, NSFontWeightRegular, SPSecondaryLabelColor());
        NSString *msg = [NSString stringWithFormat:@"No Results for “%@”", _queryTitle ?: @""];
        [msg drawInRect:NSMakeRect(24.0, cy, w - 48.0, 24.0)
         withAttributes:SPSemanticTextAttributes(typo->title2, SPLabelColor(), NSLineBreakByTruncatingTail, NSTextAlignmentCenter)];
        [@"Check the spelling or try another term."
            drawInRect:NSMakeRect(24.0, cy + 28.0, w - 48.0, 20.0)
        withAttributes:SPSemanticTextAttributes(typo->body, SPSecondaryLabelColor(), NSLineBreakByWordWrapping, NSTextAlignmentCenter)];
        return;
    }

    CGFloat padX = SPThemeMetrics()->pageInset;
    [_sectionHeaders enumerateKeysAndObjectsUsingBlock:^(NSString *title, NSNumber *top, BOOL *stop) {
        (void)stop;
        [title drawInRect:NSMakeRect(padX, top.doubleValue, 240.0, 24.0)
           withAttributes:SPSemanticTextAttributes(typo->title2, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft)];
    }];
}

@end
