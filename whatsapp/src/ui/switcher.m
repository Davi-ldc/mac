// Floating Liquid Glass Cmd+K Quick Switcher overlay with unified 88px avatars and zero scroll-time SQLite.
#import "ui/switcher.h"

#import <QuartzCore/QuartzCore.h>

#import "mc_image.h"
#import "mc_view.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

static const CGFloat kWASwitcherCardWidth = 520.0;
static const CGFloat kWASwitcherCardMaxHeight = 420.0;
static const CGFloat kWASwitcherSearchHeaderHeight = 56.0;
static const CGFloat kWASwitcherChatRowHeight = 54.0;
static const CGFloat kWASwitcherHitRowHeight = 52.0;
static const NSUInteger kWASwitcherMaxChats = 12;
static const NSUInteger kWASwitcherMaxHits = 8;

#pragma mark - WASwitcherEntry

@implementation WASwitcherEntry

+ (instancetype)entryWithChat:(WAChat *)chat {
    WASwitcherEntry *e = [WASwitcherEntry new];
    e->_kind = WASwitcherEntryKindChat;
    e->_chat = chat;
    e->_chatTitle = [chat.displayTitle copy];
    e->_avatarPath = [chat.avatarPath copy];
    e->_isGroup = chat.isGroup;
    e->_rowKey = [NSString stringWithFormat:@"sw-chat:%@", chat.jid];
    e->_rowHeight = kWASwitcherChatRowHeight;
    return e;
}

+ (instancetype)entryWithSearchHit:(WASearchHit *)hit
                         chatTitle:(nullable NSString *)chatTitle
                        avatarPath:(nullable NSString *)avatarPath
                           isGroup:(BOOL)isGroup {
    WASwitcherEntry *e = [WASwitcherEntry new];
    e->_kind = WASwitcherEntryKindSearchHit;
    e->_hit = hit;
    NSString *resolved = chatTitle.length
        ? chatTitle
        : (hit.chatName.length ? hit.chatName : (WAFormatPhoneFromJID(hit.chatJID) ?: hit.chatJID));
    e->_chatTitle = [resolved copy];
    e->_avatarPath = [avatarPath copy];
    e->_isGroup = isGroup;
    e->_rowKey = [NSString stringWithFormat:@"sw-hit:%@:%@", hit.chatJID, hit.msgID];
    e->_rowHeight = kWASwitcherHitRowHeight;
    return e;
}

@end

static void WASwitcherFillPill(CGContextRef ctx, CGRect rect, CGFloat radius, WAColorToken token) {
    CGColorRef cg = WAColorCreateCG(token);
    MCFillRoundedRect(ctx, rect, radius, cg);
    CGColorRelease(cg);
}

#pragma mark - WASwitcherRowView

@implementation WASwitcherRowView {
    WASwitcherEntry *_entry;
    NSString *_avatarPath;
    CGImageRef _avatarImage;
    BOOL _avatarRequested;
}

- (BOOL)isOpaque {
    return NO;
}

- (void)dealloc {
    if (_avatarImage) {
        CGImageRelease(_avatarImage);
        _avatarImage = NULL;
    }
}

- (void)releaseImages {
    [super releaseImages];
    if (_avatarImage) {
        CGImageRelease(_avatarImage);
        _avatarImage = NULL;
    }
    _avatarRequested = NO;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    _entry = nil;
    _avatarPath = nil;
    _avatarRequested = NO;
    if (_avatarImage) {
        CGImageRelease(_avatarImage);
        _avatarImage = NULL;
    }
}

- (void)loadAvatarAtPath:(nullable NSString *)path {
    BOOL samePath = ((!_avatarPath.length && !path.length) ||
                     (_avatarPath && path && [_avatarPath isEqualToString:path]));
    if (samePath && (_avatarImage != NULL || !path.length)) {
        return;
    }

    if (_avatarImage) {
        CGImageRelease(_avatarImage);
        _avatarImage = NULL;
    }
    _avatarPath = [path copy];
    _avatarRequested = NO;
    if (!path.length) return;

    NSUInteger decodePx = WAThemeMetrics()->avatarDecodePx;
    MCImageCache *cache = [MCImageCache sharedCache];
    CGImageRef cached = [cache cachedImageForPath:path maxPixelSize:decodePx];
    if (cached) {
        _avatarImage = CGImageRetain(cached);
        _avatarRequested = YES;
        return;
    }

    _avatarRequested = YES;
    __weak typeof(self) weakSelf = self;
    NSString *expected = [path copy];
    [cache loadImageAtPath:expected maxPixelSize:decodePx completion:^(CGImageRef _Nullable image) {
        WASwitcherRowView *strongSelf = weakSelf;
        if (!strongSelf || !image) return;
        if (![strongSelf->_avatarPath isEqualToString:expected]) return;
        if (strongSelf->_avatarImage) {
            CGImageRelease(strongSelf->_avatarImage);
        }
        strongSelf->_avatarImage = CGImageRetain(image);
        [strongSelf setNeedsDisplay:YES];
    }];
}

