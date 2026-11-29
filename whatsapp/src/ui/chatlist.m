// Floating Liquid Glass chat list sidebar with header strip, filter pills, archived mode, and virtualized rows.
#import "ui/chatlist.h"

#import <QuartzCore/QuartzCore.h>

#import "mc_view.h"
#import "ui/chat_row.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

static const CGFloat kWAGlassTopOffset = 34.0;
static const CGFloat kWAPlainTopOffset = 8.0;
static const CGFloat kWAHeaderStripHeight = 40.0;
static const CGFloat kWASearchHeight = 34.0;
static const CGFloat kWAGapAfterSearch = 8.0;
static const CGFloat kWAFilterHeight = 28.0;
static const CGFloat kWAGapAfterFilter = 8.0;
static const CGFloat kWASidePadding = 12.0;

static NSInteger WASegmentIndexForFilter(WAChatFilter filter) {
    switch (filter) {
        case WAChatFilterAll: return 0;
        case WAChatFilterUnread: return 1;
        case WAChatFilterFavorites: return 2;
        case WAChatFilterGroups: return 3;
        case WAChatFilterArchived: return 0;
    }
    return 0;
}

static WAChatFilter WAFilterForSegmentIndex(NSInteger idx) {
    switch (idx) {
        case 0: return WAChatFilterAll;
        case 1: return WAChatFilterUnread;
        case 2: return WAChatFilterFavorites;
        case 3: return WAChatFilterGroups;
        default: return WAChatFilterAll;
    }
}

#pragma mark - WAChatListHeaderTitleView

/// Small leaf MCDrawnView painting the bold "Chats" / "Archived" title without adding drawRect: to WAChatListView.
@interface WAChatListHeaderTitleView : MCDrawnView
@property (nonatomic, copy) NSString *titleText;
@end

@implementation WAChatListHeaderTitleView

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }

- (nullable NSView *)hitTest:(NSPoint)point {
    (void)point;
    return nil;
}

- (void)setTitleText:(NSString *)titleText {
    NSString *next = [titleText ?: @"" copy];
    if ([_titleText isEqualToString:next]) return;
    _titleText = next;
    [self setNeedsDisplay:YES];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!_titleText.length) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    const WAColorPalette *palette = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    WATextStyle boldTitle = {20.0, 0.56, 24.0, -0.3, NO};
    CGColorRef color = WAColorCreateCG(palette->textPrimary);
    [[WATextMeasureEngine sharedEngine] drawSingleLineText:_titleText
                                                 inContext:ctx
                                                      rect:self.bounds
                                                     style:boldTitle
                                                     color:color
                                                 alignment:NSTextAlignmentLeft];
    CGColorRelease(color);
}

@end

#pragma mark - WAChatListView

@interface WAChatListView () <MCVirtualListDataSource>
@end

@implementation WAChatListView {
    WAStore *_store;
    BOOL _hostedInGlass;
    WAChatListHeaderTitleView *_titleView;
    WAButton *_archivedBackButton;
    WAButton *_composeButton;
    WASearchField *_searchField;
    WASegmentedControl *_filterControl;
    NSView *_dividerView;
    NSView *_rightSeparatorView;
    MCVirtualListView *_listView;

    WAChatFilter _activeFilter;
    WAChatFilter _filterBeforeArchived;
    BOOL _archivedMode;
    BOOL _lastArchivedBannerVisible;
    NSInteger _lastUnreadBadgeCount;
    NSInteger _lastArchivedBannerCount;
    NSString *_searchQuery;
    NSArray<WAChat *> *_displayedChats;
    NSArray<WASearchHit *> *_searchHits;
    NSMutableArray<WAChatListItem *> *_items;
    NSString *_selectedChatJID;
    NSMenu * _Nullable (^_rowMenuProvider)(WAChat *chat);
}

@synthesize searchField = _searchField;
@synthesize filterControl = _filterControl;
@synthesize listView = _listView;
@synthesize composeButton = _composeButton;
@synthesize archivedBackButton = _archivedBackButton;
@synthesize activeFilter = _activeFilter;
@synthesize archivedMode = _archivedMode;
@synthesize displayedChats = _displayedChats;
@synthesize searchHits = _searchHits;
@synthesize selectedChatJID = _selectedChatJID;

- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator
                hostedInGlass:(BOOL)hostedInGlass {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.clipsToBounds = YES;
    _store = store;
    _navigator = navigator;
    _hostedInGlass = hostedInGlass;
    if (!_hostedInGlass) {
        self.wantsLayer = YES;
    }
    _activeFilter = WAChatFilterAll;
    _filterBeforeArchived = WAChatFilterAll;
    _archivedMode = NO;
    _lastUnreadBadgeCount = -1;
    _lastArchivedBannerCount = -1;
    _searchQuery = @"";
    _displayedChats = @[];
    _searchHits = @[];
    _items = [NSMutableArray new];
    _selectedChatJID = [store.activeChatJID copy];

    __weak typeof(self) weakSelf = self;
    _rowMenuProvider = ^NSMenu * _Nullable (WAChat *chat) {
        WAChatListView *s = weakSelf;
        return s ? [s _contextMenuForChat:chat] : nil;
    };

    _titleView = [[WAChatListHeaderTitleView alloc] initWithFrame:NSZeroRect];
    _titleView.titleText = @"Chats";
    [self addSubview:_titleView];

    _archivedBackButton = [[WAButton alloc] initWithFrame:NSZeroRect
                                                    title:nil
                                                     icon:WAIconBack
                                                  hasIcon:YES
                                                    style:WAButtonStyleIcon];
    _archivedBackButton.accessibilityTitle = @"Back to Chats";
    _archivedBackButton.hidden = YES;
    _archivedBackButton.onPress = ^{
        WAChatListView *s = weakSelf;
        if (s) s.archivedMode = NO;
    };
    [self addSubview:_archivedBackButton];

    _composeButton = [[WAButton alloc] initWithFrame:NSZeroRect
                                               title:nil
                                                icon:WAIconNewChat
                                             hasIcon:YES
                                               style:WAButtonStyleAccent];
    _composeButton.accessibilityTitle = @"New Chat";
    _composeButton.onPress = ^{
        WAChatListView *s = weakSelf;
        id<WANavigator> nav = s.navigator;
        if ([nav respondsToSelector:@selector(openNewChatSheet)]) {
            [nav openNewChatSheet];
        }
    };
    [self addSubview:_composeButton];

    _searchField = [[WASearchField alloc] initWithFrame:NSZeroRect];
    _searchField.placeholder = @"Search";
    _searchField.showKeyCap = NO;
    _searchField.hostedInGlass = hostedInGlass;

    _searchField.onKeyCapPress = ^{
        WAChatListView *strongSelf = weakSelf;
        [strongSelf.navigator openQuickSwitcher];
    };
    _searchField.onTextChange = ^(NSString *text) {
        WAChatListView *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_searchQuery = [text ?: @"" copy];
        [strongSelf reloadChats];
    };
    _searchField.onEscape = ^{
        WAChatListView *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf->_searchQuery.length > 0 || strongSelf->_searchField.text.length > 0) {
            strongSelf->_searchQuery = @"";
            [strongSelf->_searchField clearAndResign:YES];
            [strongSelf reloadChats];
        } else {
            [strongSelf->_searchField resignFocus];
        }
    };
    _searchField.onSubmit = ^(NSString *text) {
        WAChatListView *strongSelf = weakSelf;
        if (!strongSelf) return;
        for (NSUInteger i = 0; i < strongSelf->_items.count; i++) {
            WAChatListItem *item = strongSelf->_items[i];
            if (item.kind == WAChatListItemKindChat || item.kind == WAChatListItemKindSearchHit) {
                [strongSelf activateItem:item];
                break;
            }
        }
    };
    [self addSubview:_searchField];

    _filterControl = [[WASegmentedControl alloc] initWithFrame:NSZeroRect
                                                      segments:@[ @"All", @"Unread", @"Favorites", @"Groups" ]];
    _filterControl.hostedInGlass = hostedInGlass;
    _filterControl.selectedSegment = 0;
    _filterControl.onSelectSegment = ^(NSInteger index) {
        WAChatListView *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.activeFilter = WAFilterForSegmentIndex(index);
    };
    [self addSubview:_filterControl];
    [self _syncFilterSegmentsIfNeeded];

    _dividerView = [[NSView alloc] initWithFrame:NSZeroRect];
    _dividerView.wantsLayer = YES;
    [self addSubview:_dividerView];

    _listView = [[MCVirtualListView alloc] initWithFrame:NSZeroRect];
    _listView.dataSource = self;
    _listView.overscan = 160.0;
    _listView.maxPoolSize = 8;
    _listView.notifySelectionOnReclick = YES;
    _listView.fixedRowHeight = WAThemeMetrics()->chatRowHeight;
    _listView.topInset = 4.0;
    _listView.bottomInset = 8.0;
    [self addSubview:_listView];

    if (!_hostedInGlass) {
        _rightSeparatorView = [[NSView alloc] initWithFrame:NSZeroRect];
        _rightSeparatorView.wantsLayer = YES;
        [self addSubview:_rightSeparatorView];
    }

    [_store addObserver:self];
    [self _syncAppearanceColors];
    [self layoutSubcomponents];
    [self reloadChats];
    return self;
}

