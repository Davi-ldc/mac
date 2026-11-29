// Virtualized WhatsApp message timeline built on MCVirtualListView and WAMessageRowView.
#import "ui/timeline.h"

#import <QuartzCore/QuartzCore.h>

#import "mc_mem.h"
#import "mc_view.h"
#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/theme.h"

#include <math.h>
#include <stdint.h>
#include <time.h>

enum {
    kWARowFlagShowDate     = 1 << 0,
    kWARowFlagShowSender   = 1 << 1,
    kWARowFlagFirstInGroup = 1 << 2,
    kWARowFlagLastInGroup  = 1 << 3,
};

#pragma mark - Cached Geometric Doodle Wallpaper Pattern

static void WATimelineDrawDoodleTile(void *info, CGContextRef ctx) {
    BOOL isDark = (info != NULL);
    CGColorRef bg = WAColorCreateCG(WAThemePaletteForDark(isDark)->bgChatCanvas);
    CGContextSetFillColorWithColor(ctx, bg);
    CGContextFillRect(ctx, CGRectMake(0.0, 0.0, 120.0, 120.0));
    CGColorRelease(bg);

    CGColorRef ink = WAColorCreateCG(isDark ? WAColorHex(0xFFFFFF, 0.042) : WAColorHex(0x7A6F62, 0.055));
    CGContextSetStrokeColorWithColor(ctx, ink);
    CGContextSetFillColorWithColor(ctx, ink);
    CGContextSetLineWidth(ctx, 1.1);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    // Speech bubble, sparkle, camera, smile, paper plane, audio wave, lock, and dot accents
    MCAddRoundedRectPath(ctx, CGRectMake(12.0, 14.0, 16.0, 12.0), 4.0);
    CGContextMoveToPoint(ctx, 16.0, 26.0); CGContextAddLineToPoint(ctx, 13.0, 30.0); CGContextAddLineToPoint(ctx, 20.0, 26.0);
    CGContextMoveToPoint(ctx, 84.0, 14.0); CGContextAddLineToPoint(ctx, 84.0, 26.0);
    CGContextMoveToPoint(ctx, 78.0, 20.0); CGContextAddLineToPoint(ctx, 90.0, 20.0);
    MCAddRoundedRectPath(ctx, CGRectMake(18.0, 66.0, 16.0, 12.0), 2.5);
    CGContextAddEllipseInRect(ctx, CGRectMake(23.0, 69.0, 6.0, 6.0));
    CGContextAddEllipseInRect(ctx, CGRectMake(54.0, 44.0, 14.0, 14.0));
    CGContextStrokePath(ctx);

    CGContextAddArc(ctx, 61.0, 51.0, 3.6, 0.25, M_PI - 0.25, 0);
    CGContextMoveToPoint(ctx, 94.0, 56.0); CGContextAddLineToPoint(ctx, 109.0, 62.0);
    CGContextAddLineToPoint(ctx, 97.0, 68.0); CGContextAddLineToPoint(ctx, 99.0, 62.0); CGContextClosePath(ctx);
    CGContextMoveToPoint(ctx, 56.0, 96.0); CGContextAddLineToPoint(ctx, 56.0, 102.0);
    CGContextMoveToPoint(ctx, 60.0, 92.0); CGContextAddLineToPoint(ctx, 60.0, 106.0);
    CGContextMoveToPoint(ctx, 64.0, 95.0); CGContextAddLineToPoint(ctx, 64.0, 103.0);
    CGContextMoveToPoint(ctx, 68.0, 93.0); CGContextAddLineToPoint(ctx, 68.0, 105.0);
    MCAddRoundedRectPath(ctx, CGRectMake(94.0, 96.0, 11.0, 9.0), 2.0);
    CGContextStrokePath(ctx);
    CGContextAddArc(ctx, 99.5, 96.0, 3.2, M_PI, 0.0, 0);
    CGContextStrokePath(ctx);

    CGContextFillEllipseInRect(ctx, CGRectMake(48.0, 18.0, 2.2, 2.2));
    CGContextFillEllipseInRect(ctx, CGRectMake(108.0, 28.0, 2.2, 2.2));
    CGContextFillEllipseInRect(ctx, CGRectMake(26.0, 104.0, 2.2, 2.2));
    CGColorRelease(ink);
}

static CGColorRef WATimelineCanvasPatternColor(BOOL isDark) {
    static CGColorRef darkColor = NULL, lightColor = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGPatternCallbacks cb = {0, WATimelineDrawDoodleTile, NULL};
        CGColorSpaceRef patCS = CGColorSpaceCreatePattern(NULL);
        const CGFloat alpha = 1.0;
        CGRect tile = CGRectMake(0.0, 0.0, 120.0, 120.0);
        CGPatternRef dp = CGPatternCreate((void *)(intptr_t)1, tile, CGAffineTransformIdentity, 120.0, 120.0, kCGPatternTilingConstantSpacing, true, &cb);
        darkColor = CGColorCreateWithPattern(patCS, dp, &alpha);
        CGPatternRelease(dp);
        CGPatternRef lp = CGPatternCreate(NULL, tile, CGAffineTransformIdentity, 120.0, 120.0, kCGPatternTilingConstantSpacing, true, &cb);
        lightColor = CGColorCreateWithPattern(patCS, lp, &alpha);
        CGPatternRelease(lp);
        CGColorSpaceRelease(patCS);
    });
    return isDark ? darkColor : lightColor;
}

#pragma mark - WATimelineEmptyPillView

@interface WATimelineEmptyPillView : MCDrawnView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, weak, nullable) WATextMeasureEngine *textEngine;
@end

@implementation WATimelineEmptyPillView
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (nullable NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!_text.length) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *palette = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    CGRect b = self.bounds;
    if (b.size.width <= 0.0 || b.size.height <= 0.0) return;

    CGColorRef fill = WAColorCreateCG(palette->bgDatePill), border = WAColorCreateCG(palette->bubbleBorder);
    MCFillRoundedRect(ctx, b, 14.0, fill);
    MCStrokeRoundedRect(ctx, CGRectInset(b, 0.25, 0.25), 13.75, 0.5, border);
    CGColorRelease(fill);
    CGColorRelease(border);

    CGColorRef secCG = WAColorCreateCG(palette->textSecondary);
    [(_textEngine ?: [WATextMeasureEngine sharedEngine]) drawSingleLineText:_text inContext:ctx
                                                                       rect:CGRectMake(0.0, 7.0, b.size.width, 14.0)
                                                                      style:WAThemeTypography()->pill color:secCG
                                                                  alignment:NSTextAlignmentCenter];
    CGColorRelease(secCG);
}
@end