- (void)configureWithEntry:(WASwitcherEntry *)entry {
    _entry = entry;
    [self loadAvatarAtPath:entry.avatarPath];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    if (!_entry) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    if (_avatarPath.length && !_avatarImage && !_avatarRequested) {
        [self loadAvatarAtPath:_avatarPath];
    }

    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *palette = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *textEngine = [WATextMeasureEngine sharedEngine];
    CGRect bounds = self.bounds;

    if (self.selected || self.hovered) {
        CGRect pill = CGRectInset(bounds, 8.0, 2.0);
        WAColorToken fill = self.selected ? palette->accentSubtle : palette->bgSidebarHover;
        if (!self.selected) fill.a = isDark ? 0.45 : 0.55;
        WASwitcherFillPill(ctx, pill, 9.0, fill);
    }

    CGColorRef primaryCG = WAColorCreateCG(palette->textPrimary);
    CGColorRef secondaryCG = WAColorCreateCG(palette->textSecondary);

    if (_entry.kind == WASwitcherEntryKindChat && _entry.chat) {
        WAChat *chat = _entry.chat;
        NSString *title = WASanitizeSingleLine(chat.displayTitle);
        CGRect avatarRect = CGRectMake(16.0, floor((bounds.size.height - 36.0) * 0.5), 36.0, 36.0);
        WADrawAvatar(ctx, _avatarImage, title, chat.jid, chat.isGroup, avatarRect);

        CGFloat textX = CGRectGetMaxX(avatarRect) + 10.0;
        CGFloat rightEdge = bounds.size.width - 16.0;

        NSString *ts = WAFormatChatTimestampMs(chat.lastMessageTimestampMs);
        CGFloat tsW = ts.length ? ceil([textEngine measureSingleLineWidth:ts style:typo->timestamp]) + 2.0 : 0.0;
        if (ts.length && tsW > 0.0) {
            [textEngine drawSingleLineText:ts
                                 inContext:ctx
                                      rect:CGRectMake(rightEdge - tsW, 10.0, tsW, 15.0)
                                     style:typo->timestamp
                                     color:secondaryCG
                                 alignment:NSTextAlignmentRight];
        }

        CGFloat nameW = MAX(0.0, rightEdge - tsW - (tsW > 0.0 ? 8.0 : 0.0) - textX);
        [textEngine drawSingleLineText:title
                             inContext:ctx
                                  rect:CGRectMake(textX, 8.0, nameW, 19.0)
                                 style:typo->chatName
                                 color:primaryCG
                             alignment:NSTextAlignmentLeft];

        CGFloat subRight = rightEdge;
        if (chat.unreadCount > 0) {
            NSString *badge = chat.unreadCount > 99 ? @"99+" : [NSString stringWithFormat:@"%ld", (long)chat.unreadCount];
            CGFloat bw = MAX(18.0, ceil([textEngine measureSingleLineWidth:badge style:typo->pill]) + 10.0);
            CGRect badgeRect = CGRectMake(subRight - bw, 29.0, bw, 18.0);
            WASwitcherFillPill(ctx, badgeRect, 9.0, chat.muted ? palette->unreadBadgeMuted : palette->unreadBadge);
            CGColorRef onAccent = WAColorCreateCG(palette->textOnAccent);
            [textEngine drawSingleLineText:badge
                                 inContext:ctx
                                      rect:CGRectMake(badgeRect.origin.x, badgeRect.origin.y + 2.0, badgeRect.size.width, 14.0)
                                     style:typo->pill
                                     color:onAccent
                                 alignment:NSTextAlignmentCenter];
            CGColorRelease(onAccent);
            subRight -= (bw + 8.0);
        }

        NSString *sub = chat.presenceText.length ? chat.presenceText : (chat.lastMessagePreview ?: @"");
        if (sub.length > 0 && subRight > textX) {
            CGColorRef subCG = chat.presenceText.length ? WAColorCreateCG(palette->textOnline) : CGColorRetain(secondaryCG);
            [textEngine drawSingleLineText:WASanitizeSingleLine(sub)
                                 inContext:ctx
                                      rect:CGRectMake(textX, 29.0, subRight - textX, 17.0)
                                     style:typo->preview
                                     color:subCG
                                 alignment:NSTextAlignmentLeft];
            CGColorRelease(subCG);
        }
    } else if (_entry.kind == WASwitcherEntryKindSearchHit && _entry.hit) {
        WASearchHit *hit = _entry.hit;
        NSString *title = WASanitizeSingleLine(_entry.chatTitle.length ? _entry.chatTitle : hit.chatName);
        CGRect avatarRect = CGRectMake(16.0, floor((bounds.size.height - 32.0) * 0.5), 32.0, 32.0);
        WADrawAvatar(ctx, _avatarImage, title, hit.chatJID, _entry.isGroup, avatarRect);

        CGFloat textX = CGRectGetMaxX(avatarRect) + 10.0;
        CGFloat rightEdge = bounds.size.width - 16.0;

        NSString *tag = @"Message";
        CGFloat tagW = ceil([textEngine measureSingleLineWidth:tag style:typo->pill]) + 12.0;
        CGRect tagRect = CGRectMake(rightEdge - tagW, 9.0, tagW, 18.0);
        WASwitcherFillPill(ctx, tagRect, 9.0, palette->bgReplySurface);
        [textEngine drawSingleLineText:tag
                             inContext:ctx
                                  rect:CGRectMake(tagRect.origin.x, tagRect.origin.y + 2.0, tagRect.size.width, 14.0)
                                 style:typo->pill
                                 color:secondaryCG
                             alignment:NSTextAlignmentCenter];

        CGFloat titleW = MAX(0.0, tagRect.origin.x - 8.0 - textX);
        [textEngine drawSingleLineText:title
                             inContext:ctx
                                  rect:CGRectMake(textX, 8.0, titleW, 18.0)
                                 style:typo->chatName
                                 color:primaryCG
                             alignment:NSTextAlignmentLeft];

        [textEngine drawSingleLineText:WASanitizeSingleLine(hit.snippet)
                             inContext:ctx
                                  rect:CGRectMake(textX, 28.0, MAX(0.0, rightEdge - textX), 16.0)
                                 style:typo->preview
                                 color:secondaryCG
                             alignment:NSTextAlignmentLeft];
    }

    CGColorRelease(primaryCG);
    CGColorRelease(secondaryCG);
}

