// Floating Liquid Glass modal sheets for New Chat (contacts + direct phone) and Forward Message.
#import "ui/sheets.h"

#import <QuartzCore/QuartzCore.h>

#import "mc_image.h"
#import "mc_list.h"
#import "mc_view.h"
#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/search_field.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

static const CGFloat kWASheetCardWidth = 460.0;
static const CGFloat kWASheetCardMaxHeight = 460.0;
static const CGFloat kWASheetHeaderHeight = 46.0;
static const CGFloat kWASheetSearchHeight = 50.0;
static const CGFloat kWASheetPreviewHeight = 44.0;
static const CGFloat kWASheetRowHeight = 54.0;

static NSString * _Nullable WANormalizePhoneCandidate(NSString *raw) {
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length < 6) return nil;
    NSMutableString *digits = [NSMutableString stringWithCapacity:trimmed.length];
    for (NSUInteger i = 0; i < trimmed.length; i++) {
        unichar c = [trimmed characterAtIndex:i];
        if (c >= '0' && c <= '9') [digits appendFormat:@"%C", c];
        else if ((c == '+' && i == 0) || c == ' ' || c == '-' || c == '(' || c == ')' || c == '.') continue;
        else return nil;
    }
    return (digits.length >= 6 && digits.length <= 15) ? digits : nil;
}

#pragma mark - Shared Sheet Model, Leaf Views & Modal Scaffold

@interface WASheetEntry : NSObject
@property (nonatomic, copy) NSString *rowKey, *title;
@property (nonatomic, copy, nullable) NSString *subtitle, *jid, *phoneAction, *avatarPath;
@property (nonatomic) BOOL isGroup;
@end

@implementation WASheetEntry
@end

@interface WASheetHeaderView : MCDrawnView
@property (nonatomic, copy) NSString *titleText;
@property (nonatomic, copy, nullable) void (^onClose)(void);
@end

@implementation WASheetHeaderView {
    WAButton *_closeButton;
}

- (instancetype)initWithFrame:(NSRect)frame title:(NSString *)title {
    if (!(self = [super initWithFrame:frame])) return nil;
    _titleText = [title copy];
    _closeButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, 26.0, 26.0)
                                             title:nil icon:WAIconClose hasIcon:YES style:WAButtonStyleIcon];
    _closeButton.accessibilityTitle = @"Close";
    __weak typeof(self) weakSelf = self;
    _closeButton.onPress = ^{ WASheetHeaderView *s = weakSelf; if (s && s.onClose) s.onClose(); };
    [self addSubview:_closeButton];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }
- (void)layout { [super layout]; _closeButton.frame = CGRectMake(MAX(8.0, self.bounds.size.width - 38.0), floor((self.bounds.size.height - 26.0) * 0.5), 26.0, 26.0); }
- (void)setFrameSize:(NSSize)sz { [super setFrameSize:sz]; _closeButton.frame = CGRectMake(MAX(8.0, self.bounds.size.width - 38.0), floor((self.bounds.size.height - 26.0) * 0.5), 26.0, 26.0); }

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    CGRect b = self.bounds;

    CGColorRef primary = WAColorCreateCG(pal->textPrimary), sep = WAColorCreateCG(pal->separator);
    [[WATextMeasureEngine sharedEngine] drawSingleLineText:_titleText ?: @"" inContext:ctx
                                                      rect:CGRectMake(16.0, floor((b.size.height - typo->headerTitle.lineHeight) * 0.5),
                                                                      MAX(0.0, b.size.width - 62.0), typo->headerTitle.lineHeight)
                                                     style:typo->headerTitle color:primary alignment:NSTextAlignmentLeft];
    CGContextSetFillColorWithColor(ctx, sep);
    CGContextFillRect(ctx, CGRectMake(0.0, b.size.height - 0.5, b.size.width, 0.5));
    CGColorRelease(primary); CGColorRelease(sep);
}
@end

@interface WASheetPreviewView : MCDrawnView
@property (nonatomic, copy, nullable) NSString *previewText;
@end