static int64_t WALocalDayKeyFromMs(int64_t timestampMs) {
    time_t sec = (time_t)(timestampMs / 1000);
    struct tm localTm;
    localtime_r(&sec, &localTm);
    return ((int64_t)(localTm.tm_year + 1900) * 10000) +
           ((int64_t)(localTm.tm_mon + 1) * 100) +
           (int64_t)localTm.tm_mday;
}

static BOOL WAMessagesShareSenderRun(WAMessage *a, WAMessage *b, BOOL isGroup, BOOL sameDay) {
    if (!sameDay || !a || !b) return NO;
    if (a.kind == WAMessageKindSystem || b.kind == WAMessageKindSystem) return NO;
    if (a.fromMe != b.fromMe) return NO;
    if (!a.fromMe && isGroup) {
        NSString *sa = a.senderJID ?: a.senderName ?: @"";
        NSString *sb = b.senderJID ?: b.senderName ?: @"";
        return [sa isEqualToString:sb];
    }
    return YES;
}

static BOOL WAMessageLayoutMayHaveChanged(WAMessage *oldMsg, WAMessage *newMsg) {
    if (oldMsg.kind != newMsg.kind) return YES;
    if (oldMsg.edited != newMsg.edited) return YES;
    if (oldMsg.forwarded != newMsg.forwarded) return YES;
    if (oldMsg.starred != newMsg.starred) return YES;
    if (oldMsg.pinnedInChat != newMsg.pinnedInChat) return YES;
    if ((oldMsg.reactions.count == 0) != (newMsg.reactions.count == 0)) return YES;
    if (oldMsg.text != newMsg.text && ![oldMsg.text isEqualToString:newMsg.text]) return YES;
    if (oldMsg.caption != newMsg.caption && ![oldMsg.caption isEqualToString:newMsg.caption]) return YES;
    if (oldMsg.media.width != newMsg.media.width || oldMsg.media.height != newMsg.media.height) return YES;
    return NO;
}

#pragma mark - WATimelineView

@implementation WATimelineView {
    WAStore *_store;
    WAAudioPTTPlayer *_audioPlayer;
    WATextMeasureEngine *_textEngine;
    WAAudioPTTStateBlock _installedAudioCallback;

    MCVirtualListView *_listView;
    WATimelineEmptyPillView *_emptyPillView;
    NSView *_scrollToBottomHost;
    WAButton *_scrollToBottomButton;
    BOOL _showingScrollToBottomButton;
    CGFloat _composerBottomInset;

    NSArray<WAMessage *> *_displayedMessages;
    NSMutableData *_rowFlags; // 1 byte per row: kWARowFlag* bitmask
    BOOL _isGroupChat;
    NSMutableDictionary<NSString *, NSNumber *> *_indexByMsgID;

    NSString *_playingMessageID;
    BOOL _audioIsPlaying;
    double _audioCurrentTime;
    double _audioDuration;

    NSString *_loadedChatJID;
    NSString *_pendingScrollToMessageID;
    NSMutableSet<NSString *> *_autoRequestedMediaKeys;
    NSMutableSet<NSString *> *_downloadingMessageIDs;
    NSString *_pendingAutoPlayMsgID;
    BOOL _hasPerformedInitialLoad;
    BOOL _isLoadingOlder;
}

@synthesize listView = _listView;
@synthesize textEngine = _textEngine;
@synthesize audioPlayer = _audioPlayer;
@synthesize displayedMessages = _displayedMessages;
@synthesize showingScrollToBottomButton = _showingScrollToBottomButton;
@synthesize pendingScrollToMessageID = _pendingScrollToMessageID;
@synthesize composerBottomInset = _composerBottomInset;

- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                    navigator:(nullable id<WANavigator>)navigator
                  audioPlayer:(nullable WAAudioPTTPlayer *)audioPlayer {
    return [self initWithFrame:frame store:store audioPlayer:audioPlayer navigator:navigator];
}