@end

#pragma mark - WASwitcherCardContentView

@interface WASwitcherCardContentView : NSView
@property (nonatomic) BOOL emptyState;
@end

@implementation WASwitcherCardContentView

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const WAColorPalette *palette = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    CGColorRef sep = WAColorCreateCG(palette->separator);
    CGContextSetFillColorWithColor(ctx, sep);
    CGContextFillRect(ctx, CGRectMake(0.0, kWASwitcherSearchHeaderHeight - 0.5, self.bounds.size.width, 0.5));
    CGColorRelease(sep);

    if (_emptyState) {
        CGFloat areaH = MAX(0.0, self.bounds.size.height - kWASwitcherSearchHeaderHeight);
        if (areaH >= 24.0) {
            const WATypographyScale *typo = WAThemeTypography();
            CGColorRef mutedCG = WAColorCreateCG(palette->textMuted);
            CGRect labelRect = CGRectMake(16.0,
                                          kWASwitcherSearchHeaderHeight + floor((areaH - typo->preview.lineHeight) * 0.5),
                                          MAX(0.0, self.bounds.size.width - 32.0),
                                          typo->preview.lineHeight);
            [[WATextMeasureEngine sharedEngine] drawSingleLineText:@"No matching chats or messages"
                                                         inContext:ctx
                                                              rect:labelRect
                                                             style:typo->preview
                                                             color:mutedCG
                                                         alignment:NSTextAlignmentCenter];
            CGColorRelease(mutedCG);
        }
    }
}

@end

#pragma mark - WAQuickSwitcherOverlay

@interface WAQuickSwitcherOverlay () <MCVirtualListDataSource>
@end