- (void)dealloc {
    [_store removeObserver:self];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return !_hostedInGlass; }
- (BOOL)wantsUpdateLayer { return !_hostedInGlass; }

- (void)_syncAppearanceColors {
    const WAColorPalette *palette = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    if (!_hostedInGlass && self.layer) {
        CGColorRef bg = WAColorCreateCG(palette->bgSidebar);
        self.layer.backgroundColor = bg;
        CGColorRelease(bg);
    }
    CGColorRef sep = WAColorCreateCG(palette->separator);
    if (_dividerView.layer) _dividerView.layer.backgroundColor = sep;
    if (_rightSeparatorView.layer) _rightSeparatorView.layer.backgroundColor = sep;
    CGColorRelease(sep);
}

- (void)_syncFilterSegmentsIfNeeded {
    NSInteger unread = _store.unreadChatCount;
    if (unread == _lastUnreadBadgeCount) return;
    _lastUnreadBadgeCount = unread;
    NSString *unreadLabel = (unread > 0)
        ? [NSString stringWithFormat:@"Unread %ld", (long)unread]
        : @"Unread";
    NSInteger savedSelection = _filterControl.selectedSegment;
    _filterControl.segments = @[ @"All", unreadLabel, @"Favorites", @"Groups" ];
    if (savedSelection >= 0 && savedSelection < 4) {
        _filterControl.selectedSegment = savedSelection;
    }
}

- (void)_syncHeaderMode {
    _titleView.titleText = _archivedMode ? @"Archived" : @"Chats";
    _archivedBackButton.hidden = !_archivedMode;
    _composeButton.hidden = _archivedMode;
    _filterControl.hidden = _archivedMode;
}

