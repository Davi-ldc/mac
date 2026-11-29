// Chat list item model and pure-CoreGraphics virtualized row view using unified 88px avatar decoding.
#import "ui/chat_row.h"

#import "mc_image.h"
#import "mc_view.h"
#import "ui/icons.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>

#pragma mark - WAChatListItem

@implementation WAChatListItem

+ (instancetype)itemWithChat:(WAChat *)chat {
    WAChatListItem *item = [WAChatListItem new];
    item->_kind = WAChatListItemKindChat;
    item->_chat = chat;
    item->_chatTitle = [chat.displayTitle copy];
    item->_avatarPath = [chat.avatarPath copy];
    item->_rowKey = [chat.jid copy] ?: @"";
    item->_rowHeight = WAThemeMetrics()->chatRowHeight;
    return item;
}

+ (instancetype)itemWithSearchHit:(WASearchHit *)hit
                        chatTitle:(nullable NSString *)chatTitle
                       avatarPath:(nullable NSString *)avatarPath {
    WAChatListItem *item = [WAChatListItem new];
    item->_kind = WAChatListItemKindSearchHit;
    item->_searchHit = hit;
    NSString *resolvedTitle = chatTitle.length
        ? chatTitle
        : (hit.chatName.length ? hit.chatName : (WAFormatPhoneFromJID(hit.chatJID) ?: hit.chatJID));
    item->_chatTitle = [resolvedTitle copy];
    item->_avatarPath = [avatarPath copy];
    item->_rowKey = [NSString stringWithFormat:@"hit:%@:%@", hit.chatJID, hit.msgID];
    item->_rowHeight = WAThemeMetrics()->searchHitRowHeight;
    return item;
}

+ (instancetype)itemWithSectionTitle:(NSString *)title key:(NSString *)key {
    WAChatListItem *item = [WAChatListItem new];
    item->_kind = WAChatListItemKindSectionHeader;
    item->_sectionTitle = [title copy];
    item->_rowKey = [NSString stringWithFormat:@"sec:%@", key];
    item->_rowHeight = WAThemeMetrics()->sectionHeaderHeight;
    return item;
}

+ (instancetype)itemWithArchivedCount:(NSInteger)count {
    WAChatListItem *item = [WAChatListItem new];
    item->_kind = WAChatListItemKindArchivedBanner;
    item->_sectionTitle = @"Archived";
    item->_badgeCount = count;
    item->_rowKey = @"archived:banner";
    item->_rowHeight = 43.0;
    return item;
}

@end

#pragma mark - WAChatRowView

static void WAFillRoundedRectToken(CGContextRef ctx, CGRect rect, CGFloat radius, WAColorToken token) {
    CGColorRef color = WAColorCreateCG(token);
    MCFillRoundedRect(ctx, rect, radius, color);
    CGColorRelease(color);
}

static BOOL WAMediaKindIconAndFallback(WAMessageKind kind, WAIconName *outIcon, NSString * __autoreleasing *outFallback) {
    switch (kind) {
        case WAMessageKindImage:
            if (outIcon) *outIcon = WAIconPhoto;
            if (outFallback) *outFallback = @"Photo";
            return YES;
        case WAMessageKindVideo:
            if (outIcon) *outIcon = WAIconVideo;
            if (outFallback) *outFallback = @"Video";
            return YES;
        case WAMessageKindPTT:
            if (outIcon) *outIcon = WAIconMic;
            if (outFallback) *outFallback = @"Voice message";
            return YES;
        case WAMessageKindAudio:
            if (outIcon) *outIcon = WAIconMic;
            if (outFallback) *outFallback = @"Audio";
            return YES;
        case WAMessageKindDocument:
            if (outIcon) *outIcon = WAIconDocument;
            if (outFallback) *outFallback = @"Document";
            return YES;
        case WAMessageKindSticker:
            if (outIcon) *outIcon = WAIconSticker;
            if (outFallback) *outFallback = @"Sticker";
            return YES;
        case WAMessageKindContact:
            if (outIcon) *outIcon = WAIconPerson;
            if (outFallback) *outFallback = @"Contact";
            return YES;
        case WAMessageKindLocation:
            if (outIcon) *outIcon = WAIconLocation;
            if (outFallback) *outFallback = @"Location";
            return YES;
        case WAMessageKindPoll:
            if (outIcon) *outIcon = WAIconPoll;
            if (outFallback) *outFallback = @"Poll";
            return YES;
        default:
            return NO;
    }
}