- (instancetype)initWithFrame:(NSRect)frame
                        store:(WAStore *)store
                  audioPlayer:(nullable WAAudioPTTPlayer *)audioPlayer
                    navigator:(nullable id<WANavigator>)navigator {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.clipsToBounds = YES;
    [self _syncCanvasBackground];
    [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];

    _store = store;
    _navigator = navigator;
    _audioPlayer = audioPlayer;
    _textEngine = [WATextMeasureEngine sharedEngine];
    if (_audioPlayer) {
        _playingMessageID = [_audioPlayer.playingMessageID copy];
        _audioIsPlaying = _audioPlayer.isPlaying;
        _audioCurrentTime = _audioPlayer.currentTimeSec;
        _audioDuration = _audioPlayer.durationSec;
    }

    _displayedMessages = @[];
    _rowFlags = [NSMutableData new];
    _indexByMsgID = [NSMutableDictionary new];
    _autoRequestedMediaKeys = [NSMutableSet new];
    _downloadingMessageIDs = [NSMutableSet new];

    _listView = [[MCVirtualListView alloc] initWithFrame:self.bounds];
    _listView.dataSource = self;
    _listView.bottomPinned = YES;
    _listView.overscan = 180.0;
    _listView.maxPoolSize = 8;
    _listView.topInset = 12.0;
    _listView.bottomInset = 12.0;

    __weak typeof(self) weakSelf = self;
    _listView.onReachTop = ^{
        WATimelineView *strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_isLoadingOlder) return;
        if (!strongSelf->_store.hasMoreOlderMessagesForActiveChat) return;
        strongSelf->_isLoadingOlder = YES;
        NSUInteger added = [strongSelf->_store loadOlderMessagesForActiveChat];
        if (added > 0) {
            [strongSelf _rebuildDisplayedMessagesFromStore];
            [strongSelf->_listView reloadDataPreservingTopAnchorAfterPrependingCount:added];
        }
        strongSelf->_isLoadingOlder = NO;
    };

    _listView.onScrollPositionChange = ^(BOOL isNearBottom) {
        WATimelineView *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf _updateScrollToBottomVisibility:!isNearBottom];
    };
    [self addSubview:_listView];

    _emptyPillView = [[WATimelineEmptyPillView alloc] initWithFrame:NSZeroRect];
    _emptyPillView.textEngine = _textEngine;
    _emptyPillView.hidden = YES;
    [self addSubview:_emptyPillView];

    // Floating 38pt circular Liquid Glass Scroll-to-Bottom FAB
    _scrollToBottomButton = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 0.0, 38.0, 38.0)
                                                      title:nil icon:WAIconDownArrow
                                                    hasIcon:YES style:WAButtonStyleIcon];
    _scrollToBottomButton.accessibilityTitle = @"Scroll to bottom";
    _scrollToBottomButton.onPress = ^{
        WATimelineView *strongSelf = weakSelf;
        [strongSelf->_listView scrollToBottomAnimated:YES];
    };
    _scrollToBottomHost = MCCreateGlassSurface(NSMakeRect(0.0, 0.0, 38.0, 38.0),
                                               19.0, MCGlassSurfaceControl, _scrollToBottomButton);
    _scrollToBottomHost.hidden = YES;
    _showingScrollToBottomButton = NO;
    [self addSubview:_scrollToBottomHost];

    if (_audioPlayer) [self _attachAudioCallbackIfNeeded];

    [_store addObserver:self];
    [self _syncEmptyPill];
    [self _layoutSubcomponents];
    return self;
}

- (void)_attachAudioCallbackIfNeeded {
    if (!_audioPlayer || _installedAudioCallback) return;
    __weak typeof(self) weakSelf = self;
    WAAudioPTTStateBlock callback = ^(NSString * _Nullable messageID, BOOL isPlaying, double currentTimeSec, double durationSec) {
        WATimelineView *strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *prevID = strongSelf->_playingMessageID;
        strongSelf->_playingMessageID = [messageID copy];
        strongSelf->_audioIsPlaying = isPlaying;
        strongSelf->_audioCurrentTime = currentTimeSec;
        strongSelf->_audioDuration = durationSec;

        NSMutableSet<NSString *> *keys = [NSMutableSet setWithCapacity:2];
        if (prevID.length && ![prevID isEqualToString:messageID] && strongSelf->_indexByMsgID[prevID]) {
            [keys addObject:prevID];
        }
        if (messageID.length && strongSelf->_indexByMsgID[messageID]) {
            [keys addObject:messageID];
        }
        if (keys.count > 0) [strongSelf->_listView refreshKeys:keys];
    };
    _installedAudioCallback = [callback copy];
    _audioPlayer.onStateChange = _installedAudioCallback;
}

- (WAAudioPTTPlayer *)_ensureAudioPlayer {
    if (!_audioPlayer) {
        _audioPlayer = [WAAudioPTTPlayer sharedPlayer];
        _playingMessageID = [_audioPlayer.playingMessageID copy];
        _audioIsPlaying = _audioPlayer.isPlaying;
        _audioCurrentTime = _audioPlayer.currentTimeSec;
        _audioDuration = _audioPlayer.durationSec;
        [self _attachAudioCallbackIfNeeded];
    }
    return _audioPlayer;
}

- (void)dealloc {
    [_store removeObserver:self];
    if (_installedAudioCallback && _audioPlayer.onStateChange == _installedAudioCallback) {
        _audioPlayer.onStateChange = nil;
    }
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)_syncCanvasBackground {
    if (self.layer) self.layer.backgroundColor = WATimelineCanvasPatternColor(MCAppearanceIsDark(self.effectiveAppearance));
}
- (void)updateLayer { [self _syncCanvasBackground]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self _syncCanvasBackground]; }

- (void)setComposerBottomInset:(CGFloat)composerBottomInset {
    CGFloat clamped = MAX(0.0, composerBottomInset);
    if (fabs(_composerBottomInset - clamped) < 0.01) return;
    BOOL wasNearBottom = _hasPerformedInitialLoad && _listView.isNearBottom;
    _composerBottomInset = clamped;
    _listView.bottomInset = (clamped > 0.0) ? (clamped + 10.0) : 12.0;
    [self _layoutSubcomponents];
    if (wasNearBottom && _displayedMessages.count > 0) [_listView scrollToBottomAnimated:NO];
}

- (NSUInteger)visibleRowCount { return _listView.visibleRowCount; }
- (NSUInteger)pooledRowCount { return _listView.pooledRowCount; }

- (void)layout {
    [super layout];
    [self _layoutSubcomponents];
    if (!_hasPerformedInitialLoad && NSWidth(self.bounds) > 0.0) [self reloadActiveChatScrollingToBottom:YES];
}

- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self _layoutSubcomponents]; }

- (void)_layoutEmptyPill {
    if (_emptyPillView.hidden) return;
    CGRect bounds = self.bounds;
    NSString *hint = _emptyPillView.text;
    if (!hint.length || bounds.size.width <= 0.0 || bounds.size.height <= 0.0) return;

    const WATypographyScale *typo = WAThemeTypography();
    CGFloat hintW = MIN(MAX(100.0, ceil([_textEngine measureSingleLineWidth:hint style:typo->pill]) + 28.0),
                        MAX(100.0, bounds.size.width - 32.0));
    CGFloat visibleH = MAX(28.0, bounds.size.height - _composerBottomInset);
    _emptyPillView.frame = CGRectMake(floor((bounds.size.width - hintW) * 0.5),
                                      floor((visibleH - 28.0) * 0.5), hintW, 28.0);
}

- (void)_syncEmptyPill {
    if (_displayedMessages.count > 0) {
        _emptyPillView.hidden = YES;
        return;
    }
    NSString *hint = _store.activeChatJID.length ? @"No messages yet" : @"Select a chat to start messaging";
    if (![_emptyPillView.text isEqualToString:hint]) {
        _emptyPillView.text = hint;
        [_emptyPillView setNeedsDisplay:YES];
    }
    _emptyPillView.hidden = NO;
    [self _layoutEmptyPill];
}