- (void)updateLayer { [self _syncAppearanceColors]; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self _syncAppearanceColors];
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
    CGFloat w = bounds.size.width;
    CGFloat h = bounds.size.height;
    CGFloat topY = _hostedInGlass ? kWAGlassTopOffset : kWAPlainTopOffset;
    CGFloat innerW = MAX(0.0, w - kWASidePadding * 2.0);

    // Top header strip (~40pt): title on left, New Chat button on right (or Back arrow in Archived mode)
    const CGFloat btnSize = 30.0;
    CGFloat btnY = topY + floor((kWAHeaderStripHeight - btnSize) * 0.5);
    _composeButton.frame = CGRectMake(MAX(kWASidePadding, w - kWASidePadding - btnSize), btnY, btnSize, btnSize);
    _archivedBackButton.frame = CGRectMake(kWASidePadding - 2.0, btnY, btnSize, btnSize);

    CGFloat titleX = _archivedMode ? (CGRectGetMaxX(_archivedBackButton.frame) + 4.0) : (kWASidePadding + 4.0);
    CGFloat titleRight = _archivedMode ? (w - kWASidePadding) : (NSMinX(_composeButton.frame) - 6.0);
    _titleView.frame = CGRectMake(titleX, topY + floor((kWAHeaderStripHeight - 26.0) * 0.5),
                                  MAX(0.0, titleRight - titleX), 26.0);

    CGFloat searchY = topY + kWAHeaderStripHeight + 2.0;
    _searchField.frame = CGRectMake(kWASidePadding, searchY, innerW, kWASearchHeight);

    CGFloat listY = searchY + kWASearchHeight + kWAGapAfterSearch;
    if (!_archivedMode) {
        _filterControl.frame = CGRectMake(kWASidePadding, listY, innerW, kWAFilterHeight);
        listY += kWAFilterHeight + kWAGapAfterFilter;
    }
    _dividerView.frame = CGRectMake(kWASidePadding, listY - 0.5, innerW, 0.5);
    _listView.frame = CGRectMake(0.0, listY, w, MAX(0.0, h - listY));
    if (_rightSeparatorView) {
        _rightSeparatorView.frame = CGRectMake(MAX(0.0, w - 0.5), 0.0, 0.5, h);
    }
}

- (void)mouseDown:(NSEvent *)event {
    if (self.window) {
        NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
        CGFloat dragLimitY = (_hostedInGlass ? kWAGlassTopOffset : kWAPlainTopOffset) + kWAHeaderStripHeight;
        if (pt.y < dragLimitY) {
            if (event.clickCount == 2) {
                NSString *action = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
                if ([action isEqualToString:@"Minimize"]) {
                    [self.window performMiniaturize:self];
                } else if (![action isEqualToString:@"None"]) {
                    [self.window performZoom:self];
                }
                return;
            }
            [self.window performWindowDragWithEvent:event];
            return;
        }
    }
    [super mouseDown:event];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _syncAppearanceColors];
    [_titleView setNeedsDisplay:YES];
    [_archivedBackButton setNeedsDisplay:YES];
    [_composeButton setNeedsDisplay:YES];
    [_searchField setNeedsDisplay:YES];
    [_filterControl setNeedsDisplay:YES];
    [_listView reloadData];
}

#pragma mark - Public API

- (void)setArchivedMode:(BOOL)archivedMode {
    if (_archivedMode == archivedMode) return;
    _archivedMode = archivedMode;
    if (archivedMode) {
        if (_activeFilter != WAChatFilterArchived) {
            _filterBeforeArchived = _activeFilter;
        }
        _activeFilter = WAChatFilterArchived;
    } else {
        _activeFilter = (_filterBeforeArchived == WAChatFilterArchived) ? WAChatFilterAll : _filterBeforeArchived;
        NSInteger seg = WASegmentIndexForFilter(_activeFilter);
        if (_filterControl.selectedSegment != seg) {
            _filterControl.selectedSegment = seg;
        }
    }
    [self _syncHeaderMode];
    [self layoutSubcomponents];
    [self reloadChats];
}

- (void)setActiveFilter:(WAChatFilter)activeFilter {
    if (_activeFilter == activeFilter && (_archivedMode == (activeFilter == WAChatFilterArchived))) return;
    _activeFilter = activeFilter;
    BOOL nextArchived = (activeFilter == WAChatFilterArchived);
    if (!nextArchived) {
        _filterBeforeArchived = activeFilter;
        NSInteger seg = WASegmentIndexForFilter(activeFilter);
        if (_filterControl.selectedSegment != seg) {
            _filterControl.selectedSegment = seg;
        }
    }
    if (_archivedMode != nextArchived) {
        _archivedMode = nextArchived;
        [self _syncHeaderMode];
        [self layoutSubcomponents];
    }
    [self reloadChats];
}

- (void)setFilter:(WAChatFilter)filter {
    self.activeFilter = filter;
}