@implementation WAQuickSwitcherOverlay {
    WAStore *_store;
    NSView *_cardHost;
    WASwitcherCardContentView *_cardContent;
    WASearchField *_searchField;
    MCVirtualListView *_listView;

    BOOL _isOpen;
    NSString *_query;
    NSArray<WAChat *> *_filteredChats;
    NSArray<WASearchHit *> *_searchHits;
    NSMutableArray<WASwitcherEntry *> *_entries;
    NSInteger _selectedIndex;
}

@synthesize searchField = _searchField;
@synthesize listView = _listView;
@synthesize isOpen = _isOpen;
@synthesize filteredChats = _filteredChats;
@synthesize selectedIndex = _selectedIndex;

- (BOOL)isPresented {
    return _isOpen;
}

- (instancetype)initWithFrame:(NSRect)frame {
    return [self initWithFrame:frame store:nil navigator:nil];
}

- (instancetype)initWithFrame:(NSRect)frame
                        store:(nullable WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.clipsToBounds = YES;
    _store = store;
    _navigator = navigator;
    _isOpen = NO;
    _query = @"";
    _filteredChats = @[];
    _searchHits = @[];
    _entries = [NSMutableArray new];
    _selectedIndex = -1;
    self.hidden = YES;
    [self _syncScrimColor];

    _cardContent = [[WASwitcherCardContentView alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWASwitcherCardWidth, 240.0)];
    _cardHost = MCCreateGlassSurface(_cardContent.frame, 16.0, MCGlassSurfaceRegular, _cardContent);
    [self addSubview:_cardHost];

    __weak typeof(self) weakSelf = self;

    _searchField = [[WASearchField alloc] initWithFrame:NSZeroRect];
    _searchField.placeholder = @"Jump to chat or search messages...";
    _searchField.keyCapLabel = @"Esc";
    _searchField.showKeyCap = YES;
    _searchField.hostedInGlass = YES;
    _searchField.onTextChange = ^(NSString *text) {
        WAQuickSwitcherOverlay *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_isOpen) return;
        strongSelf->_query = [text ?: @"" copy];
        [strongSelf refreshResults];
    };
    _searchField.onEscape = ^{
        [weakSelf dismiss];
    };
    _searchField.onKeyCapPress = ^{
        [weakSelf dismiss];
    };
    _searchField.onSubmit = ^(NSString *text) {
        WAQuickSwitcherOverlay *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf activateCurrentSelection];
    };
    [_cardContent addSubview:_searchField];

    _listView = [[MCVirtualListView alloc] initWithFrame:NSZeroRect];
    _listView.dataSource = self;
    _listView.overscan = 120.0;
    _listView.maxPoolSize = 8;
    _listView.topInset = 6.0;
    _listView.bottomInset = 6.0;
    [_cardContent addSubview:_listView];

    [self layoutSubcomponents];
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)isOpaque {
    return NO;
}

- (BOOL)wantsUpdateLayer {
    return YES;
}

- (void)_syncScrimColor {
    if (!self.layer) return;
    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    CGColorRef scrim = WAColorCreateCG(WAColorHex(0x000000, isDark ? 0.36 : 0.18));
    self.layer.backgroundColor = scrim;
    CGColorRelease(scrim);
}

- (void)updateLayer {
    [self _syncScrimColor];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self _syncScrimColor];
}

- (void)layout {
    [super layout];
    [self layoutSubcomponents];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self layoutSubcomponents];
}

- (void)layoutSubcomponents {
    CGRect bounds = self.bounds;
    CGFloat cardW = MIN(kWASwitcherCardWidth, MAX(280.0, bounds.size.width - 40.0));

    CGFloat rowsH = 0.0;
    for (WASwitcherEntry *entry in _entries) {
        rowsH += entry.rowHeight;
    }
    CGFloat listH = _entries.count > 0 ? (rowsH + 12.0) : 54.0;
    CGFloat cardH = MIN(kWASwitcherCardMaxHeight, kWASwitcherSearchHeaderHeight + listH);
    cardH = MIN(cardH, MAX(120.0, bounds.size.height - 64.0));

    CGFloat cardX = floor((bounds.size.width - cardW) * 0.5);
    CGFloat cardY = floor(MAX(56.0, (bounds.size.height - cardH) * 0.30));

    _cardHost.frame = CGRectMake(cardX, cardY, cardW, cardH);
    _cardContent.frame = CGRectMake(0.0, 0.0, cardW, cardH);
    _searchField.frame = CGRectMake(12.0, 11.0, cardW - 24.0, 34.0);
    _listView.frame = CGRectMake(0.0, kWASwitcherSearchHeaderHeight, cardW, MAX(0.0, cardH - kWASwitcherSearchHeaderHeight));
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _syncScrimColor];
    [_cardContent setNeedsDisplay:YES];
    [_searchField setNeedsDisplay:YES];
    [_listView reloadData];
}