- (void)_layoutSubcomponents {
    CGRect bounds = self.bounds;
    _listView.frame = bounds;
    _listView.bottomInset = (_composerBottomInset > 0.0) ? (_composerBottomInset + 10.0) : 12.0;

    const CGFloat fabSize = 38.0;
    _scrollToBottomHost.frame = CGRectMake(MAX(12.0, bounds.size.width - fabSize - 18.0),
                                           MAX(12.0, bounds.size.height - _composerBottomInset - fabSize - 14.0),
                                           fabSize, fabSize);
    [self _layoutEmptyPill];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _syncCanvasBackground];
    [_emptyPillView setNeedsDisplay:YES];
    [_scrollToBottomButton setNeedsDisplay:YES];
    if (_hasPerformedInitialLoad) MCMarkNeedsDisplayRecursively(_listView);
}

- (void)_updateScrollToBottomVisibility:(BOOL)shouldShow {
    BOOL effectiveShow = shouldShow && (_displayedMessages.count > 0);
    if (_showingScrollToBottomButton == effectiveShow) return;
    _showingScrollToBottomButton = effectiveShow;
    _scrollToBottomHost.hidden = !effectiveShow;
}

#pragma mark - File Drag & Drop

- (NSArray<NSString *> *)_draggedFilePathsFromSender:(id<NSDraggingInfo>)sender {
    NSArray<NSURL *> *urls = [sender.draggingPasteboard readObjectsForClasses:@[ [NSURL class] ]
                                                                      options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }];
    if (!urls.count) return @[];
    NSMutableArray<NSString *> *paths = [NSMutableArray arrayWithCapacity:urls.count];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *url in urls) {
        if (!url.isFileURL || !url.path.length) continue;
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:url.path isDirectory:&isDir] && !isDir) {
            [paths addObject:url.path];
        }
    }
    return paths;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return (_store.activeChatJID.length && [self _draggedFilePathsFromSender:sender].count > 0)
        ? NSDragOperationCopy : NSDragOperationNone;
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender { return [self draggingEntered:sender]; }

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    if (!_store.activeChatJID.length) return NO;
    NSArray<NSString *> *paths = [self _draggedFilePathsFromSender:sender];
    if (!paths.count) return NO;
    for (NSString *path in paths) [self.navigator sendMediaAtPath:path caption:nil];
    return YES;
}

#pragma mark - Data Preparation

- (uint8_t)_flagsForIndex:(NSUInteger)index {
    if (index >= _rowFlags.length) return (kWARowFlagFirstInGroup | kWARowFlagLastInGroup);
    return ((const uint8_t *)_rowFlags.bytes)[index];
}

- (void)_rebuildDisplayedMessagesFromStore {
    NSArray<WAMessage *> *msgs = [_store.activeMessages copy] ?: @[];
    _displayedMessages = msgs;
    [_indexByMsgID removeAllObjects];

    WAChat *activeChat = _store.activeChat;
    _isGroupChat = activeChat ? activeChat.isGroup : WAIsGroupJID(_store.activeChatJID);

    NSUInteger count = msgs.count;
    _rowFlags.length = count;
    uint8_t *flags = (count > 0) ? (uint8_t *)_rowFlags.mutableBytes : NULL;

    int64_t prevDay = -1;
    for (NSUInteger i = 0; i < count; i++) {
        WAMessage *msg = msgs[i];
        _indexByMsgID[msg.msgID] = @(i);

        int64_t day = WALocalDayKeyFromMs(msg.timestampMs);
        BOOL showDate = (i == 0) || (day != prevDay);
        prevDay = day;

        BOOL samePrev = (i > 0) && WAMessagesShareSenderRun(msgs[i - 1], msg, _isGroupChat, !showDate);
        BOOL isFirst = !samePrev;
        BOOL showSender = (_isGroupChat && !msg.fromMe && msg.kind != WAMessageKindSystem && isFirst);

        uint8_t f = 0;
        if (showDate) f |= kWARowFlagShowDate;
        if (showSender) f |= kWARowFlagShowSender;
        if (isFirst) f |= kWARowFlagFirstInGroup;
        flags[i] = f;
    }

    for (NSUInteger i = 0; i < count; i++) {
        BOOL nextStartsGroup = (i + 1 >= count) || ((flags[i + 1] & kWARowFlagFirstInGroup) != 0);
        if (nextStartsGroup) {
            flags[i] |= kWARowFlagLastInGroup;
        }
    }
    [self _syncEmptyPill];
}

#pragma mark - Public API

- (void)reloadActiveChatScrollingToBottom:(BOOL)scrollBottom {
    _hasPerformedInitialLoad = YES;
    _loadedChatJID = [_store.activeChatJID copy];
    [self _rebuildDisplayedMessagesFromStore];
    [_listView reloadData];
    if (_pendingScrollToMessageID.length) {
        NSNumber *idx = _indexByMsgID[_pendingScrollToMessageID];
        if (idx) {
            _pendingScrollToMessageID = nil;
            [_listView scrollToRowAtIndex:idx.unsignedIntegerValue animated:NO];
            [self _updateScrollToBottomVisibility:!_listView.isNearBottom];
            return;
        }
    }
    if (scrollBottom && _displayedMessages.count > 0) {
        [_listView scrollToBottomAnimated:NO];
    }
    [self _updateScrollToBottomVisibility:!_listView.isNearBottom];
}

- (void)reloadActiveChatTargetingMessageID:(NSString *)msgID {
    _pendingScrollToMessageID = [msgID copy];
    [self reloadActiveChatScrollingToBottom:NO];
}

- (void)scrollToMessageID:(NSString *)msgID {
    if (!msgID.length) return;
    NSNumber *idx = _indexByMsgID[msgID];
    if (idx) {
        _pendingScrollToMessageID = nil;
        [_listView scrollToRowAtIndex:idx.unsignedIntegerValue animated:YES];
        [self _updateScrollToBottomVisibility:!_listView.isNearBottom];
    } else {
        _pendingScrollToMessageID = [msgID copy];
    }
}