@implementation WASheetPreviewView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    CGRect pill = CGRectMake(12.0, 6.0, MAX(0.0, self.bounds.size.width - 24.0), MAX(0.0, self.bounds.size.height - 10.0));

    CGColorRef bg = WAColorCreateCG(pal->bgReplySurface), acc = WAColorCreateCG(pal->accent), sec = WAColorCreateCG(pal->textSecondary);
    MCFillRoundedRect(ctx, pill, 8.0, bg);
    WADrawIcon(ctx, WAIconForward, CGRectMake(pill.origin.x + 10.0, pill.origin.y + floor((pill.size.height - 14.0) * 0.5), 14.0, 14.0), acc);
    [[WATextMeasureEngine sharedEngine] drawSingleLineText:_previewText ?: @"Message" inContext:ctx
                                                      rect:CGRectMake(pill.origin.x + 30.0, pill.origin.y + floor((pill.size.height - typo->preview.lineHeight) * 0.5),
                                                                      MAX(0.0, pill.size.width - 40.0), typo->preview.lineHeight)
                                                     style:typo->preview color:sec alignment:NSTextAlignmentLeft];
    CGColorRelease(bg); CGColorRelease(acc); CGColorRelease(sec);
}
@end

@interface WASheetEmptyView : MCDrawnView
@property (nonatomic, copy) NSString *messageText;
@end

@implementation WASheetEmptyView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    CGColorRef muted = WAColorCreateCG(pal->textMuted);
    [[WATextMeasureEngine sharedEngine] drawSingleLineText:_messageText ?: @"No results" inContext:ctx
                                                      rect:CGRectMake(16.0, floor((self.bounds.size.height - typo->preview.lineHeight) * 0.5),
                                                                      MAX(0.0, self.bounds.size.width - 32.0), typo->preview.lineHeight)
                                                     style:typo->preview color:muted alignment:NSTextAlignmentCenter];
    CGColorRelease(muted);
}
@end

@interface WASheetCardContentView : NSView
@end
@implementation WASheetCardContentView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
@end

@interface WASheetRowView : MCVirtualListRowView
- (void)configureWithEntry:(WASheetEntry *)entry;
@end

@implementation WASheetRowView {
    WASheetEntry *_entry;
    NSString *_avatarPath;
    CGImageRef _avatarImage;
    BOOL _avatarRequested;
}

- (BOOL)isOpaque { return NO; }
- (void)dealloc { if (_avatarImage) { CGImageRelease(_avatarImage); _avatarImage = NULL; } }
- (void)releaseImages { [super releaseImages]; if (_avatarImage) { CGImageRelease(_avatarImage); _avatarImage = NULL; } _avatarRequested = NO; }

- (void)prepareForReuse {
    [super prepareForReuse];
    _entry = nil; _avatarPath = nil; _avatarRequested = NO;
    if (_avatarImage) { CGImageRelease(_avatarImage); _avatarImage = NULL; }
}

- (void)_loadAvatarAtPath:(nullable NSString *)path {
    BOOL same = ((!_avatarPath.length && !path.length) || (_avatarPath && path && [_avatarPath isEqualToString:path]));
    if (same && (_avatarImage != NULL || !path.length)) return;
    if (_avatarImage) { CGImageRelease(_avatarImage); _avatarImage = NULL; }
    _avatarPath = [path copy]; _avatarRequested = NO;
    if (!path.length) return;

    NSUInteger px = WAThemeMetrics()->avatarDecodePx;
    MCImageCache *cache = [MCImageCache sharedCache];
    CGImageRef cached = [cache cachedImageForPath:path maxPixelSize:px];
    if (cached) { _avatarImage = CGImageRetain(cached); _avatarRequested = YES; return; }
    _avatarRequested = YES;
    NSString *expected = [path copy];
    __weak typeof(self) weakSelf = self;
    [cache loadImageAtPath:expected maxPixelSize:px completion:^(CGImageRef _Nullable img) {
        WASheetRowView *s = weakSelf;
        if (!s || !img || ![s->_avatarPath isEqualToString:expected]) return;
        if (s->_avatarImage) CGImageRelease(s->_avatarImage);
        s->_avatarImage = CGImageRetain(img);
        [s setNeedsDisplay:YES];
    }];
}

