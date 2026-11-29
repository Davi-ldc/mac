// Modular Liquid Glass top header bar (height 52pt) for the detail column.
#import "ui/shell/header.h"
#import "render/icons.h"
#import "theme/theme.h"

static NSString *SPAlbumSortTitleForOrder(SPAlbumSortOrder order) {
    switch (order) {
        case SPAlbumSortTitle: return @"Title";
        case SPAlbumSortArtist: return @"Artist";
        case SPAlbumSortRecentlyAdded:
        default: return @"Recently Added";
    }
}

@implementation SPHeaderBarView {
    SPButton *_sidebarToggleBtn;
    SPButton *_leadingActionBtn;
    NSView *_searchGlass;
    SPSearchField *_searchField;
    SPButton *_newPlaylistBtn;
    SPButton *_albumSortBtn;
    SPButton *_shareBtn, *_moreBtn;
    NSView *_navGlass;
    SPSegmentedControl *_navSeg;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _pageTitle = @"Home";
    _albumSortOrder = SPAlbumSortRecentlyAdded;

    __weak typeof(self) weakSelf = self;

    // Leading cluster: Sidebar toggle + optional contextual Refresh / Scroll to Current Track
    _sidebarToggleBtn = [SPButton iconButton:SPIconSidebarLeft size:14.5 frame:NSZeroRect];
    _sidebarToggleBtn.primaryWhenIdle = YES;
    _sidebarToggleBtn.pillShape = YES;
    _sidebarToggleBtn.toolTip = @"Toggle Sidebar";
    _sidebarToggleBtn.onClick = ^{
        if (weakSelf.onToggleSidebar) weakSelf.onToggleSidebar();
    };
    [self addSubview:_sidebarToggleBtn];

    _leadingActionBtn = [SPButton iconButton:SPIconRefresh size:13.5 frame:NSZeroRect];
    _leadingActionBtn.primaryWhenIdle = YES;
    _leadingActionBtn.pillShape = YES;
    _leadingActionBtn.toolTip = @"Refresh";
    _leadingActionBtn.hidden = YES;
    _leadingActionBtn.onClick = ^{
        if (weakSelf.onLeadingAction) weakSelf.onLeadingAction();
    };
    [self addSubview:_leadingActionBtn];

    // Center cluster: genuine macOS 27 Liquid Glass Search Capsule (36pt tall, r=18pt, matching NSToolbarPlatterView)
    _searchField = [[SPSearchField alloc] initWithFrame:NSMakeRect(0.0, 0.0, 380.0, 36.0)];
    _searchField.hostedInGlass = YES;
    _searchGlass = SPCreateGlassSurfaceView(NSMakeRect(0.0, 0.0, 380.0, 36.0),
                                            18.0,
                                            SPGlassSurfaceControl,
                                            _searchField);
    [self addSubview:_searchGlass];

    // Trailing cluster: contextual + (Playlists) or Sort popup (Albums) + <|> Back/Forward glass capsule
    _newPlaylistBtn = [SPButton iconButton:SPIconPlus size:14.5 frame:NSZeroRect];
    _newPlaylistBtn.primaryWhenIdle = YES;
    _newPlaylistBtn.pillShape = YES;
    _newPlaylistBtn.toolTip = @"New Playlist";
    _newPlaylistBtn.hidden = YES;
    _newPlaylistBtn.onClick = ^{
        if (weakSelf.onNewPlaylist) weakSelf.onNewPlaylist();
    };
    [self addSubview:_newPlaylistBtn];

    _albumSortBtn = [SPButton pillButtonWithTitle:[self sortButtonLabel] style:SPButtonStyleSecondary frame:NSZeroRect];
    _albumSortBtn.pillShape = YES;
    _albumSortBtn.toolTip = @"Sort Albums";
    _albumSortBtn.hidden = YES;
    _albumSortBtn.onClick = ^{
        [weakSelf showAlbumSortMenu];
    };
    [self addSubview:_albumSortBtn];

    _shareBtn = [SPButton iconButton:SPIconShare size:14.0 frame:NSZeroRect];
    _moreBtn = [SPButton iconButton:SPIconMore size:14.0 frame:NSZeroRect];
    _shareBtn.toolTip = @"Share";
    _moreBtn.toolTip = @"More";
    for (SPButton *button in @[ _shareBtn, _moreBtn ]) {
        button.primaryWhenIdle = YES;
        button.pillShape = YES;
        button.hidden = YES;
        [self addSubview:button];
    }
    __weak SPButton *weakShare = _shareBtn, *weakMore = _moreBtn;
    _shareBtn.onClick = ^{
        if (weakSelf.onShare) weakSelf.onShare(weakShare);
    };
    _moreBtn.onClick = ^{
        if (weakSelf.onMore) weakSelf.onMore(weakMore);
    };

    _navSeg = [SPSegmentedControl momentaryControlWithIcons:@[ @(SPIconBack), @(SPIconForward) ] iconSize:13.0];
    _navSeg.hostedInGlass = YES;
    [_navSeg setEnabled:NO forSegment:0];
    [_navSeg setEnabled:NO forSegment:1];
    _navSeg.onSelectSegment = ^(NSInteger idx) {
        SPHeaderBarView *s = weakSelf;
        if (!s) return;
        if (idx == 0) {
            if (s.onGoBack) s.onGoBack();
        } else if (idx == 1) {
            if (s.onGoForward) s.onGoForward();
        }
    };
    _navGlass = SPCreateGlassSurfaceView(NSMakeRect(0.0, 0.0, 68.0, 36.0),
                                         18.0,
                                         SPGlassSurfaceControl,
                                         _navSeg);
    [self addSubview:_navGlass];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return YES; }