- (void)releaseRowResources { [_listView releaseRowResources]; }
- (void)releaseResources { [self releaseRowResources]; }

- (void)_autoDownloadVisibleImageIfNeeded:(WAMessage *)msg {
    if (_store.connectionState != WAConnectionConnected) return;
    if (msg.kind != WAMessageKindImage && msg.kind != WAMessageKindSticker) return;
    if (!msg.media.directPath.length || !msg.msgID.length) return;
    if (msg.media.fileLength > 15ULL * 1024ULL * 1024ULL) return;
    if (msg.media.localPath.length > 0 && [NSFileManager.defaultManager fileExistsAtPath:msg.media.localPath]) return;
    NSString *dlKey = [NSString stringWithFormat:@"%@\x1F%@", msg.chatJID ?: @"", msg.msgID];
    if ([_autoRequestedMediaKeys containsObject:dlKey]) return;
    if (_autoRequestedMediaKeys.count >= 512) [_autoRequestedMediaKeys removeAllObjects];
    [_autoRequestedMediaKeys addObject:dlKey];
    [self.navigator requestDownloadMediaForMessage:msg];
}

- (void)_syncCompletedAudioDownloadsFromMessages:(NSArray<WAMessage *> *)msgs {
    if (!_downloadingMessageIDs.count && !_pendingAutoPlayMsgID.length) return;
    for (WAMessage *m in msgs) {
        if (!m.msgID.length || !m.media.localPath.length) continue;
        [_downloadingMessageIDs removeObject:m.msgID];
        if (_pendingAutoPlayMsgID && [_pendingAutoPlayMsgID isEqualToString:m.msgID]) {
            _pendingAutoPlayMsgID = nil;
            [[self _ensureAudioPlayer] playFileAtPath:m.media.localPath messageID:m.msgID];
        }
    }
}

#pragma mark - WAChangeObserver

- (void)storeChanged:(WAChange *)change {
    if (!change || change.isEmpty) return;

    if (change.connectionChanged && _store.connectionState == WAConnectionConnected && _hasPerformedInitialLoad) {
        for (NSUInteger i = 0; i < _displayedMessages.count; i++) {
            if ([_listView visibleRowAtIndex:i] != nil) {
                [self _autoDownloadVisibleImageIfNeeded:_displayedMessages[i]];
            }
        }
    }

    // Refresh mounted group sender avatars when a contact's avatar finishes downloading.
    if (!change.activeChatChanged && !change.messagesChanged) {
        if (_hasPerformedInitialLoad && _isGroupChat && change.chatsChanged && change.changedChatJIDs.count > 0) {
            NSMutableSet<NSString *> *avatarMsgKeys = nil;
            for (WAMessage *m in _displayedMessages) {
                if (!m.fromMe && m.senderJID.length && [change.changedChatJIDs containsObject:m.senderJID]) {
                    if (!avatarMsgKeys) avatarMsgKeys = [NSMutableSet set];
                    [avatarMsgKeys addObject:m.msgID];
                }
            }
            if (avatarMsgKeys.count > 0) [_listView refreshKeys:avatarMsgKeys];
        }
        return;
    }

    if (!_hasPerformedInitialLoad) {
        if (NSWidth(self.bounds) <= 0.0) return;
        [self reloadActiveChatScrollingToBottom:!_pendingScrollToMessageID.length];
        return;
    }

    NSString *activeJID = _store.activeChatJID;
    BOOL sameLoadedChat = ((_loadedChatJID == activeJID) ||
                           (_loadedChatJID && activeJID && [_loadedChatJID isEqualToString:activeJID]));

    if (change.activeChatChanged) {
        if (_pendingScrollToMessageID.length) {
            [self reloadActiveChatScrollingToBottom:NO];
            return;
        }
        if (!sameLoadedChat) {
            _pendingAutoPlayMsgID = nil;
            [self reloadActiveChatScrollingToBottom:YES];
            return;
        }
        if (!change.messagesChanged) return;
    }

    if (!activeJID.length) return;

    BOOL activeAffected = (change.changedChatJIDs && [change.changedChatJIDs containsObject:activeJID]) ||
                          change.changedMessageIDs.count > 0;
    if (!activeAffected && !change.activeChatChanged) return;

    NSArray<WAMessage *> *latest = _store.activeMessages;
    NSArray<WAMessage *> *previous = _displayedMessages;

    // Fast path 1: identical message IDs in identical order -> in-place refreshKeys: or targeted height reloadRowAtIndex:.
    if (latest.count == previous.count) {
        BOOL sameOrder = YES;
        for (NSUInteger i = 0; i < latest.count; i++) {
            if (![latest[i].msgID isEqualToString:previous[i].msgID]) {
                sameOrder = NO;
                break;
            }
        }
        if (sameOrder) {
            NSSet<NSString *> *changedIDs = change.changedMessageIDs;
            NSMutableSet<NSString *> *inPlaceKeys = nil;
            NSMutableIndexSet *remeasureIndexes = nil;

            for (NSUInteger i = 0; i < latest.count; i++) {
                WAMessage *m = latest[i];
                WAMessage *old = previous[i];
                if ((changedIDs.count > 0 && [changedIDs containsObject:m.msgID]) || (m != old)) {
                    if (WAMessageLayoutMayHaveChanged(old, m)) {
                        if (!remeasureIndexes) remeasureIndexes = [NSMutableIndexSet indexSet];
                        [remeasureIndexes addIndex:i];
                    } else {
                        if (!inPlaceKeys) inPlaceKeys = [NSMutableSet set];
                        [inPlaceKeys addObject:m.msgID];
                    }
                }
            }
            if (!inPlaceKeys.count && !remeasureIndexes.count) return;

            [self _rebuildDisplayedMessagesFromStore];
            [self _syncCompletedAudioDownloadsFromMessages:_displayedMessages];
            if (inPlaceKeys.count > 0) [_listView refreshKeys:inPlaceKeys];
            if (remeasureIndexes.count > 0) {
                [remeasureIndexes enumerateIndexesUsingBlock:^(NSUInteger idx, BOOL *stop) {
                    [self->_listView reloadRowAtIndex:idx];
                }];
            }
            return;
        }
    }

    // Fast path 2: pure prepend of older history messages.
    if (previous.count > 0 && latest.count > previous.count) {
        NSUInteger delta = latest.count - previous.count;
        if ([latest[delta].msgID isEqualToString:previous.firstObject.msgID] &&
            [latest.lastObject.msgID isEqualToString:previous.lastObject.msgID]) {
            [self _rebuildDisplayedMessagesFromStore];
            [_listView reloadDataPreservingTopAnchorAfterPrependingCount:delta];
            return;
        }
    }

    [self _rebuildDisplayedMessagesFromStore];
    [self _syncCompletedAudioDownloadsFromMessages:_displayedMessages];
    if (_pendingScrollToMessageID.length) {
        NSNumber *idx = _indexByMsgID[_pendingScrollToMessageID];
        if (idx) {
            _pendingScrollToMessageID = nil;
            [_listView reloadData];
            [_listView scrollToRowAtIndex:idx.unsignedIntegerValue animated:NO];
            [self _updateScrollToBottomVisibility:!_listView.isNearBottom];
            return;
        }
    }
    [_listView reloadDataPreservingBottomOffset];
    [self _updateScrollToBottomVisibility:!_listView.isNearBottom];
}