- (void)configureWithEntry:(WASheetEntry *)entry { _entry = entry; [self _loadAvatarAtPath:entry.avatarPath]; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    if (!_entry) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    if (_avatarPath.length && !_avatarImage && !_avatarRequested) [self _loadAvatarAtPath:_avatarPath];

    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;

    if (self.selected || self.hovered) {
        CGColorRef bg = WAColorCreateCG(self.selected ? pal->accentSubtle : pal->bgHoverAction);
        MCFillRoundedRect(ctx, CGRectInset(b, 8.0, 2.0), 9.0, bg);
        CGColorRelease(bg);
    }

    CGRect avRect = CGRectMake(16.0, floor((b.size.height - 36.0) * 0.5), 36.0, 36.0);
    if (_entry.phoneAction.length > 0) {
        CGColorRef accBg = WAColorCreateCG(pal->accent), fg = WAColorCreateCG(pal->textOnAccent);
        CGContextSetFillColorWithColor(ctx, accBg);
        CGContextFillEllipseInRect(ctx, avRect);
        WADrawIcon(ctx, WAIconNewChat, CGRectInset(avRect, 9.0, 9.0), fg);
        CGColorRelease(accBg); CGColorRelease(fg);
    } else {
        WADrawAvatar(ctx, _avatarImage, _entry.title, _entry.jid, _entry.isGroup, avRect);
    }

    CGFloat tx = CGRectGetMaxX(avRect) + 10.0, tw = MAX(0.0, b.size.width - tx - 16.0);
    CGColorRef primary = WAColorCreateCG(pal->textPrimary), sec = WAColorCreateCG(pal->textSecondary);
    [eng drawSingleLineText:_entry.title inContext:ctx rect:CGRectMake(tx, _entry.subtitle.length ? 9.0 : 17.0, tw, 19.0)
                      style:typo->chatName color:primary alignment:NSTextAlignmentLeft];
    if (_entry.subtitle.length > 0) {
        [eng drawSingleLineText:_entry.subtitle inContext:ctx rect:CGRectMake(tx, 29.0, tw, 16.0)
                          style:typo->preview color:sec alignment:NSTextAlignmentLeft];
    }
    CGColorRelease(primary); CGColorRelease(sec);
}

@end

// Reusable modal sheet scaffold shared by WANewChatOverlay and WAForwardOverlay.
@interface WASheetModalScaffold : NSObject <MCVirtualListDataSource>
@property (nonatomic, readonly) NSView *cardHost;
@property (nonatomic, readonly) WASheetPreviewView * _Nullable previewView;
@property (nonatomic, copy) NSString *query;
@property (nonatomic, copy) NSArray<WASheetEntry *> *entries;
@property (nonatomic, copy, nullable) void (^onQueryChange)(NSString *query);
@property (nonatomic, copy, nullable) void (^onActivateEntry)(WASheetEntry *entry);
@property (nonatomic, copy, nullable) void (^onDismissRequest)(void);

- (instancetype)initInOverlay:(NSView *)overlay title:(NSString *)title placeholder:(NSString *)placeholder emptyMessage:(NSString *)emptyMsg showPreview:(BOOL)showPreview;
- (void)layoutInBounds:(CGRect)bounds;
- (void)syncAppearance;
- (void)resetAndFocus;
- (void)cleanupOnDismiss;
- (BOOL)handleKeyEvent:(NSEvent *)event;
@end

@implementation WASheetModalScaffold {
    WASheetCardContentView *_cardContent;
    WASheetHeaderView *_headerView;
    WASearchField *_searchField;
    MCVirtualListView *_listView;
    WASheetEmptyView *_emptyView;
    NSInteger _selectedIndex;
}