@implementation WAChatRowView {
    WAChatListItem *_item;
    NSString *_avatarPath;
    CGImageRef _avatarImage;
    BOOL _avatarRequested;
    NSTrackingArea *_trackingArea;
    BOOL _mouseInside;
    BOOL _chevronHovered;
    CGRect _chevronRect;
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
    _item = nil;
    _avatarPath = nil;
    _avatarRequested = NO;
    _mouseInside = NO;
    _chevronHovered = NO;
    _chevronRect = CGRectZero;
    _contextMenuProvider = nil;
    if (_avatarImage) {
        CGImageRelease(_avatarImage);
        _avatarImage = NULL;
    }
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) {
        [self removeTrackingArea:_trackingArea];
        _trackingArea = nil;
    }
    NSTrackingAreaOptions opts = NSTrackingMouseEnteredAndExited |
                                 NSTrackingMouseMoved |
                                 NSTrackingActiveInKeyWindow |
                                 NSTrackingInVisibleRect;
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:opts owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (BOOL)_isRowEffectivelyHovered {
    return (self.hovered || _mouseInside);
}

- (void)mouseEntered:(NSEvent *)event {
    _mouseInside = YES;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    _chevronHovered = (!CGRectIsEmpty(_chevronRect) && CGRectContainsPoint(CGRectInset(_chevronRect, -3.0, -3.0), pt));
    [self setNeedsDisplay:YES];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    BOOL nextChev = (!CGRectIsEmpty(_chevronRect) && CGRectContainsPoint(CGRectInset(_chevronRect, -3.0, -3.0), pt));
    if (_chevronHovered != nextChev || !_mouseInside) {
        _mouseInside = YES;
        _chevronHovered = nextChev;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)event {
    if (_mouseInside || _chevronHovered) {
        _mouseInside = NO;
        _chevronHovered = NO;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event {
    if (_item.kind == WAChatListItemKindChat && _item.chat && _contextMenuProvider &&
        [self _isRowEffectivelyHovered] && !CGRectIsEmpty(_chevronRect)) {
        NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
        if (CGRectContainsPoint(CGRectInset(_chevronRect, -4.0, -4.0), pt)) {
            NSMenu *menu = _contextMenuProvider(_item.chat);
            if (menu) {
                NSPoint loc = NSMakePoint(CGRectGetMinX(_chevronRect), CGRectGetMaxY(_chevronRect) + 2.0);
                [menu popUpMenuPositioningItem:nil atLocation:loc inView:self];
            }
            return;
        }
    }
    [super mouseDown:event];
}

- (nullable NSMenu *)menuForEvent:(NSEvent *)event {
    if (_item.kind == WAChatListItemKindChat && _item.chat && _contextMenuProvider) {
        return _contextMenuProvider(_item.chat);
    }
    return [super menuForEvent:event];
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
    NSString *expectedPath = [path copy];
    [cache loadImageAtPath:expectedPath maxPixelSize:decodePx completion:^(CGImageRef _Nullable image) {
        WAChatRowView *strongSelf = weakSelf;
        if (!strongSelf || !image) return;
        if (![strongSelf->_avatarPath isEqualToString:expectedPath]) return;
        if (strongSelf->_avatarImage) {
            CGImageRelease(strongSelf->_avatarImage);
        }
        strongSelf->_avatarImage = CGImageRetain(image);
        [strongSelf setNeedsDisplay:YES];
    }];
}

- (void)configureWithItem:(WAChatListItem *)item hostedInGlass:(BOOL)hostedInGlass {
    _item = item;
    _hostedInGlass = hostedInGlass;
    NSString *path = (item.kind == WAChatListItemKindChat || item.kind == WAChatListItemKindSearchHit)
        ? item.avatarPath : nil;
    [self loadAvatarAtPath:path];
    [self setNeedsDisplay:YES];
}

- (void)drawSelectionBackgroundInContext:(CGContextRef)ctx
                                  bounds:(CGRect)bounds
                                 palette:(const WAColorPalette *)palette
                                  isDark:(BOOL)isDark {
    BOOL isHovered = [self _isRowEffectivelyHovered];
    if (!self.selected && !isHovered) return;
    CGRect pillRect = CGRectInset(bounds, 8.0, 2.0);
    if (pillRect.size.width <= 0.0 || pillRect.size.height <= 0.0) return;
    WAColorToken fill = self.selected ? palette->bgSidebarSelected : palette->bgSidebarHover;
    if (_hostedInGlass) {
        fill.a = self.selected ? (isDark ? 0.68 : 0.78) : (isDark ? 0.42 : 0.52);
    }
    WAFillRoundedRectToken(ctx, pillRect, 10.0, fill);
}

- (void)drawRect:(NSRect)dirtyRect {
    if (!_item) return;
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;

    // Reload avatar lazily if previously released by memory reclaim while window was hidden/occluded.
    if (_avatarPath.length && !_avatarImage && !_avatarRequested) {
        [self loadAvatarAtPath:_avatarPath];
    }

    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *palette = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    const WALayoutMetrics *metrics = WAThemeMetrics();
    WATextMeasureEngine *textEngine = [WATextMeasureEngine sharedEngine];
    CGRect bounds = self.bounds;
    _chevronRect = CGRectZero;

    if (_item.kind == WAChatListItemKindSectionHeader) {
        if (!_item.sectionTitle.length) return;
        CGColorRef hdrColor = WAColorCreateCG(palette->textMuted);
        CGRect hdrRect = CGRectMake(16.0, 8.0, MAX(0.0, bounds.size.width - 32.0), 14.0);
        [textEngine drawSingleLineText:_item.sectionTitle.uppercaseString
                             inContext:ctx
                                  rect:hdrRect
                                 style:typo->sectionHeader
                                 color:hdrColor
                             alignment:NSTextAlignmentLeft];
        CGColorRelease(hdrColor);
        return;
    }

    [self drawSelectionBackgroundInContext:ctx bounds:bounds palette:palette isDark:isDark];

    if (_item.kind == WAChatListItemKindArchivedBanner) {
        CGFloat iconBoxSize = 32.0;
        CGFloat iconBoxX = 16.0 + floor((metrics->avatarSize - iconBoxSize) * 0.5);
        CGFloat iconBoxY = floor((bounds.size.height - iconBoxSize) * 0.5);
        CGColorRef secCG = WAColorCreateCG(palette->textSecondary);
        WADrawIcon(ctx, WAIconArchive, CGRectMake(iconBoxX + 7.0, iconBoxY + 7.0, 18.0, 18.0), secCG);
        CGColorRelease(secCG);

        CGFloat textX = 16.0 + metrics->avatarSize + 12.0;
        CGFloat rightEdge = bounds.size.width - 16.0;
        CGFloat badgeReserved = 0.0;
        if (_item.badgeCount > 0) {
            NSString *badgeText = _item.badgeCount > 99 ? @"99+" : [NSString stringWithFormat:@"%ld", (long)_item.badgeCount];
            CGFloat badgeTextW = ceil([textEngine measureSingleLineWidth:badgeText style:typo->pill]);
            CGFloat pillH = 19.0;
            CGFloat pillW = MAX(pillH, badgeTextW + 12.0);
            CGRect pillRect = CGRectMake(rightEdge - pillW, floor((bounds.size.height - pillH) * 0.5), pillW, pillH);
            WAFillRoundedRectToken(ctx, pillRect, pillH * 0.5, palette->unreadBadge);
            CGColorRef badgeFg = WAColorCreateCG(palette->textOnAccent);
            [textEngine drawSingleLineText:badgeText
                                 inContext:ctx
                                      rect:CGRectMake(pillRect.origin.x, pillRect.origin.y + 2.5, pillRect.size.width, 14.0)
                                     style:typo->pill
                                     color:badgeFg
                                 alignment:NSTextAlignmentCenter];
            CGColorRelease(badgeFg);
            badgeReserved = pillW + 8.0;
        }

        CGColorRef primaryCG = WAColorCreateCG(palette->textPrimary);
        CGFloat titleW = MAX(0.0, rightEdge - badgeReserved - textX);
        [textEngine drawSingleLineText:(_item.sectionTitle.length ? _item.sectionTitle : @"Archived")
                             inContext:ctx
                                  rect:CGRectMake(textX, floor((bounds.size.height - 19.0) * 0.5), titleW, 19.0)
                                 style:typo->chatName
                                 color:primaryCG
                             alignment:NSTextAlignmentLeft];
        CGColorRelease(primaryCG);

        if (![self _isRowEffectivelyHovered]) {
            CGColorRef sepColor = WAColorCreateCG(palette->separator);
            CGContextSetFillColorWithColor(ctx, sepColor);
            CGContextFillRect(ctx, CGRectMake(textX, bounds.size.height - 0.5, MAX(0.0, bounds.size.width - textX - 14.0), 0.5));
            CGColorRelease(sepColor);
        }
        return;
    }

    if (_item.kind == WAChatListItemKindSearchHit && _item.searchHit) {
        WASearchHit *hit = _item.searchHit;
        NSString *title = WASanitizeSingleLine(_item.chatTitle.length ? _item.chatTitle : hit.chatName);
        CGRect avatarRect = CGRectMake(16.0, floor((bounds.size.height - 34.0) * 0.5), 34.0, 34.0);
        WADrawAvatar(ctx, _avatarImage, title, hit.chatJID, WAIsGroupJID(hit.chatJID), avatarRect);

        CGFloat textX = CGRectGetMaxX(avatarRect) + 10.0;
        CGFloat rightEdge = bounds.size.width - 16.0;

        NSString *ts = WAFormatChatTimestampMs(hit.timestampMs);
        CGFloat tsW = ts.length ? ceil([textEngine measureSingleLineWidth:ts style:typo->timestamp]) + 2.0 : 0.0;

        CGColorRef primaryColor = WAColorCreateCG(palette->textPrimary);
        CGColorRef secondaryColor = WAColorCreateCG(palette->textSecondary);

        if (ts.length && tsW > 0.0) {
            CGRect tsRect = CGRectMake(rightEdge - tsW, 11.0, tsW, 15.0);
            [textEngine drawSingleLineText:ts
                                 inContext:ctx
                                      rect:tsRect
                                     style:typo->timestamp
                                     color:secondaryColor
                                 alignment:NSTextAlignmentRight];
        }

        CGFloat titleW = MAX(0.0, rightEdge - tsW - (tsW > 0.0 ? 8.0 : 0.0) - textX);
        CGRect titleRect = CGRectMake(textX, 9.0, titleW, 19.0);
        [textEngine drawSingleLineText:title
                             inContext:ctx
                                  rect:titleRect
                                 style:typo->chatName
                                 color:primaryColor
                             alignment:NSTextAlignmentLeft];

        CGRect snippetRect = CGRectMake(textX, 31.0, MAX(0.0, rightEdge - textX), 17.0);
        [textEngine drawSingleLineText:WASanitizeSingleLine(hit.snippet)
                             inContext:ctx
                                  rect:snippetRect
                                 style:typo->preview
                                 color:secondaryColor
                             alignment:NSTextAlignmentLeft];

        CGColorRelease(primaryColor);
        CGColorRelease(secondaryColor);
        return;
    }

    WAChat *chat = _item.chat;
    if (_item.kind != WAChatListItemKindChat || !chat) return;

    const CGFloat avatarSize = metrics->avatarSize;
    CGRect avatarRect = CGRectMake(16.0, floor((bounds.size.height - avatarSize) * 0.5), avatarSize, avatarSize);
    NSString *displayTitle = WASanitizeSingleLine(chat.displayTitle);
    WADrawAvatar(ctx, _avatarImage, displayTitle, chat.jid, chat.isGroup, avatarRect);

    CGFloat textX = CGRectGetMaxX(avatarRect) + 12.0;
    CGFloat rightEdge = bounds.size.width - 16.0;

    // Line 1: chat title + right-aligned timestamp
    NSString *ts = WAFormatChatTimestampMs(chat.lastMessageTimestampMs);
    CGFloat tsW = ts.length ? ceil([textEngine measureSingleLineWidth:ts style:typo->timestamp]) + 2.0 : 0.0;

    WAColorToken tsToken = (chat.unreadCount > 0 && !chat.muted) ? palette->accent : palette->textSecondary;
    CGColorRef tsColor = WAColorCreateCG(tsToken);
    CGColorRef primaryColor = WAColorCreateCG(palette->textPrimary);
    CGColorRef secondaryColor = WAColorCreateCG(palette->textSecondary);
    CGColorRef mutedColor = WAColorCreateCG(palette->textMuted);
    CGColorRef onlineColor = WAColorCreateCG(palette->textOnline);

    if (ts.length && tsW > 0.0) {
        CGRect tsRect = CGRectMake(rightEdge - tsW, 15.0, tsW, 15.0);
        [textEngine drawSingleLineText:ts
                             inContext:ctx
                                  rect:tsRect
                                 style:typo->timestamp
                                 color:tsColor
                             alignment:NSTextAlignmentRight];
    }

    CGFloat nameMaxW = MAX(0.0, rightEdge - tsW - (tsW > 0.0 ? 8.0 : 0.0) - textX);
    CGRect nameRect = CGRectMake(textX, 13.0, nameMaxW, 20.0);
    [textEngine drawSingleLineText:displayTitle
                         inContext:ctx
                              rect:nameRect
                             style:typo->chatName
                             color:primaryColor
                         alignment:NSTextAlignmentLeft];

    // Line 2 right-hand indicators: hover chevron, unread badge, pin icon, mute icon
    CGFloat indicatorRight = rightEdge;
    BOOL showChevron = ([self _isRowEffectivelyHovered] && _contextMenuProvider != nil);
    if (showChevron) {
        _chevronRect = CGRectMake(indicatorRight - 18.0, 37.5, 18.0, 18.0);
        if (_chevronHovered) {
            WAFillRoundedRectToken(ctx, _chevronRect, 9.0, palette->bgHoverAction);
        }
        WADrawIcon(ctx, WAIconChevronDown, CGRectInset(_chevronRect, 2.5, 2.5),
                   _chevronHovered ? primaryColor : secondaryColor);
        indicatorRight -= 22.0;
    }

    if (chat.unreadCount > 0) {
        NSString *badgeText = chat.unreadCount > 99
            ? @"99+"
            : [NSString stringWithFormat:@"%ld", (long)chat.unreadCount];
        CGFloat badgeTextW = ceil([textEngine measureSingleLineWidth:badgeText style:typo->pill]);
        CGFloat pillH = 19.0;
        CGFloat pillW = MAX(pillH, badgeTextW + 12.0);
        CGRect pillRect = CGRectMake(indicatorRight - pillW, 37.0, pillW, pillH);
        WAFillRoundedRectToken(ctx, pillRect, pillH * 0.5,
                               chat.muted ? palette->unreadBadgeMuted : palette->unreadBadge);
        CGColorRef badgeFg = WAColorCreateCG(palette->textOnAccent);
        CGRect badgeTextRect = CGRectMake(pillRect.origin.x, pillRect.origin.y + 2.5, pillRect.size.width, 14.0);
        [textEngine drawSingleLineText:badgeText
                             inContext:ctx
                                  rect:badgeTextRect
                                 style:typo->pill
                                 color:badgeFg
                             alignment:NSTextAlignmentCenter];
        CGColorRelease(badgeFg);
        indicatorRight -= (pillW + 6.0);
    }

    if (chat.pinned) {
        CGRect pinRect = CGRectMake(indicatorRight - 14.0, 39.5, 14.0, 14.0);
        WADrawIcon(ctx, WAIconPin, pinRect, mutedColor);
        indicatorRight -= 18.0;
    }

    if (chat.muted) {
        CGRect muteRect = CGRectMake(indicatorRight - 14.0, 39.5, 14.0, 14.0);
        WADrawIcon(ctx, WAIconMute, muteRect, mutedColor);
        indicatorRight -= 18.0;
    }

    // Line 2 subtitle: presence > draft > ticks / group sender prefix + media icon + preview
    CGFloat subX = textX;
    CGFloat subRight = MAX(subX, indicatorRight - 6.0);
    CGFloat subW = subRight - subX;

    if (subW > 4.0) {
        CGRect subRect = CGRectMake(subX, 38.0, subW, 18.0);
        if (chat.presenceText.length > 0) {
            [textEngine drawSingleLineText:WASanitizeSingleLine(chat.presenceText)
                                 inContext:ctx
                                      rect:subRect
                                     style:typo->preview
                                     color:onlineColor
                                 alignment:NSTextAlignmentLeft];
        } else if (chat.draftText.length > 0) {
            NSString *prefix = @"Draft: ";
            CGFloat prefixW = ceil([textEngine measureSingleLineWidth:prefix style:typo->preview]);
            CGFloat clampedPrefixW = MIN(prefixW, subW);
            [textEngine drawSingleLineText:prefix
                                 inContext:ctx
                                      rect:CGRectMake(subX, 38.0, clampedPrefixW, 18.0)
                                     style:typo->preview
                                     color:onlineColor
                                 alignment:NSTextAlignmentLeft];
            CGFloat remW = subW - clampedPrefixW;
            if (remW > 4.0) {
                [textEngine drawSingleLineText:WASanitizeSingleLine(chat.draftText)
                                     inContext:ctx
                                          rect:CGRectMake(subX + clampedPrefixW, 38.0, remW, 18.0)
                                         style:typo->preview
                                         color:secondaryColor
                                     alignment:NSTextAlignmentLeft];
            }
        } else {
            NSString *rawPreview = WASanitizeSingleLine(chat.lastMessagePreview);
            if (chat.lastMessageFromMe && chat.lastMessageID.length > 0) {
                CGRect tickRect = CGRectMake(subX, 40.5, 15.0, 12.0);
                WADrawDeliveryTicks(ctx, chat.lastMessageStatus, tickRect, palette);
                subX += 18.0;
                subW = MAX(0.0, subRight - subX);
            } else if (chat.isGroup && chat.lastMessageSenderName.length > 0 && !chat.lastMessageFromMe) {
                NSString *senderPrefix = [NSString stringWithFormat:@"%@: ", WASanitizeSingleLine(chat.lastMessageSenderName)];
                if ([rawPreview hasPrefix:senderPrefix]) {
                    rawPreview = [rawPreview substringFromIndex:senderPrefix.length];
                }
                CGFloat prefixW = ceil([textEngine measureSingleLineWidth:senderPrefix style:typo->preview]);
                CGFloat drawPrefixW = MIN(prefixW, subW);
                if (drawPrefixW > 4.0) {
                    [textEngine drawSingleLineText:senderPrefix
                                         inContext:ctx
                                              rect:CGRectMake(subX, 38.0, drawPrefixW, 18.0)
                                             style:typo->preview
                                             color:secondaryColor
                                         alignment:NSTextAlignmentLeft];
                    subX += drawPrefixW;
                    subW = MAX(0.0, subRight - subX);
                }
            }

            WAIconName mediaIcon = WAIconPhoto;
            NSString *mediaFallback = nil;
            if (subW > 16.0 && WAMediaKindIconAndFallback(chat.lastMessageKind, &mediaIcon, &mediaFallback)) {
                CGRect mIconRect = CGRectMake(subX, 40.5, 12.0, 12.0);
                WADrawIcon(ctx, mediaIcon, mIconRect, secondaryColor);
                subX += 16.0;
                subW = MAX(0.0, subRight - subX);
                if (!rawPreview.length && mediaFallback.length) {
                    rawPreview = mediaFallback;
                }
            }

            if (subW > 4.0 && rawPreview.length > 0) {
                [textEngine drawSingleLineText:rawPreview
                                     inContext:ctx
                                          rect:CGRectMake(subX, 38.0, subW, 18.0)
                                         style:typo->preview
                                         color:secondaryColor
                                     alignment:NSTextAlignmentLeft];
            }
        }
    }

    // Hairline separator beneath text column when row is neither selected nor hovered
    if (!self.selected && ![self _isRowEffectivelyHovered]) {
        CGColorRef sepColor = WAColorCreateCG(palette->separator);
        CGContextSaveGState(ctx);
        CGContextSetFillColorWithColor(ctx, sepColor);
        CGContextFillRect(ctx, CGRectMake(textX, bounds.size.height - 0.5, MAX(0.0, bounds.size.width - textX - 14.0), 0.5));
        CGContextRestoreGState(ctx);
        CGColorRelease(sepColor);
    }

    CGColorRelease(tsColor);
    CGColorRelease(primaryColor);
    CGColorRelease(secondaryColor);
    CGColorRelease(mutedColor);
    CGColorRelease(onlineColor);
}

@end