#pragma mark - WAMessageRowDelegate

- (void)_requestAudioDownloadForMessage:(WAMessage *)message {
    if (message.msgID.length) {
        [_downloadingMessageIDs addObject:message.msgID];
        _pendingAutoPlayMsgID = [message.msgID copy];
        [_listView refreshKeys:[NSSet setWithObject:message.msgID]];
    }
    [self.navigator requestDownloadMediaForMessage:message];
}

- (void)_handleTapMediaForMessage:(WAMessage *)message {
    if (!message.media) return;
    BOOL hasLocalFile = (message.media.localPath.length > 0 &&
                         [NSFileManager.defaultManager fileExistsAtPath:message.media.localPath]);
    if (hasLocalFile || (message.media.localPath.length > 0 && !message.media.directPath.length)) {
        id<WANavigator> nav = self.navigator;
        if ([nav respondsToSelector:@selector(openMediaLightboxForMessage:)]) {
            [nav openMediaLightboxForMessage:message];
        } else {
            [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:message.media.localPath]];
        }
    } else {
        [self.navigator requestDownloadMediaForMessage:message];
    }
}

- (void)messageRow:(WAMessageRowView *)row didClickMediaForMessage:(WAMessage *)message { [self _handleTapMediaForMessage:message]; }

- (void)messageRow:(WAMessageRowView *)row didToggleAudioForMessage:(WAMessage *)message {
    if (!message.media) return;
    if (message.media.localPath.length == 0) { [self _requestAudioDownloadForMessage:message]; return; }
    _pendingAutoPlayMsgID = nil;
    WAAudioPTTPlayer *player = [self _ensureAudioPlayer];
    if ([player.playingMessageID isEqualToString:message.msgID]) {
        if (player.isPlaying) [player pause]; else [player resume];
    } else if (![player playFileAtPath:message.media.localPath messageID:message.msgID] &&
               ![NSFileManager.defaultManager fileExistsAtPath:message.media.localPath]) {
        [self _requestAudioDownloadForMessage:message];
    }
}

- (void)messageRow:(WAMessageRowView *)row didSeekAudioForMessage:(WAMessage *)message fraction:(double)fraction {
    if (!message.media.localPath.length) { [self _requestAudioDownloadForMessage:message]; return; }
    _pendingAutoPlayMsgID = nil;
    WAAudioPTTPlayer *player = [self _ensureAudioPlayer];
    if (![player.playingMessageID isEqualToString:message.msgID] &&
        ![player playFileAtPath:message.media.localPath messageID:message.msgID]) {
        if (![NSFileManager.defaultManager fileExistsAtPath:message.media.localPath]) [self _requestAudioDownloadForMessage:message];
        return;
    }
    [player seekToFraction:fraction];
}

- (void)messageRowDidCycleAudioRate:(WAMessageRowView *)row {
    WAAudioPTTPlayer *player = [self _ensureAudioPlayer];
    float cur = player.playbackRate;
    player.playbackRate = (cur < 1.25f) ? 1.5f : ((cur < 1.75f) ? 2.0f : 1.0f);
    NSMutableSet<NSString *> *audioKeys = [NSMutableSet set];
    for (WAMessage *m in _displayedMessages) {
        if (m.kind == WAMessageKindPTT || m.kind == WAMessageKindAudio) [audioKeys addObject:m.msgID];
    }
    if (audioKeys.count > 0) [_listView refreshKeys:audioKeys];
}

- (nullable NSMenu *)messageRow:(WAMessageRowView *)row contextMenuForMessage:(WAMessage *)message {
    return [self _contextMenuForMessage:message anchorView:row];
}

- (void)messageRow:(WAMessageRowView *)row didClickReactForMessage:(WAMessage *)message fromView:(NSView *)anchorView {
    id<WANavigator> nav = self.navigator;
    if ([nav respondsToSelector:@selector(openQuickReactionBarForMessage:fromView:)]) [nav openQuickReactionBarForMessage:message fromView:anchorView ?: row];
    else if ([nav respondsToSelector:@selector(openEmojiPickerForMessage:fromView:)]) [nav openEmojiPickerForMessage:message fromView:anchorView ?: row];
}

- (void)messageRow:(WAMessageRowView *)row didClickReplyForMessage:(WAMessage *)message {
    (void)row;
    if (!message.replyToID.length) return;
    if (_indexByMsgID[message.replyToID]) { [self scrollToMessageID:message.replyToID]; return; }
    id<WANavigator> nav = self.navigator;
    if (message.chatJID.length && [nav respondsToSelector:@selector(selectChatWithJID:jumpToMessageID:)]) {
        [nav selectChatWithJID:message.chatJID jumpToMessageID:message.replyToID];
    } else {
        [self scrollToMessageID:message.replyToID];
    }
}