- (void)setSelectedChatJID:(nullable NSString *)selectedChatJID {
    if ([_selectedChatJID isEqualToString:selectedChatJID] || (!_selectedChatJID && !selectedChatJID)) {
        return;
    }
    _selectedChatJID = [selectedChatJID copy];
    [self syncSelectionToListView];
}

- (void)focusSearch {
    [_searchField focusSelectingAll:YES];
}

- (BOOL)_shouldShowArchivedBannerForTrimmedQuery:(NSString *)trimmedQuery {
    return (!_archivedMode && trimmedQuery.length == 0 &&
            _activeFilter == WAChatFilterAll && _store.archivedChatCount > 0);
}

- (void)rebuildDataModelWithChats:(NSArray<WAChat *> *)chats
                             hits:(NSArray<WASearchHit *> *)hits
               showArchivedBanner:(BOOL)showArchivedBanner {
    _displayedChats = [chats copy] ?: @[];
    _searchHits = [hits copy] ?: @[];
    [_items removeAllObjects];

    NSInteger archivedUnread = showArchivedBanner ? _store.archivedUnreadChatCount : 0;
    _lastArchivedBannerVisible = showArchivedBanner;
    _lastArchivedBannerCount = archivedUnread;
    if (showArchivedBanner) {
        [_items addObject:[WAChatListItem itemWithArchivedCount:archivedUnread]];
    }

    BOOL hasChats = _displayedChats.count > 0;
    BOOL hasHits = _searchHits.count > 0;

    // Pre-resolve chat titles and avatar paths once when search results are built so scrolling never hits SQLite.
    NSMutableDictionary<NSString *, WAChat *> *chatByJID = nil;
    if (hasHits) {
        chatByJID = [NSMutableDictionary dictionaryWithCapacity:_displayedChats.count + _searchHits.count];
        for (WAChat *c in _displayedChats) {
            if (c.jid.length) chatByJID[c.jid] = c;
        }
    }

    if (hasChats && hasHits) {
        [_items addObject:[WAChatListItem itemWithSectionTitle:@"Chats" key:@"chats"]];
        for (WAChat *c in _displayedChats) {
            [_items addObject:[WAChatListItem itemWithChat:c]];
        }
        [_items addObject:[WAChatListItem itemWithSectionTitle:@"Messages" key:@"messages"]];
        for (WASearchHit *h in _searchHits) {
            WAChat *resolved = chatByJID[h.chatJID];
            if (!resolved && h.chatJID.length) {
                resolved = [_store chatWithJID:h.chatJID];
                if (resolved) chatByJID[h.chatJID] = resolved;
            }
            [_items addObject:[WAChatListItem itemWithSearchHit:h
                                                      chatTitle:resolved ? resolved.displayTitle : h.chatName
                                                     avatarPath:resolved.avatarPath]];
        }
    } else if (hasHits) {
        [_items addObject:[WAChatListItem itemWithSectionTitle:@"Messages" key:@"messages"]];
        for (WASearchHit *h in _searchHits) {
            WAChat *resolved = chatByJID[h.chatJID];
            if (!resolved && h.chatJID.length) {
                resolved = [_store chatWithJID:h.chatJID];
                if (resolved) chatByJID[h.chatJID] = resolved;
            }
            [_items addObject:[WAChatListItem itemWithSearchHit:h
                                                      chatTitle:resolved ? resolved.displayTitle : h.chatName
                                                     avatarPath:resolved.avatarPath]];
        }
    } else {
        for (WAChat *c in _displayedChats) {
            [_items addObject:[WAChatListItem itemWithChat:c]];
        }
    }
}