- (SPSearchField *)searchField { return _searchField; }

- (NSString *)sortButtonLabel {
    return [NSString stringWithFormat:@"%@ ▾", SPAlbumSortTitleForOrder(_albumSortOrder)];
}

- (void)mouseDown:(NSEvent *)event {
    if ([self.window.firstResponder isKindOfClass:NSText.class]) {
        [self.window makeFirstResponder:nil];
    }
    if (!self.window) {
        [super mouseDown:event];
        return;
    }
    if (event.clickCount == 2) {
        NSString *action = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
        if ([action isEqualToString:@"Minimize"]) {
            [self.window performMiniaturize:nil];
        } else if (![action isEqualToString:@"None"]) {
            [self.window performZoom:nil];
        }
        return;
    }
    [self.window performWindowDragWithEvent:event];
}

- (void)setPageTitle:(NSString *)pageTitle {
    NSString *next = [pageTitle copy] ?: @"";
    if ([_pageTitle isEqualToString:next]) return;
    _pageTitle = next;
    self.needsLayout = YES;
    self.needsDisplay = YES;
}

- (void)setSidebarCollapsed:(BOOL)sidebarCollapsed {
    if (_sidebarCollapsed == sidebarCollapsed) return;
    _sidebarCollapsed = sidebarCollapsed;
    self.needsLayout = YES;
    self.needsDisplay = YES;
}

- (void)setShowLeadingAction:(BOOL)showLeadingAction {
    if (_showLeadingAction == showLeadingAction) return;
    _showLeadingAction = showLeadingAction;
    _leadingActionBtn.hidden = !showLeadingAction;
    self.needsLayout = YES;
    self.needsDisplay = YES;
}

- (void)setLeadingIsScrollToCurrent:(BOOL)leadingIsScrollToCurrent {
    _leadingIsScrollToCurrent = leadingIsScrollToCurrent;
    _leadingActionBtn.icon = leadingIsScrollToCurrent ? SPIconScrollToCurrent : SPIconRefresh;
    _leadingActionBtn.toolTip = leadingIsScrollToCurrent ? @"Scroll to Current Track" : @"Refresh";
}

- (void)setShowNewPlaylist:(BOOL)showNewPlaylist {
    if (_showNewPlaylist == showNewPlaylist) return;
    _showNewPlaylist = showNewPlaylist;
    _newPlaylistBtn.hidden = !showNewPlaylist;
    self.needsLayout = YES;
}

- (void)setShowEntityActions:(BOOL)showEntityActions {
    if (_showEntityActions == showEntityActions) return;
    _showEntityActions = showEntityActions;
    self.needsLayout = YES;
}

- (void)setShowAlbumSort:(BOOL)showAlbumSort {
    if (_showAlbumSort == showAlbumSort) return;
    _showAlbumSort = showAlbumSort;
    _albumSortBtn.hidden = !showAlbumSort;
    self.needsLayout = YES;
}

- (void)setAlbumSortOrder:(SPAlbumSortOrder)albumSortOrder {
    _albumSortOrder = albumSortOrder;
    _albumSortBtn.title = [self sortButtonLabel];
    self.needsLayout = YES;
}

- (void)setCanGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward {
    [_navSeg setEnabled:canGoBack forSegment:0];
    [_navSeg setEnabled:canGoForward forSegment:1];
}