- (void)messageRow:(WAMessageRowView *)row didRequestContextMenuForMessage:(WAMessage *)message atPoint:(NSPoint)point {
    NSMenu *menu = [self _contextMenuForMessage:message anchorView:row];
    if (menu) [menu popUpMenuPositioningItem:nil atLocation:point inView:row];
}

- (void)messageRow:(WAMessageRowView *)row didClickStartChatWithPhone:(NSString *)phone {
    (void)row;
    if (phone.length && [self.navigator respondsToSelector:@selector(startChatWithPhone:)]) {
        [self.navigator startChatWithPhone:phone];
    }
}

- (void)messageRow:(WAMessageRowView *)row didClickOpenLocationLatitude:(double)lat longitude:(double)lng label:(nullable NSString *)label {
    (void)row;
    if ([self.navigator respondsToSelector:@selector(openLocationLatitude:longitude:label:)]) {
        [self.navigator openLocationLatitude:lat longitude:lng label:label];
    }
}

- (void)messageRow:(WAMessageRowView *)row didClickOpenURLString:(NSString *)urlString {
    (void)row;
    if (!urlString.length) return;
    if ([self.navigator respondsToSelector:@selector(openURLString:)]) {
        [self.navigator openURLString:urlString];
    } else {
        NSURL *u = [NSURL URLWithString:urlString];
        if (u) [[NSWorkspace sharedWorkspace] openURL:u];
    }
}

#pragma mark - MCVirtualListDataSource

- (NSUInteger)numberOfRowsInListView:(MCVirtualListView *)listView { return _displayedMessages.count; }
- (NSString *)listView:(MCVirtualListView *)listView keyForRowAtIndex:(NSUInteger)index {
    return (index < _displayedMessages.count) ? _displayedMessages[index].msgID : @"";
}

- (CGFloat)listView:(MCVirtualListView *)listView heightForRowAtIndex:(NSUInteger)index width:(CGFloat)width {
    if (index >= _displayedMessages.count) return 44.0;
    uint8_t f = [self _flagsForIndex:index];
    return [_textEngine measureMessage:_displayedMessages[index] maxRowWidth:width
                        showDateHeader:(f & kWARowFlagShowDate) != 0 showSenderName:(f & kWARowFlagShowSender) != 0
                        isFirstInGroup:(f & kWARowFlagFirstInGroup) != 0 isLastInGroup:(f & kWARowFlagLastInGroup) != 0
                           isGroupChat:_isGroupChat].totalHeight;
}

- (MCVirtualListRowView *)listView:(MCVirtualListView *)listView viewForRowAtIndex:(NSUInteger)index
                        reusedView:(nullable MCVirtualListRowView *)reusedView {
    WAMessageRowView *row = [reusedView isKindOfClass:[WAMessageRowView class]]
        ? (WAMessageRowView *)reusedView : [[WAMessageRowView alloc] initWithFrame:NSZeroRect];
    row.delegate = self;
    row.textEngine = _textEngine;
    if (index >= _displayedMessages.count) return row;

    WAMessage *msg = _displayedMessages[index];
    uint8_t f = [self _flagsForIndex:index];
    BOOL isFirst = (f & kWARowFlagFirstInGroup) != 0;
    BOOL isActiveAudio = [_playingMessageID isEqualToString:msg.msgID];

    NSString *senderAvatarPath = nil;
    if (_isGroupChat && !msg.fromMe && isFirst && msg.senderJID.length > 0) {
        senderAvatarPath = [_store avatarPathForJID:msg.senderJID];
        if (!senderAvatarPath.length) [self.navigator requestAvatarForJID:msg.senderJID];
    }
    [self _autoDownloadVisibleImageIfNeeded:msg];

    row.isAudioDownloading = (msg.msgID.length > 0 && [_downloadingMessageIDs containsObject:msg.msgID]);
    [row configureWithMessage:msg showDateHeader:(f & kWARowFlagShowDate) != 0
               showSenderName:(f & kWARowFlagShowSender) != 0 isFirstInGroup:isFirst
                isLastInGroup:(f & kWARowFlagLastInGroup) != 0 isGroupChat:_isGroupChat
             senderAvatarPath:senderAvatarPath isAudioActive:isActiveAudio
               isAudioPlaying:(isActiveAudio && _audioIsPlaying)
             audioCurrentTime:(isActiveAudio ? _audioCurrentTime : 0.0)
                audioDuration:(isActiveAudio ? _audioDuration : (double)msg.media.durationSec)
            audioPlaybackRate:(_audioPlayer ? _audioPlayer.playbackRate : 1.0f)];
    return row;
}

- (nullable NSMenu *)listView:(MCVirtualListView *)listView contextMenuForIndex:(NSUInteger)index {
    if (index >= _displayedMessages.count) return nil;
    return [self _contextMenuForMessage:_displayedMessages[index] anchorView:[_listView visibleRowAtIndex:index] ?: (NSView *)self];
}

#pragma mark - Context Menu

enum {
    kWAMsgMenuReply = 1, kWAMsgMenuReact, kWAMsgMenuQuickReact, kWAMsgMenuForward,
    kWAMsgMenuStar, kWAMsgMenuPin, kWAMsgMenuCopy, kWAMsgMenuEdit,
    kWAMsgMenuMedia, kWAMsgMenuFavoriteSticker, kWAMsgMenuDeleteMe, kWAMsgMenuDeleteAll,
};

- (NSMenuItem *)_menuItemTitle:(NSString *)title tag:(NSInteger)tag object:(nullable id)obj {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(_handleMessageMenuAction:) keyEquivalent:@""];
    item.target = self; item.tag = tag; item.representedObject = obj;
    return item;
}