- (void)reloadChats {
    [self _syncFilterSegmentsIfNeeded];
    NSString *trimmedQuery = [_searchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    WAChatFilter effectiveFilter = _archivedMode ? WAChatFilterArchived : _activeFilter;
    NSArray<WAChat *> *chats = [_store filteredChatsForFilter:effectiveFilter
                                                        query:trimmedQuery.length ? trimmedQuery : nil];
    NSArray<WASearchHit *> *hits = (trimmedQuery.length >= 2)
        ? [_store searchMessagesFTS:trimmedQuery limit:20]
        : @[];

    BOOL showBanner = [self _shouldShowArchivedBannerForTrimmedQuery:trimmedQuery];
    BOOL prevHadRows = (_items.count > 0);
    [self rebuildDataModelWithChats:chats hits:hits showArchivedBanner:showBanner];

    // Uniform fixed-height O(1) mode when showing only chats; variable mode when banner or FTS sections are present.
    CGFloat targetFixedHeight = (hits.count == 0 && !showBanner) ? WAThemeMetrics()->chatRowHeight : 0.0;
    if (fabs(_listView.fixedRowHeight - targetFixedHeight) > 0.001) {
        _listView.fixedRowHeight = targetFixedHeight;
        if (!prevHadRows) {
            [_listView reloadData];
        }
    } else {
        [_listView reloadData];
    }
    [self syncSelectionToListView];
}

- (void)syncSelectionToListView {
    NSInteger targetIdx = -1;
    if (_selectedChatJID.length > 0) {
        for (NSUInteger i = 0; i < _items.count; i++) {
            WAChatListItem *item = _items[i];
            if (item.kind == WAChatListItemKindChat && [item.chat.jid isEqualToString:_selectedChatJID]) {
                targetIdx = (NSInteger)i;
                break;
            }
        }
    }
    [_listView syncSelectedIndexWithoutCallback:targetIdx];
}

- (void)releaseRowResources {
    [_listView releaseRowResources];
}

- (void)resetForLogout {
    _searchQuery = @"";
    [_searchField clearAndResign:YES];
    _archivedMode = NO;
    _activeFilter = WAChatFilterAll;
    _filterBeforeArchived = WAChatFilterAll;
    _filterControl.selectedSegment = 0;
    _selectedChatJID = nil;
    [self _syncHeaderMode];
    [self layoutSubcomponents];
    [self reloadChats];
}

- (void)activateItem:(WAChatListItem *)item {
    if (item.kind == WAChatListItemKindArchivedBanner) {
        self.archivedMode = YES;
    } else if (item.kind == WAChatListItemKindChat && item.chat) {
        _selectedChatJID = [item.chat.jid copy];
        [self.navigator selectChatWithJID:item.chat.jid];
    } else if (item.kind == WAChatListItemKindSearchHit && item.searchHit) {
        _selectedChatJID = [item.searchHit.chatJID copy];
        if (self.onSelectSearchHit) {
            self.onSelectSearchHit(item.searchHit);
        } else {
            [self.navigator selectChatWithJID:item.searchHit.chatJID];
        }
    }
}

#pragma mark - WAChangeObserver

- (void)storeChanged:(WAChange *)change {
    if (!change || change.isEmpty) return;

    if (change.activeChatChanged) {
        _selectedChatJID = [_store.activeChatJID copy];
    }

    if (change.chatsChanged) {
        [self _syncFilterSegmentsIfNeeded];
        NSString *trimmedQuery = [_searchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        WAChatFilter effectiveFilter = _archivedMode ? WAChatFilterArchived : _activeFilter;
        NSArray<WAChat *> *newChats = [_store filteredChatsForFilter:effectiveFilter
                                                               query:trimmedQuery.length ? trimmedQuery : nil];
        BOOL wantBanner = [self _shouldShowArchivedBannerForTrimmedQuery:trimmedQuery];
        NSInteger wantBannerCount = wantBanner ? _store.archivedUnreadChatCount : 0;
        NSUInteger expectedItems = newChats.count + (wantBanner ? 1 : 0);

        // Fast path: when not searching and row order/count/banner did not change, rebind modified keys in place.
        if (trimmedQuery.length == 0 && _searchHits.count == 0 &&
            wantBanner == _lastArchivedBannerVisible &&
            wantBannerCount == _lastArchivedBannerCount &&
            newChats.count == _displayedChats.count && _items.count == expectedItems) {
            BOOL sameOrder = YES;
            for (NSUInteger i = 0; i < newChats.count; i++) {
                if (![newChats[i].jid isEqualToString:_displayedChats[i].jid]) {
                    sameOrder = NO;
                    break;
                }
            }
            if (sameOrder) {
                NSArray<WAChat *> *oldChats = _displayedChats;
                NSSet<NSString *> *changedJIDs = change.changedChatJIDs;
                [self rebuildDataModelWithChats:newChats hits:@[] showArchivedBanner:wantBanner];
                if (changedJIDs.count > 0) {
                    [_listView refreshKeys:changedJIDs];
                } else {
                    NSMutableSet<NSString *> *diffKeys = [NSMutableSet set];
                    for (NSUInteger i = 0; i < newChats.count; i++) {
                        if (newChats[i] != oldChats[i] && newChats[i].jid.length) {
                            [diffKeys addObject:newChats[i].jid];
                        }
                    }
                    if (diffKeys.count > 0) {
                        [_listView refreshKeys:diffKeys];
                    }
                }
                if (change.activeChatChanged) {
                    [self syncSelectionToListView];
                }
                return;
            }
        }

        [self reloadChats];
        return;
    }

    if (change.presenceChanged || change.changedChatJIDs.count > 0) {
        NSSet<NSString *> *changedJIDs = change.changedChatJIDs;
        NSMutableArray<WAChat *> *updatedDisplayed = [_displayedChats mutableCopy];
        NSMutableSet<NSString *> *keysToRefresh = [NSMutableSet set];
        for (NSUInteger i = 0; i < _items.count; i++) {
            WAChatListItem *item = _items[i];
            if (item.kind != WAChatListItemKindChat || !item.chat) continue;
            if (changedJIDs.count > 0 && ![changedJIDs containsObject:item.chat.jid]) continue;
            WAChat *fresh = [_store chatWithJID:item.chat.jid];
            if (fresh && fresh != item.chat) {
                _items[i] = [WAChatListItem itemWithChat:fresh];
                NSUInteger chatIdx = [updatedDisplayed indexOfObjectIdenticalTo:item.chat];
                if (chatIdx != NSNotFound) {
                    updatedDisplayed[chatIdx] = fresh;
                }
                if (fresh.jid.length) {
                    [keysToRefresh addObject:fresh.jid];
                }
            }
        }
        if (keysToRefresh.count > 0) {
            _displayedChats = [updatedDisplayed copy];
            [_listView refreshKeys:keysToRefresh];
        }
    }

    if (change.activeChatChanged) {
        [self syncSelectionToListView];
    }
}

#pragma mark - MCVirtualListDataSource

- (NSUInteger)numberOfRowsInListView:(MCVirtualListView *)listView {
    return _items.count;
}

- (NSString *)listView:(MCVirtualListView *)listView keyForRowAtIndex:(NSUInteger)index {
    return (index < _items.count) ? _items[index].rowKey : @"";
}

- (CGFloat)listView:(MCVirtualListView *)listView heightForRowAtIndex:(NSUInteger)index width:(CGFloat)width {
    return (index < _items.count) ? _items[index].rowHeight : WAThemeMetrics()->chatRowHeight;
}

- (MCVirtualListRowView *)listView:(MCVirtualListView *)listView
                 viewForRowAtIndex:(NSUInteger)index
                        reusedView:(nullable MCVirtualListRowView *)reusedView {
    WAChatRowView *row = [reusedView isKindOfClass:[WAChatRowView class]]
        ? (WAChatRowView *)reusedView
        : [[WAChatRowView alloc] initWithFrame:NSZeroRect];

    if (index >= _items.count) return row;
    WAChatListItem *item = _items[index];
    if (item.kind == WAChatListItemKindChat && item.chat && item.chat.jid.length && !item.chat.avatarPath.length) {
        [self.navigator requestAvatarForJID:item.chat.jid];
    }
    row.contextMenuProvider = (item.kind == WAChatListItemKindChat) ? _rowMenuProvider : nil;
    [row configureWithItem:item hostedInGlass:_hostedInGlass];
    return row;
}

- (void)listView:(MCVirtualListView *)listView didSelectIndex:(NSUInteger)index {
    if (index >= _items.count) return;
    WAChatListItem *item = _items[index];
    if (item.kind == WAChatListItemKindSectionHeader) {
        [self syncSelectionToListView];
        return;
    }
    [self activateItem:item];
}

- (nullable NSMenu *)listView:(MCVirtualListView *)listView contextMenuForIndex:(NSUInteger)index {
    if (index >= _items.count) return nil;
    WAChatListItem *item = _items[index];
    if (item.kind != WAChatListItemKindChat || !item.chat) return nil;
    return [self _contextMenuForChat:item.chat];
}

- (NSMenu *)_contextMenuForChat:(WAChat *)chat {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Chat"];
    menu.autoenablesItems = NO;

    NSMenuItem *readItem = [[NSMenuItem alloc] initWithTitle:@"Mark as Read"
                                                      action:@selector(menuMarkRead:)
                                               keyEquivalent:@""];
    readItem.target = self;
    readItem.representedObject = chat.jid;
    readItem.enabled = (chat.unreadCount > 0);
    [menu addItem:readItem];

    NSMenuItem *pinItem = [[NSMenuItem alloc] initWithTitle:chat.pinned ? @"Unpin Chat" : @"Pin Chat"
                                                     action:@selector(menuTogglePin:)
                                              keyEquivalent:@""];
    pinItem.target = self;
    pinItem.representedObject = chat.jid;
    [menu addItem:pinItem];

    NSMenuItem *muteItem = [[NSMenuItem alloc] initWithTitle:chat.muted ? @"Unmute Notifications" : @"Mute Notifications"
                                                      action:@selector(menuToggleMute:)
                                               keyEquivalent:@""];
    muteItem.target = self;
    muteItem.representedObject = chat.jid;
    [menu addItem:muteItem];

    NSMenuItem *favItem = [[NSMenuItem alloc] initWithTitle:chat.favorite ? @"Remove from Favorites" : @"Add to Favorites"
                                                     action:@selector(menuToggleFavorite:)
                                              keyEquivalent:@""];
    favItem.target = self;
    favItem.representedObject = chat.jid;
    [menu addItem:favItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *archiveItem = [[NSMenuItem alloc] initWithTitle:chat.archived ? @"Unarchive Chat" : @"Archive Chat"
                                                         action:@selector(menuToggleArchive:)
                                                  keyEquivalent:@""];
    archiveItem.target = self;
    archiveItem.representedObject = chat.jid;
    [menu addItem:archiveItem];

    return menu;
}

#pragma mark - Context Menu Actions

- (void)menuTogglePin:(NSMenuItem *)sender {
    NSString *jid = sender.representedObject;
    if ([jid isKindOfClass:[NSString class]] && jid.length) {
        [self.navigator togglePinChat:jid];
    }
}

- (void)menuToggleMute:(NSMenuItem *)sender {
    NSString *jid = sender.representedObject;
    if ([jid isKindOfClass:[NSString class]] && jid.length) {
        [self.navigator toggleMuteChat:jid];
    }
}

- (void)menuToggleFavorite:(NSMenuItem *)sender {
    NSString *jid = sender.representedObject;
    if (![jid isKindOfClass:[NSString class]] || !jid.length) return;
    id<WANavigator> nav = self.navigator;
    if ([nav respondsToSelector:@selector(toggleFavoriteChat:)]) {
        [nav toggleFavoriteChat:jid];
    } else {
        WAChat *chat = [_store chatWithJID:jid];
        if (chat) [_store setChat:jid favorite:!chat.favorite];
    }
}

- (void)menuMarkRead:(NSMenuItem *)sender {
    NSString *jid = sender.representedObject;
    if (![jid isKindOfClass:[NSString class]] || !jid.length) return;
    if (self.navigator) {
        [self.navigator markChatRead:jid];
    } else {
        [_store markChatRead:jid];
    }
}

- (void)menuToggleArchive:(NSMenuItem *)sender {
    NSString *jid = sender.representedObject;
    if ([jid isKindOfClass:[NSString class]] && jid.length) {
        [self.navigator toggleArchiveChat:jid];
    }
}

@end