- (instancetype)initInOverlay:(NSView *)overlay title:(NSString *)title placeholder:(NSString *)placeholder emptyMessage:(NSString *)emptyMsg showPreview:(BOOL)showPreview {
    if (!(self = [super init])) return nil;
    _query = @""; _entries = @[]; _selectedIndex = -1;

    _cardContent = [[WASheetCardContentView alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWASheetCardWidth, 320.0)];
    _cardHost = MCCreateGlassSurface(_cardContent.frame, 16.0, MCGlassSurfaceRegular, _cardContent);
    [overlay addSubview:_cardHost];

    __weak typeof(self) weakSelf = self;
    _headerView = [[WASheetHeaderView alloc] initWithFrame:NSZeroRect title:title];
    _headerView.onClose = ^{ WASheetModalScaffold *s = weakSelf; if (s && s.onDismissRequest) s.onDismissRequest(); };
    [_cardContent addSubview:_headerView];

    if (showPreview) {
        _previewView = [[WASheetPreviewView alloc] initWithFrame:NSZeroRect];
        [_cardContent addSubview:_previewView];
    }

    _searchField = [[WASearchField alloc] initWithFrame:NSZeroRect];
    _searchField.placeholder = placeholder; _searchField.keyCapLabel = @"Esc";
    _searchField.showKeyCap = YES; _searchField.hostedInGlass = YES;
    _searchField.onTextChange = ^(NSString *text) {
        WASheetModalScaffold *s = weakSelf;
        if (!s) return;
        s->_query = [text ?: @"" copy];
        if (s.onQueryChange) s.onQueryChange(s->_query);
    };
    _searchField.onEscape = ^{ WASheetModalScaffold *s = weakSelf; if (s && s.onDismissRequest) s.onDismissRequest(); };
    _searchField.onKeyCapPress = _searchField.onEscape;
    _searchField.onSubmit = ^(NSString *text) { [weakSelf _activateSelected]; };
    [_cardContent addSubview:_searchField];

    _listView = [[MCVirtualListView alloc] initWithFrame:NSZeroRect];
    _listView.dataSource = self; _listView.fixedRowHeight = kWASheetRowHeight;
    _listView.overscan = 120.0; _listView.maxPoolSize = 8;
    _listView.topInset = 4.0; _listView.bottomInset = 6.0;
    [_cardContent addSubview:_listView];

    _emptyView = [[WASheetEmptyView alloc] initWithFrame:NSZeroRect];
    _emptyView.messageText = emptyMsg; _emptyView.hidden = YES;
    [_cardContent addSubview:_emptyView];
    return self;
}

- (void)setEntries:(NSArray<WASheetEntry *> *)entries {
    _entries = [entries ?: @[] copy];
    _selectedIndex = (_entries.count > 0) ? 0 : -1;
    _emptyView.hidden = (_entries.count > 0);
    _listView.hidden = (_entries.count == 0);
    [_listView reloadData];
    [_listView syncSelectedIndexWithoutCallback:_selectedIndex];
}

- (void)layoutInBounds:(CGRect)b {
    CGFloat cardW = MIN(kWASheetCardWidth, MAX(280.0, b.size.width - 40.0));
    CGFloat previewH = _previewView ? kWASheetPreviewHeight : 0.0;
    CGFloat topChrome = kWASheetHeaderHeight + previewH + kWASheetSearchHeight;
    CGFloat rowsH = (_entries.count > 0) ? ((CGFloat)_entries.count * kWASheetRowHeight + 12.0) : 64.0;
    CGFloat cardH = MIN(MIN(kWASheetCardMaxHeight, topChrome + rowsH), MAX(180.0, b.size.height - 64.0));

    _cardHost.frame = CGRectMake(floor((b.size.width - cardW) * 0.5), floor(MAX(52.0, (b.size.height - cardH) * 0.27)), cardW, cardH);
    _cardContent.frame = CGRectMake(0.0, 0.0, cardW, cardH);
    _headerView.frame = CGRectMake(0.0, 0.0, cardW, kWASheetHeaderHeight);
    if (_previewView) _previewView.frame = CGRectMake(0.0, kWASheetHeaderHeight, cardW, previewH);
    _searchField.frame = CGRectMake(12.0, kWASheetHeaderHeight + previewH + 8.0, cardW - 24.0, 34.0);
    _listView.frame = _emptyView.frame = CGRectMake(0.0, topChrome, cardW, MAX(0.0, cardH - topChrome));
}

- (void)syncAppearance {
    [_headerView setNeedsDisplay:YES]; [_previewView setNeedsDisplay:YES];
    [_searchField setNeedsDisplay:YES]; [_emptyView setNeedsDisplay:YES];
    [_listView reloadData];
}

- (void)resetAndFocus { _query = @""; _searchField.text = @""; [_searchField focusSelectingAll:YES]; }
- (void)cleanupOnDismiss { [_searchField clearAndResign:YES]; [_listView releaseRowResources]; }