- (nullable NSMenu *)_contextMenuForMessage:(WAMessage *)msg anchorView:(nullable NSView *)anchorView {
    if (!msg || msg.kind == WAMessageKindSystem) return nil;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Message"];

    if (msg.kind != WAMessageKindRevoked) {
        [menu addItem:[self _menuItemTitle:@"Reply" tag:kWAMsgMenuReply object:msg]];
        [menu addItem:[self _menuItemTitle:@"React..." tag:kWAMsgMenuReact
                                    object:@{ @"message": msg, @"anchor": anchorView ?: self }]];

        NSMenuItem *quickParent = [[NSMenuItem alloc] initWithTitle:@"Quick Reactions" action:nil keyEquivalent:@""];
        NSMenu *quickMenu = [[NSMenu alloc] initWithTitle:@"Quick Reactions"];
        for (NSString *emoji in @[ @"👍", @"❤️", @"😂", @"😮", @"😢", @"🙏" ]) {
            [quickMenu addItem:[self _menuItemTitle:emoji tag:kWAMsgMenuQuickReact
                                             object:@{ @"message": msg, @"emoji": emoji }]];
        }
        quickParent.submenu = quickMenu;
        [menu addItem:quickParent];

        [menu addItem:[self _menuItemTitle:@"Forward..." tag:kWAMsgMenuForward object:msg]];
        [menu addItem:[self _menuItemTitle:(msg.starred ? @"Unstar" : @"Star") tag:kWAMsgMenuStar object:msg]];
        [menu addItem:[self _menuItemTitle:(msg.pinnedInChat ? @"Unpin" : @"Pin") tag:kWAMsgMenuPin object:msg]];

        NSString *copyable = msg.text.length ? msg.text : msg.caption;
        if (copyable.length > 0) [menu addItem:[self _menuItemTitle:@"Copy Text" tag:kWAMsgMenuCopy object:copyable]];
        if (msg.fromMe && msg.kind == WAMessageKindText) [menu addItem:[self _menuItemTitle:@"Edit" tag:kWAMsgMenuEdit object:msg]];
        if (msg.kind == WAMessageKindSticker) {
            BOOL isFav = [self.navigator respondsToSelector:@selector(isStickerMessageFavorited:)]
                ? [self.navigator isStickerMessageFavorited:msg] : NO;
            [menu addItem:[self _menuItemTitle:(isFav ? @"Remove Sticker from Favorites" : @"Add Sticker to Favorites")
                                           tag:kWAMsgMenuFavoriteSticker object:msg]];
        }
        if (msg.media) {
            [menu addItem:[self _menuItemTitle:(msg.media.localPath.length > 0 ? @"Open Media" : @"Download Media")
                                           tag:kWAMsgMenuMedia object:msg]];
        }
        [menu addItem:[NSMenuItem separatorItem]];
    }

    [menu addItem:[self _menuItemTitle:@"Delete for Me" tag:kWAMsgMenuDeleteMe object:msg]];
    if (msg.fromMe && msg.kind != WAMessageKindRevoked) {
        [menu addItem:[self _menuItemTitle:@"Delete for Everyone" tag:kWAMsgMenuDeleteAll object:msg]];
    }
    return menu;
}

- (void)_handleMessageMenuAction:(NSMenuItem *)sender {
    id obj = sender.representedObject;
    id<WANavigator> nav = self.navigator;
    switch (sender.tag) {
        case kWAMsgMenuReply: if ([obj isKindOfClass:[WAMessage class]]) [nav beginReplyToMessage:obj]; break;
        case kWAMsgMenuReact:
            if ([obj isKindOfClass:[NSDictionary class]] && [nav respondsToSelector:@selector(openEmojiPickerForMessage:fromView:)]) {
                WAMessage *m = obj[@"message"];
                NSView *anchor = [obj[@"anchor"] isKindOfClass:[NSView class]] ? obj[@"anchor"] : self;
                if ([m isKindOfClass:[WAMessage class]]) [nav openEmojiPickerForMessage:m fromView:anchor];
            }
            break;
        case kWAMsgMenuQuickReact:
            if ([obj isKindOfClass:[NSDictionary class]]) {
                WAMessage *m = obj[@"message"]; NSString *emoji = obj[@"emoji"];
                if ([m isKindOfClass:[WAMessage class]] && [emoji isKindOfClass:[NSString class]] && emoji.length) [nav sendReaction:emoji toMessage:m];
            }
            break;
        case kWAMsgMenuForward: if ([obj isKindOfClass:[WAMessage class]] && [nav respondsToSelector:@selector(openForwardSheetForMessage:)]) [nav openForwardSheetForMessage:obj]; break;
        case kWAMsgMenuStar:
            if ([obj isKindOfClass:[WAMessage class]]) {
                WAMessage *m = obj;
                if ([nav respondsToSelector:@selector(toggleStarMessage:)]) [nav toggleStarMessage:m];
                else [_store setMessageStarred:!m.starred forChat:m.chatJID msgID:m.msgID];
            }
            break;
        case kWAMsgMenuPin:
            if ([obj isKindOfClass:[WAMessage class]]) {
                WAMessage *m = obj;
                if ([nav respondsToSelector:@selector(togglePinMessage:)]) [nav togglePinMessage:m];
                else [_store setMessagePinned:!m.pinnedInChat forChat:m.chatJID msgID:m.msgID];
            }
            break;
        case kWAMsgMenuEdit: if ([obj isKindOfClass:[WAMessage class]] && [nav respondsToSelector:@selector(beginEditMessage:)]) [nav beginEditMessage:obj]; break;
        case kWAMsgMenuCopy:
            if ([obj isKindOfClass:[NSString class]] && [(NSString *)obj length]) {
                NSPasteboard *pb = [NSPasteboard generalPasteboard]; [pb clearContents]; [pb setString:obj forType:NSPasteboardTypeString];
            }
            break;
        case kWAMsgMenuMedia: if ([obj isKindOfClass:[WAMessage class]]) [self _handleTapMediaForMessage:obj]; break;
        case kWAMsgMenuFavoriteSticker:
            if ([obj isKindOfClass:[WAMessage class]] && [nav respondsToSelector:@selector(toggleFavoriteStickerForMessage:)]) {
                [nav toggleFavoriteStickerForMessage:obj];
            }
            break;
        case kWAMsgMenuDeleteMe: if ([obj isKindOfClass:[WAMessage class]]) [nav deleteMessage:obj forEveryone:NO]; break;
        case kWAMsgMenuDeleteAll: if ([obj isKindOfClass:[WAMessage class]]) [nav deleteMessage:obj forEveryone:YES]; break;
        default: break;
    }
}

@end