- (void)showAlbumSortMenu {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Sort Albums"];
    NSArray<NSNumber *> *orders = @[ @(SPAlbumSortRecentlyAdded), @(SPAlbumSortTitle), @(SPAlbumSortArtist) ];
    for (NSNumber *num in orders) {
        SPAlbumSortOrder ord = (SPAlbumSortOrder)num.integerValue;
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:SPAlbumSortTitleForOrder(ord)
                                                      action:@selector(sortMenuItemPicked:)
                                               keyEquivalent:@""];
        item.target = self;
        item.tag = ord;
        item.state = (ord == _albumSortOrder) ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:item];
    }
    [menu popUpMenuPositioningItem:nil
                        atLocation:NSMakePoint(0.0, _albumSortBtn.bounds.size.height + 4.0)
                            inView:_albumSortBtn];
}

- (void)sortMenuItemPicked:(NSMenuItem *)sender {
    SPAlbumSortOrder ord = (SPAlbumSortOrder)sender.tag;
    self.albumSortOrder = ord;
    if (_onAlbumSortChanged) _onAlbumSortChanged(ord);
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    const CGFloat glassH = 36.0;
    CGFloat glassY = floor((h - glassH) * 0.5);
    const CGFloat btnSide = 32.0;
    CGFloat btnY = floor((h - btnSide) * 0.5);

    // 1. Leading cluster (clears traffic lights ending at x=79 when sidebar is collapsed):
    // Sidebar toggle + < > Back/Forward navigation capsule + optional Queue locate button.
    CGFloat lx = _sidebarCollapsed ? 94.0 : 14.0;
    _sidebarToggleBtn.frame = NSMakeRect(lx, btnY, btnSide, btnSide);
    lx += btnSide + 6.0;

    const CGFloat navW = 68.0;
    _navGlass.frame = NSMakeRect(lx, glassY, navW, glassH);
    _navSeg.frame = _navGlass.bounds;
    lx += navW + 6.0;

    if (_showLeadingAction) {
        _leadingActionBtn.hidden = NO;
        _leadingActionBtn.frame = NSMakeRect(lx, btnY, btnSide, btnSide);
        lx += btnSide + 6.0;
    } else {
        _leadingActionBtn.hidden = YES;
    }

    // 2. Trailing cluster (laid out right-to-left)
    CGFloat rx = w - 14.0;
    for (SPButton *button in @[ _moreBtn, _shareBtn ]) {
        button.hidden = !_showEntityActions;
        if (!_showEntityActions) continue;
        button.frame = NSMakeRect(MAX(0.0, rx - btnSide), btnY, btnSide, btnSide);
        rx -= btnSide + 8.0;
    }
    if (_showNewPlaylist) {
        _newPlaylistBtn.hidden = NO;
        _albumSortBtn.hidden = YES;
        _newPlaylistBtn.frame = NSMakeRect(MAX(0.0, rx - btnSide), btnY, btnSide, btnSide);
        rx -= (btnSide + 8.0);
    } else if (_showAlbumSort) {
        _newPlaylistBtn.hidden = YES;
        _albumSortBtn.hidden = NO;
        NSString *lbl = _albumSortBtn.title ?: @"Recently Added ▾";
        NSDictionary *attrs = SPSemanticTextAttributes(SPThemeTypography()->bodyMedium, SPLabelColor(), NSLineBreakByClipping, NSTextAlignmentLeft);
        CGFloat sortW = MIN(148.0, MAX(84.0, ceil([lbl sizeWithAttributes:attrs].width) + 24.0));
        _albumSortBtn.frame = NSMakeRect(MAX(0.0, rx - sortW), floor((h - 30.0) * 0.5), sortW, 30.0);
        rx -= (sortW + 8.0);
    } else {
        _newPlaylistBtn.hidden = YES;
        _albumSortBtn.hidden = YES;
    }

    // 3. Centered Search Capsule (clamped strictly inside [hardLeft, rightBound] with zero overlap)
    CGFloat hardLeft = lx + 8.0;
    CGFloat rightBound = rx - 8.0;
    CGFloat availW = MAX(0.0, rightBound - hardLeft);
    CGFloat preferredW = MIN(460.0, MAX(300.0, floor(w * 0.44)));
    CGFloat searchW = MIN(preferredW, availW);

    if (searchW < 60.0) {
        _searchGlass.hidden = YES;
        _searchGlass.frame = NSZeroRect;
    } else {
        _searchGlass.hidden = NO;
        CGFloat searchX = floor((w - searchW) * 0.5);
        if (searchX + searchW > rightBound) {
            searchX = rightBound - searchW;
        }
        if (searchX < hardLeft) {
            searchX = hardLeft;
            searchW = MAX(0.0, rightBound - searchX);
        }
        _searchGlass.frame = NSMakeRect(searchX, glassY, searchW, glassH);
        _searchField.frame = _searchGlass.bounds;
    }
}

@end