- (void)_activateSelected {
    if (_entries.count == 0) return;
    NSInteger idx = (_selectedIndex >= 0 && (NSUInteger)_selectedIndex < _entries.count) ? _selectedIndex : 0;
    if (self.onActivateEntry) self.onActivateEntry(_entries[(NSUInteger)idx]);
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    if (!event) return NO;
    NSEventModifierFlags mods = MCEffectiveModifiers(event);
    NSString *chars = event.charactersIgnoringModifiers ?: @"";
    NSString *lower = chars.lowercaseString;
    unichar ch = chars.length ? [chars characterAtIndex:0] : 0;
    unsigned short kc = event.keyCode;

    if (kc == 53 || ch == 27) { if (self.onDismissRequest) self.onDismissRequest(); return YES; }
    NSInteger count = (NSInteger)_entries.count;
    if ((mods == 0 && (ch == NSDownArrowFunctionKey || kc == 125)) || (mods == NSEventModifierFlagControl && ([lower isEqualToString:@"n"] || kc == 45))) {
        if (count > 0) { _selectedIndex = (_selectedIndex < 0) ? 0 : ((_selectedIndex + 1) % count); [_listView syncSelectedIndexWithoutCallback:_selectedIndex]; [_listView revealIndex:(NSUInteger)_selectedIndex]; }
        return YES;
    }
    if ((mods == 0 && (ch == NSUpArrowFunctionKey || kc == 126)) || (mods == NSEventModifierFlagControl && ([lower isEqualToString:@"p"] || kc == 35))) {
        if (count > 0) { _selectedIndex = (_selectedIndex <= 0) ? (count - 1) : (_selectedIndex - 1); [_listView syncSelectedIndexWithoutCallback:_selectedIndex]; [_listView revealIndex:(NSUInteger)_selectedIndex]; }
        return YES;
    }
    if (mods == 0 && (kc == 36 || kc == 76 || ch == '\r' || ch == '\n')) { [self _activateSelected]; return YES; }
    return NO;
}

- (NSUInteger)numberOfRowsInListView:(MCVirtualListView *)lv { return _entries.count; }
- (NSString *)listView:(MCVirtualListView *)lv keyForRowAtIndex:(NSUInteger)i { return (i < _entries.count) ? _entries[i].rowKey : @""; }
- (MCVirtualListRowView *)listView:(MCVirtualListView *)lv viewForRowAtIndex:(NSUInteger)i reusedView:(nullable MCVirtualListRowView *)r {
    WASheetRowView *row = [r isKindOfClass:[WASheetRowView class]] ? (WASheetRowView *)r : [[WASheetRowView alloc] initWithFrame:NSZeroRect];
    if (i < _entries.count) [row configureWithEntry:_entries[i]];
    return row;
}
- (void)listView:(MCVirtualListView *)lv didSelectIndex:(NSUInteger)i {
    _selectedIndex = (NSInteger)i;
    if (i < _entries.count && self.onActivateEntry) self.onActivateEntry(_entries[i]);
}

@end

static void WASheetSyncScrimLayer(NSView *overlay) {
    if (!overlay.layer) return;
    BOOL isDark = MCAppearanceIsDark(overlay.effectiveAppearance);
    CGColorRef scrim = WAColorCreateCG(WAColorHex(0x000000, isDark ? 0.38 : 0.20));
    overlay.layer.backgroundColor = scrim;
    CGColorRelease(scrim);
}

#pragma mark - WANewChatOverlay

@implementation WANewChatOverlay {
    WAStore *_store;
    BOOL _visible;
    WASheetModalScaffold *_scaffold;
}