- (void)mouseDown:(NSEvent *)event {
    if (!_isOpen) {
        [super mouseDown:event];
        return;
    }
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(pt, _cardHost.frame)) {
        [self dismiss];
    }
}

- (void)rightMouseDown:(NSEvent *)event {
    if (!_isOpen) {
        [super rightMouseDown:event];
    }
}

- (void)scrollWheel:(NSEvent *)event {
    if (!_isOpen) {
        [super scrollWheel:event];
        return;
    }
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(pt, _cardHost.frame)) {
        [super scrollWheel:event];
    }
}

- (void)keyDown:(NSEvent *)event {
    if (![self handleKeyEvent:event]) {
        [super keyDown:event];
    }
}

#pragma mark - Results & Selection

- (void)refreshResults {
    NSString *trimmed = [_query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray<WAChat *> *allChats = _store
        ? [_store filteredChatsForFilter:WAChatFilterAll query:trimmed.length ? trimmed : nil]
        : @[];
    if (allChats.count > kWASwitcherMaxChats) {
        _filteredChats = [allChats subarrayWithRange:NSMakeRange(0, kWASwitcherMaxChats)];
    } else {
        _filteredChats = [allChats copy] ?: @[];
    }

    _searchHits = (_store && trimmed.length >= 2)
        ? [_store searchMessagesFTS:trimmed limit:kWASwitcherMaxHits]
        : @[];

    [_entries removeAllObjects];

    NSMutableDictionary<NSString *, WAChat *> *chatByJID = nil;
    if (_searchHits.count > 0) {
        chatByJID = [NSMutableDictionary dictionaryWithCapacity:_filteredChats.count + _searchHits.count];
    }
    for (WAChat *c in _filteredChats) {
        [_entries addObject:[WASwitcherEntry entryWithChat:c]];
        if (chatByJID && c.jid.length) {
            chatByJID[c.jid] = c;
        }
    }

    // Pre-resolve chat title, avatarPath, and group flag once so viewForRowAtIndex: never queries SQLite.
    for (WASearchHit *h in _searchHits) {
        WAChat *resolved = chatByJID[h.chatJID];
        if (!resolved && _store && h.chatJID.length) {
            resolved = [_store chatWithJID:h.chatJID];
            if (resolved) chatByJID[h.chatJID] = resolved;
        }
        [_entries addObject:[WASwitcherEntry entryWithSearchHit:h
                                                      chatTitle:resolved ? resolved.displayTitle : h.chatName
                                                     avatarPath:resolved.avatarPath
                                                        isGroup:(resolved ? resolved.isGroup : WAIsGroupJID(h.chatJID))]];
    }

    _cardContent.emptyState = (_entries.count == 0);
    _selectedIndex = (_entries.count > 0) ? 0 : -1;
    [self layoutSubcomponents];
    [_listView reloadData];
    [_listView syncSelectedIndexWithoutCallback:_selectedIndex];
    [_cardContent setNeedsDisplay:YES];
}

- (void)moveSelectionByDelta:(NSInteger)delta {
    NSInteger count = (NSInteger)_entries.count;
    if (count <= 0) {
        _selectedIndex = -1;
        [_listView syncSelectedIndexWithoutCallback:-1];
        return;
    }
    if (_selectedIndex < 0 || _selectedIndex >= count) {
        _selectedIndex = (delta >= 0) ? 0 : (count - 1);
    } else {
        _selectedIndex = (_selectedIndex + delta + count) % count;
    }
    [_listView syncSelectedIndexWithoutCallback:_selectedIndex];
    [_listView revealIndex:(NSUInteger)_selectedIndex];
}

- (void)activateIndex:(NSInteger)index {
    if (!_isOpen) return;
    if (index < 0 || (NSUInteger)index >= _entries.count) return;
    WASwitcherEntry *entry = _entries[(NSUInteger)index];
    [self dismiss];
    if (entry.kind == WASwitcherEntryKindChat && entry.chat) {
        [self.navigator selectChatWithJID:entry.chat.jid];
    } else if (entry.kind == WASwitcherEntryKindSearchHit && entry.hit) {
        if (self.onSelectSearchHit) {
            self.onSelectSearchHit(entry.hit);
        } else {
            [self.navigator selectChatWithJID:entry.hit.chatJID];
        }
    }
}

- (void)activateCurrentSelection {
    if (_selectedIndex >= 0 && (NSUInteger)_selectedIndex < _entries.count) {
        [self activateIndex:_selectedIndex];
    } else if (_entries.count > 0) {
        [self activateIndex:0];
    }
}

#pragma mark - Public API

- (void)openWithStore:(WAStore *)store navigator:(nullable id<WANavigator>)navigator {
    _store = store;
    if (navigator) {
        self.navigator = navigator;
    }
    [self present];
}

- (void)present {
    _isOpen = YES;
    self.hidden = NO;
    _query = @"";
    _searchField.text = @"";
    [self _syncScrimColor];
    [self refreshResults];
    [_searchField focusSelectingAll:YES];
}

- (void)dismiss {
    BOOL wasOpen = _isOpen;
    _isOpen = NO;
    self.hidden = YES;
    [_searchField clearAndResign:YES];
    [_listView releaseRowResources];
    if (wasOpen && self.onDismiss) {
        self.onDismiss();
    }
}

- (void)releaseRowResources {
    [_listView releaseRowResources];
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    if (!_isOpen || !event) return NO;

    NSEventModifierFlags mods = MCEffectiveModifiers(event);
    NSString *chars = event.charactersIgnoringModifiers ?: @"";
    NSString *lower = chars.lowercaseString;
    unichar ch = chars.length ? [chars characterAtIndex:0] : 0;
    unsigned short keyCode = event.keyCode;

    // Escape -> dismiss
    if (keyCode == 53 || ch == 27) {
        [self dismiss];
        return YES;
    }

    // DownArrow or Ctrl+N -> move selection down (wrapping)
    if ((mods == 0 && (ch == NSDownArrowFunctionKey || keyCode == 125)) ||
        (mods == NSEventModifierFlagControl && ([lower isEqualToString:@"n"] || keyCode == 45))) {
        [self moveSelectionByDelta:1];
        return YES;
    }

    // UpArrow or Ctrl+P -> move selection up (wrapping)
    if ((mods == 0 && (ch == NSUpArrowFunctionKey || keyCode == 126)) ||
        (mods == NSEventModifierFlagControl && ([lower isEqualToString:@"p"] || keyCode == 35))) {
        [self moveSelectionByDelta:-1];
        return YES;
    }

    // Return / Enter -> activate selected item & dismiss
    if (mods == 0 && (keyCode == 36 || keyCode == 76 || ch == '\r' || ch == '\n')) {
        [self activateCurrentSelection];
        return YES;
    }

    return NO;
}

#pragma mark - MCVirtualListDataSource

- (NSUInteger)numberOfRowsInListView:(MCVirtualListView *)listView {
    return _entries.count;
}

- (NSString *)listView:(MCVirtualListView *)listView keyForRowAtIndex:(NSUInteger)index {
    return (index < _entries.count) ? _entries[index].rowKey : @"";
}

- (CGFloat)listView:(MCVirtualListView *)listView heightForRowAtIndex:(NSUInteger)index width:(CGFloat)width {
    return (index < _entries.count) ? _entries[index].rowHeight : kWASwitcherChatRowHeight;
}

- (MCVirtualListRowView *)listView:(MCVirtualListView *)listView
                 viewForRowAtIndex:(NSUInteger)index
                        reusedView:(nullable MCVirtualListRowView *)reusedView {
    WASwitcherRowView *row = [reusedView isKindOfClass:[WASwitcherRowView class]]
        ? (WASwitcherRowView *)reusedView
        : [[WASwitcherRowView alloc] initWithFrame:NSZeroRect];
    if (index >= _entries.count) return row;

    [row configureWithEntry:_entries[index]];
    return row;
}

- (void)listView:(MCVirtualListView *)listView didSelectIndex:(NSUInteger)index {
    _selectedIndex = (NSInteger)index;
    [self activateIndex:_selectedIndex];
}

- (void)listView:(MCVirtualListView *)listView didActivateIndex:(NSUInteger)index {
    _selectedIndex = (NSInteger)index;
    [self activateIndex:_selectedIndex];
}

@end