@synthesize visible = _visible;

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES; self.clipsToBounds = YES; self.hidden = YES;

    __weak typeof(self) weakSelf = self;
    _scaffold = [[WASheetModalScaffold alloc] initInOverlay:self title:@"New Chat"
                                                placeholder:@"Search contacts or enter phone number..."
                                               emptyMessage:@"Type a name or phone number" showPreview:NO];
    _scaffold.onQueryChange = ^(NSString *q) { [weakSelf reloadContacts]; };
    _scaffold.onDismissRequest = ^{ [weakSelf dismiss]; };
    _scaffold.onActivateEntry = ^(WASheetEntry *e) {
        WANewChatOverlay *s = weakSelf;
        if (!s || !s->_visible) return;
        [s dismiss];
        if (e.phoneAction.length > 0) {
            if ([s.navigator respondsToSelector:@selector(startChatWithPhone:)]) [s.navigator startChatWithPhone:e.phoneAction];
        } else if (e.jid.length > 0) {
            [s.navigator selectChatWithJID:e.jid];
        }
    };
    WASheetSyncScrimLayer(self);
    [_scaffold layoutInBounds:self.bounds];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer { WASheetSyncScrimLayer(self); }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; WASheetSyncScrimLayer(self); }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; WASheetSyncScrimLayer(self); [_scaffold syncAppearance]; }
- (void)layout { [super layout]; [_scaffold layoutInBounds:self.bounds]; }
- (void)setFrameSize:(NSSize)sz { [super setFrameSize:sz]; [_scaffold layoutInBounds:self.bounds]; }

- (void)showWithStore:(WAStore *)store {
    _store = store; _visible = YES; self.hidden = NO;
    WASheetSyncScrimLayer(self);
    [_scaffold resetAndFocus];
    [self reloadContacts];
}

- (void)reloadContacts {
    NSMutableArray<WASheetEntry *> *list = [NSMutableArray array];
    NSString *trimmed = [_scaffold.query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *needle = trimmed.lowercaseString;

    NSString *phoneDigits = WANormalizePhoneCandidate(trimmed);
    if (phoneDigits.length > 0) {
        WASheetEntry *p = [WASheetEntry new];
        p.rowKey = [NSString stringWithFormat:@"phone:%@", phoneDigits];
        p.phoneAction = phoneDigits;
        p.title = [NSString stringWithFormat:@"Start chat with %@", trimmed];
        p.subtitle = @"Message phone number on WhatsApp";
        [list addObject:p];
    }

    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (WAContactItem *c in _store.contacts) {
        if (!c.jid.length || [seen containsObject:c.jid]) continue;
        NSString *name = c.name.length ? c.name : (c.phone.length ? c.phone : (WAFormatPhoneFromJID(c.jid) ?: c.jid));
        NSString *phone = c.phone.length ? c.phone : WAFormatPhoneFromJID(c.jid);
        if (needle.length > 0 && ![name.lowercaseString containsString:needle] && ![c.jid.lowercaseString containsString:needle] &&
            !(phone.length && [phone.lowercaseString containsString:needle])) continue;
        [seen addObject:c.jid];
        WASheetEntry *e = [WASheetEntry new];
        e.rowKey = [NSString stringWithFormat:@"contact:%@", c.jid]; e.jid = c.jid; e.title = name;
        e.subtitle = (phone.length && ![phone isEqualToString:name]) ? phone : nil;
        e.avatarPath = [_store avatarPathForJID:c.jid];
        [list addObject:e];
    }
    for (WAChat *chat in _store.chats) {
        if (chat.isGroup || !chat.jid.length || [seen containsObject:chat.jid]) continue;
        NSString *name = WASanitizeSingleLine(chat.displayTitle);
        NSString *phone = chat.phoneNumber.length ? chat.phoneNumber : WAFormatPhoneFromJID(chat.jid);
        if (needle.length > 0 && ![name.lowercaseString containsString:needle] && ![chat.jid.lowercaseString containsString:needle] &&
            !(phone.length && [phone.lowercaseString containsString:needle])) continue;
        [seen addObject:chat.jid];
        WASheetEntry *e = [WASheetEntry new];
        e.rowKey = [NSString stringWithFormat:@"chat:%@", chat.jid]; e.jid = chat.jid; e.title = name;
        e.subtitle = (phone.length && ![phone isEqualToString:name]) ? phone : nil;
        e.avatarPath = chat.avatarPath;
        [list addObject:e];
    }

    _scaffold.entries = list;
    [_scaffold layoutInBounds:self.bounds];
}

- (void)dismiss {
    BOOL was = _visible; _visible = NO; self.hidden = YES;
    [_scaffold cleanupOnDismiss];
    if (was && self.onDismiss) self.onDismiss();
}

- (BOOL)handleKeyEvent:(NSEvent *)event { return _visible ? [_scaffold handleKeyEvent:event] : NO; }
- (void)keyDown:(NSEvent *)event { if (![self handleKeyEvent:event]) [super keyDown:event]; }

- (void)mouseDown:(NSEvent *)event {
    if (!_visible) { [super mouseDown:event]; return; }
    if (!NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], _scaffold.cardHost.frame)) [self dismiss];
}

@end

#pragma mark - WAForwardOverlay

@implementation WAForwardOverlay {
    WAStore *_store;
    WAMessage *_message;
    BOOL _visible;
    WASheetModalScaffold *_scaffold;
}

@synthesize visible = _visible;
@synthesize message = _message;

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES; self.clipsToBounds = YES; self.hidden = YES;

    __weak typeof(self) weakSelf = self;
    _scaffold = [[WASheetModalScaffold alloc] initInOverlay:self title:@"Forward Message"
                                                placeholder:@"Search chat to forward to..."
                                               emptyMessage:@"No matching chats" showPreview:YES];
    _scaffold.onQueryChange = ^(NSString *q) { [weakSelf _reloadChats]; };
    _scaffold.onDismissRequest = ^{ [weakSelf dismiss]; };
    _scaffold.onActivateEntry = ^(WASheetEntry *e) {
        WAForwardOverlay *s = weakSelf;
        if (!s || !s->_visible || !s->_message || !e.jid.length) return;
        WAMessage *msg = s->_message;
        NSString *dest = e.jid;
        [s dismiss];
        if ([s.navigator respondsToSelector:@selector(forwardMessage:toChatJID:)]) {
            [s.navigator forwardMessage:msg toChatJID:dest];
        }
    };
    WASheetSyncScrimLayer(self);
    [_scaffold layoutInBounds:self.bounds];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer { WASheetSyncScrimLayer(self); }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; WASheetSyncScrimLayer(self); }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; WASheetSyncScrimLayer(self); [_scaffold syncAppearance]; }
- (void)layout { [super layout]; [_scaffold layoutInBounds:self.bounds]; }
- (void)setFrameSize:(NSSize)sz { [super setFrameSize:sz]; [_scaffold layoutInBounds:self.bounds]; }

- (void)showForMessage:(WAMessage *)message store:(WAStore *)store {
    if (!message) return;
    _message = message; _store = store; _visible = YES; self.hidden = NO;
    _scaffold.previewView.previewText = message.displayPreviewText;
    [_scaffold.previewView setNeedsDisplay:YES];
    WASheetSyncScrimLayer(self);
    [_scaffold resetAndFocus];
    [self _reloadChats];
}

- (void)_reloadChats {
    NSString *trimmed = [_scaffold.query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray<WAChat *> *chats = _store ? [_store filteredChatsForFilter:WAChatFilterAll query:trimmed.length ? trimmed : nil] : @[];
    NSMutableArray<WASheetEntry *> *list = [NSMutableArray arrayWithCapacity:chats.count];
    for (WAChat *c in chats) {
        WASheetEntry *e = [WASheetEntry new];
        e.rowKey = [NSString stringWithFormat:@"fwd:%@", c.jid]; e.jid = c.jid;
        e.title = WASanitizeSingleLine(c.displayTitle);
        e.subtitle = c.isGroup ? @"Group" : (c.phoneNumber.length ? c.phoneNumber : WAFormatPhoneFromJID(c.jid));
        e.avatarPath = c.avatarPath; e.isGroup = c.isGroup;
        [list addObject:e];
    }
    _scaffold.entries = list;
    [_scaffold layoutInBounds:self.bounds];
}

- (void)dismiss {
    BOOL was = _visible; _visible = NO; self.hidden = YES;
    [_scaffold cleanupOnDismiss];
    if (was && self.onDismiss) self.onDismiss();
}

- (BOOL)handleKeyEvent:(NSEvent *)event { return _visible ? [_scaffold handleKeyEvent:event] : NO; }
- (void)keyDown:(NSEvent *)event { if (![self handleKeyEvent:event]) [super keyDown:event]; }

- (void)mouseDown:(NSEvent *)event {
    if (!_visible) { [super mouseDown:event]; return; }
    if (!NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], _scaffold.cardHost.frame)) [self dismiss];
}

@end
