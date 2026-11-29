// Lightweight CoreText emoji & official-parity WhatsApp sticker Expression Tray popover.
#import "ui/emoji_picker.h"

#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>

#import "mc_image.h"
#import "mc_view.h"
#import "ui/controls.h"
#import "ui/icons.h"
#import "ui/search_field.h"
#import "ui/text.h"
#import "ui/theme.h"

#include <math.h>
#include <stddef.h>

static const CGFloat kWAPickerWidth = 360.0;
static const CGFloat kWAPickerHeight = 540.0;
static const CGFloat kWAEmojiOnlyHeight = 380.0;
static const CGFloat kWASearchBarHeight = 34.0;
static const CGFloat kWAModeToolbarHeight = 38.0;
static const CGFloat kWACategoryBarHeight = 30.0;
static const CGFloat kWAStickerFilterBarHeight = 30.0;
static const CGFloat kWAStickerBottomBarHeight = 40.0;
static const CGFloat kWAEmojiCellSize = 36.0;
static const CGFloat kWAEmojiGridPadX = 18.0;
static const CGFloat kWAEmojiGridPadY = 8.0;
static const NSUInteger kWAEmojiCols = 9;
static const NSUInteger kWAMaxRecentEmojis = 18;
static const CGFloat kWAStickerCellSize = 72.0;
static const CGFloat kWAStickerGridPadX = 12.0;
static const CGFloat kWAStickerGridPadY = 8.0;
static const CGFloat kWAStickerRowGap = 6.0;  // 78pt row stride matching official WhatsApp (12 + 4*72 + 3*16 + 12 = 360pt)
static const NSUInteger kWAStickerCols = 4;
static const NSUInteger kWAStickerMaxBatchDownloads = 16;

typedef struct { const char *emoji; const char *keywords; uint8_t category; } WAEmojiCatalogItem;

static const char *const kWADefaultQuickEmojis[] = { "👍", "❤️", "😂", "😮", "😢", "🙏", "🔥", "🎉", "👏", "💯" };

static const WAEmojiCatalogItem kWAEmojiCatalog[] = {
    // Smileys (1)
    {"😀","grin smile happy",1}, {"😃","smile happy grin",1}, {"😄","laugh smile joy",1}, {"😁","grin beam teeth",1},
    {"😆","laugh haha xd",1}, {"😅","sweat laugh relief",1}, {"🤣","rofl laugh lol",1}, {"😂","joy tears laugh lol",1},
    {"🙂","slight smile ok",1}, {"🙃","upside down silly",1}, {"😉","wink flirt playful",1}, {"😊","blush warm smile",1},
    {"😇","angel halo innocent",1}, {"🥰","love hearts adore",1}, {"😍","heart eyes love",1}, {"🤩","star struck wow",1},
    {"😘","kiss love heart",1}, {"😋","yum delicious tongue",1}, {"😜","wink tongue crazy",1}, {"🤪","zany goofy wild",1},
    {"🤨","eyebrow skeptic",1}, {"🧐","monocle curious",1}, {"🤓","nerd glasses geek",1}, {"😎","cool sunglasses chill",1},
    {"🥳","party celebrate",1}, {"😏","smirk sly smug",1}, {"😒","unamused meh",1}, {"😞","disappointed sad",1},
    {"😔","pensive sorry sad",1}, {"😟","worried anxious",1}, {"😕","confused unsure",1}, {"🙁","frown sad",1},
    {"😣","persevere struggle",1}, {"😖","frustrated",1}, {"😫","tired exhausted",1}, {"😩","weary whine",1},
    {"🥺","pleading please",1}, {"😢","cry tear sad",1}, {"😭","sob bawling cry",1}, {"😤","triumph angry",1},
    {"😠","angry mad grumpy",1}, {"😡","rage furious red",1}, {"🤯","mind blown explode",1}, {"😳","flushed shock",1},
    {"🥵","hot sweat heat",1}, {"🥶","cold freeze ice",1}, {"😱","scream fear shock",1}, {"😨","fearful scared",1},
    {"🤗","hug warm embrace",1}, {"🤔","thinking hmm wonder",1}, {"🤭","oops giggle",1}, {"🤫","shush quiet secret",1},
    {"😐","neutral poker",1}, {"😑","expressionless",1}, {"🙄","eye roll whatever",1}, {"😮","open mouth wow",1},
    {"😴","sleep zzz tired",1}, {"🤒","sick fever",1}, {"🤢","nauseated gross",1}, {"🤧","sneeze cold",1},
    {"💀","skull dead lol",1}, {"👻","ghost spooky boo",1}, {"🤖","robot bot ai",1},
    // Gestures & Hearts (2)
    {"👍","thumbs up yes ok",2}, {"👎","thumbs down no bad",2}, {"👌","ok perfect hand",2}, {"🤌","pinched chef kiss",2},
    {"✌️","peace victory two",2}, {"🤞","crossed fingers luck",2}, {"🤟","love rock hand",2}, {"🤘","rock horns",2},
    {"🤙","call me shaka",2}, {"👋","wave hello hi bye",2}, {"🤚","raised hand stop",2}, {"✋","hand high five",2},
    {"👏","clap applause bravo",2}, {"🙌","raising hands hooray",2}, {"👐","open hands",2}, {"🤝","handshake deal agree",2},
    {"🙏","pray please thanks",2}, {"✍️","writing pen sign",2}, {"💪","muscle strong gym",2}, {"🫶","heart hands love",2},
    {"👀","eyes look watch",2}, {"🧠","brain smart idea",2}, {"🤷","shrug dunno",2}, {"🤦","facepalm doh",2},
    {"🙋","raise hand question",2}, {"🙇","bow sorry respect",2}, {"💃","dance party woman",2}, {"🕺","dance party man",2},
    {"❤️","red heart love",2}, {"🧡","orange heart love",2}, {"💛","yellow heart love",2}, {"💚","green heart love",2},
    {"💙","blue heart love",2}, {"💜","purple heart love",2}, {"🖤","black heart dark",2}, {"🤍","white heart pure",2},
    {"💔","broken heart sad",2}, {"❣️","heart exclamation",2}, {"💕","two hearts love",2}, {"💖","sparkling heart",2},
    // Objects & Symbols (3)
    {"🔥","fire lit hot flame",3}, {"✨","sparkles magic shine",3}, {"⭐","star favorite",3}, {"🌟","glowing star",3},
    {"💥","boom explosion bang",3}, {"💯","100 hundred perfect",3}, {"🎉","party popper confetti",3}, {"🎊","confetti celebrate",3},
    {"🎈","balloon birthday",3}, {"🎁","gift present",3}, {"🏆","trophy winner award",3}, {"🥇","gold medal first",3},
    {"⚽","soccer football",3}, {"🏀","basketball sport",3}, {"🎵","music note song",3}, {"🎶","music notes",3},
    {"🎧","headphones audio",3}, {"🎤","microphone voice",3}, {"📸","camera photo flash",3}, {"🎬","clapper video movie",3},
    {"💻","laptop computer code",3}, {"📱","phone mobile",3}, {"📞","telephone call",3}, {"📧","email mail",3},
    {"📎","paperclip attach",3}, {"📌","pushpin pin",3}, {"📅","calendar date",3}, {"⏰","alarm clock time",3},
    {"🔒","lock private secure",3}, {"🔑","key unlock",3}, {"💡","light bulb idea",3}, {"🚀","rocket launch ship",3},
    {"✈️","airplane flight",3}, {"🚗","car drive",3}, {"🏠","house home",3}, {"☀️","sun sunny",3},
    {"🌙","moon night sleep",3}, {"🌧️","rain cloud weather",3}, {"🌈","rainbow color",3}, {"☕","coffee espresso",3},
    {"🍺","beer drink cheers",3}, {"🍕","pizza food",3}, {"🍔","burger food",3}, {"🎂","cake birthday",3},
    {"✅","check done ok yes",3}, {"❌","cross no cancel x",3}, {"⚠️","warning alert",3}, {"❓","question help",3},
    {"💬","speech bubble chat",3}, {"🔔","bell notification",3},
};

static const size_t kWAEmojiCatalogCount = sizeof(kWAEmojiCatalog) / sizeof(kWAEmojiCatalog[0]);

static CTFontRef WAEmojiSharedFont(void) {
    static CTFontRef font = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        font = CTFontCreateWithName(CFSTR("Apple Color Emoji"), 22.0, NULL);
        if (!font) font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 22.0, NULL);
    });
    return font;
}

#pragma mark - WAExpressionModeControl (Official WhatsApp Centered Pill Switcher)

@interface WAExpressionModeControl : MCDrawnView
@property (nonatomic) NSInteger selectedSegment; // 0 = Emoji, 1 = Stickers
@property (nonatomic, copy, nullable) void (^onSelectSegment)(NSInteger seg);
@end

@implementation WAExpressionModeControl {
    NSInteger _hoveredSegment;
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _hoveredSegment = -1;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)setSelectedSegment:(NSInteger)seg { if (_selectedSegment != seg) { _selectedSegment = seg; [self setNeedsDisplay:YES]; } }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                   owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (NSInteger)_segmentAtPoint:(NSPoint)pt {
    if (!NSPointInRect(pt, self.bounds) || self.bounds.size.width <= 0.0) return -1;
    return (pt.x < self.bounds.size.width * 0.5) ? 0 : 1;
}

- (void)mouseMoved:(NSEvent *)ev {
    NSInteger seg = [self _segmentAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (seg != _hoveredSegment) { _hoveredSegment = seg; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)ev { if (_hoveredSegment != -1) { _hoveredSegment = -1; [self setNeedsDisplay:YES]; } }
- (void)mouseDown:(NSEvent *)ev {
    NSInteger seg = [self _segmentAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (seg >= 0 && seg != _selectedSegment) {
        _selectedSegment = seg;
        [self setNeedsDisplay:YES];
        if (_onSelectSegment) _onSelectSegment(seg);
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;
    CGFloat radius = floor(b.size.height * 0.5);

    // Track pill matching official WhatsApp (#464747 dark, soft neutral light).
    CGColorRef trackCG = WAColorCreateCG(WAColorHex(isDark ? 0x464747 : 0xE5E7EA, 1.0));
    MCFillRoundedRect(ctx, b, radius, trackCG);
    CGColorRelease(trackCG);

    CGFloat halfW = b.size.width * 0.5;
    CGRect thumbR = CGRectInset(CGRectMake(_selectedSegment == 0 ? 0.0 : halfW, 0.0, halfW, b.size.height), 2.5, 2.5);
    CGColorRef thumbCG = WAColorCreateCG(WAColorHex(isDark ? 0x252727 : 0xFFFFFF, 1.0));
    MCFillRoundedRect(ctx, thumbR, floor(thumbR.size.height * 0.5), thumbCG);
    CGColorRelease(thumbCG);

    if (!isDark) {
        CGColorRef strokeCG = WAColorCreateCG(WAColorHex(0x000000, 0.08));
        MCStrokeRoundedRect(ctx, CGRectInset(thumbR, 0.5, 0.5), floor(thumbR.size.height * 0.5), 0.5, strokeCG);
        CGColorRelease(strokeCG);
    }

    NSArray<NSString *> *labels = @[ @"Emoji", @"Stickers" ];
    const WAIconName icons[2] = { WAIconSmile, WAIconSticker };
    CGColorRef activeCG = WAColorCreateCG(pal->textPrimary);
    CGColorRef inactiveCG = WAColorCreateCG(isDark ? WAColorHex(0xD2D4D6, 0.85) : pal->textSecondary);

    for (NSInteger i = 0; i < 2; i++) {
        BOOL sel = (i == _selectedSegment);
        CGRect segR = CGRectMake((CGFloat)i * halfW, 0.0, halfW, b.size.height);
        if (!sel && i == _hoveredSegment) {
            CGColorRef hov = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, 0.06));
            MCFillRoundedRect(ctx, CGRectInset(segR, 2.5, 2.5), floor((segR.size.height - 5.0) * 0.5), hov);
            CGColorRelease(hov);
        }
        NSString *lbl = labels[(NSUInteger)i];
        CGFloat textW = [eng measureSingleLineWidth:lbl style:typo->pill];
        CGFloat iconSz = 14.0;
        CGFloat gap = 5.0;
        CGFloat groupW = iconSz + gap + textW;
        CGFloat startX = segR.origin.x + floor((segR.size.width - groupW) * 0.5);
        CGColorRef col = sel ? activeCG : inactiveCG;
        WADrawIcon(ctx, icons[i], CGRectMake(startX, floor((segR.size.height - iconSz) * 0.5), iconSz, iconSz), col);
        [eng drawSingleLineText:lbl inContext:ctx
                           rect:CGRectMake(startX + iconSz + gap, floor((segR.size.height - typo->pill.lineHeight) * 0.5),
                                           ceil(textW) + 2.0, typo->pill.lineHeight)
                          style:typo->pill color:col alignment:NSTextAlignmentLeft];
    }

    CGColorRelease(activeCG);
    CGColorRelease(inactiveCG);
}

@end

#pragma mark - WAStickerFilterBar (Horizontal Pill Chips matching Official WhatsApp)

typedef NS_ENUM(NSInteger, WAStickerFilterKind) {
    WAStickerFilterAll = 0,
    WAStickerFilterFavorites = 1,
    WAStickerFilterRecent = 2,
    WAStickerFilterAnimated = 3,
};

@interface WAStickerFilterBar : MCDrawnView
@property (nonatomic) WAStickerFilterKind selectedFilter;
@property (nonatomic) NSUInteger favoriteCount;
@property (nonatomic) NSUInteger animatedCount;
@property (nonatomic, copy, nullable) void (^onSelectFilter)(WAStickerFilterKind filter);
@end

@implementation WAStickerFilterBar {
    NSInteger _hoveredChip;
    NSTrackingArea *_trackingArea;
    CGRect _chipRects[4];
    NSInteger _chipCount;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _hoveredChip = -1;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)setSelectedFilter:(WAStickerFilterKind)f {
    if (_selectedFilter != f) { _selectedFilter = f; [self setNeedsDisplay:YES]; }
}
- (void)setFavoriteCount:(NSUInteger)c {
    if (_favoriteCount != c) { _favoriteCount = c; [self setNeedsDisplay:YES]; }
}
- (void)setAnimatedCount:(NSUInteger)c {
    if (_animatedCount != c) { _animatedCount = c; [self setNeedsDisplay:YES]; }
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                   owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (NSInteger)_chipAtPoint:(NSPoint)pt {
    for (NSInteger i = 0; i < _chipCount; i++) {
        if (CGRectContainsPoint(_chipRects[i], pt)) return i;
    }
    return -1;
}

- (void)mouseMoved:(NSEvent *)ev {
    NSInteger idx = [self _chipAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx != _hoveredChip) { _hoveredChip = idx; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)ev { if (_hoveredChip != -1) { _hoveredChip = -1; [self setNeedsDisplay:YES]; } }
- (void)mouseDown:(NSEvent *)ev {
    NSInteger idx = [self _chipAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx >= 0 && idx < _chipCount) {
        WAStickerFilterKind chosen = (WAStickerFilterKind)idx;
        if (chosen != _selectedFilter) {
            _selectedFilter = chosen;
            [self setNeedsDisplay:YES];
            if (_onSelectFilter) _onSelectFilter(chosen);
        }
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];

    NSString *favTitle = _favoriteCount > 0
        ? [NSString stringWithFormat:@"Favorites %lu", (unsigned long)_favoriteCount]
        : @"Favorites";
    NSArray<NSString *> *titles = (_animatedCount > 0)
        ? @[ @"All", favTitle, @"Recent", @"Animated" ]
        : @[ @"All", favTitle, @"Recent" ];
    _chipCount = (NSInteger)MIN((NSUInteger)4, titles.count);

    CGFloat x = kWAStickerGridPadX;
    CGFloat chipH = 26.0;
    CGFloat y = floor((self.bounds.size.height - chipH) * 0.5);
    CGFloat padX = 11.0;
    CGFloat gap = 6.0;

    CGColorRef chipBgCG = WAColorCreateCG(WAColorHex(isDark ? 0x282828 : 0xECEEF0, 1.0));
    CGColorRef chipHoverCG = WAColorCreateCG(WAColorHex(isDark ? 0x343637 : 0xDFE2E6, 1.0));
    CGColorRef activeBgCG = WAColorCreateCG(pal->accentSubtle);
    CGColorRef activeBorderCG = WAColorCreateCG(WAColorHex(pal->accent.hex, 0.45));
    CGColorRef activeTxtCG = WAColorCreateCG(isDark ? pal->accent : pal->textOnline);
    CGColorRef secTxtCG = WAColorCreateCG(pal->textSecondary);

    for (NSInteger i = 0; i < _chipCount; i++) {
        NSString *lbl = titles[(NSUInteger)i];
        BOOL hasIcon = (i == WAStickerFilterFavorites || i == WAStickerFilterRecent);
        CGFloat iconW = hasIcon ? 12.0 : 0.0;
        CGFloat iconGap = hasIcon ? 4.0 : 0.0;
        CGFloat tw = [eng measureSingleLineWidth:lbl style:typo->pill];
        CGFloat cw = ceil(padX * 2.0 + iconW + iconGap + tw);
        CGRect r = CGRectMake(x, y, cw, chipH);
        _chipRects[i] = r;

        BOOL active = ((WAStickerFilterKind)i == _selectedFilter);
        CGFloat radius = floor(chipH * 0.5);
        MCFillRoundedRect(ctx, r, radius, active ? activeBgCG : ((i == _hoveredChip) ? chipHoverCG : chipBgCG));
        if (active) {
            MCStrokeRoundedRect(ctx, CGRectInset(r, 0.5, 0.5), radius, 1.0, activeBorderCG);
        }

        CGColorRef col = active ? activeTxtCG : secTxtCG;
        CGFloat cx = r.origin.x + padX;
        if (hasIcon) {
            WAIconName ic = (i == WAStickerFilterFavorites) ? WAIconStarFilled : WAIconClock;
            WADrawIcon(ctx, ic, CGRectMake(cx, r.origin.y + floor((chipH - iconW) * 0.5), iconW, iconW), col);
            cx += iconW + iconGap;
        }
        [eng drawSingleLineText:lbl inContext:ctx
                           rect:CGRectMake(cx, r.origin.y + floor((chipH - typo->pill.lineHeight) * 0.5),
                                           ceil(tw) + 2.0, typo->pill.lineHeight)
                          style:typo->pill color:col alignment:NSTextAlignmentLeft];
        x += cw + gap;
    }

    CGColorRelease(chipBgCG);
    CGColorRelease(chipHoverCG);
    CGColorRelease(activeBgCG);
    CGColorRelease(activeBorderCG);
    CGColorRelease(activeTxtCG);
    CGColorRelease(secTxtCG);
}

@end

#pragma mark - WAEmojiCategoryBar

@interface WAEmojiCategoryBar : MCDrawnView
@property (nonatomic) NSInteger selectedCategory;
@property (nonatomic) BOOL searching;
@property (nonatomic, copy, nullable) void (^onSelectCategory)(NSInteger index);
@end

@implementation WAEmojiCategoryBar {
    NSInteger _hoveredIndex;
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _hoveredIndex = -1;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)setSelectedCategory:(NSInteger)v { if (_selectedCategory != v) { _selectedCategory = v; [self setNeedsDisplay:YES]; } }
- (void)setSearching:(BOOL)v { if (_searching != v) { _searching = v; [self setNeedsDisplay:YES]; } }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                   owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (NSInteger)_indexAtPoint:(NSPoint)pt {
    if (_searching) return -1;
    CGFloat innerW = MAX(0.0, self.bounds.size.width - 24.0);
    if (innerW <= 0.0 || pt.x < 12.0 || pt.x > self.bounds.size.width - 12.0) return -1;
    NSInteger idx = (NSInteger)floor(((pt.x - 12.0) / innerW) * 4.0);
    return (idx >= 0 && idx < 4) ? idx : -1;
}

- (void)mouseMoved:(NSEvent *)ev {
    NSInteger idx = [self _indexAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx != _hoveredIndex) { _hoveredIndex = idx; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)ev { if (_hoveredIndex != -1) { _hoveredIndex = -1; [self setNeedsDisplay:YES]; } }
- (void)mouseDown:(NSEvent *)ev {
    NSInteger idx = [self _indexAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx >= 0 && _onSelectCategory) _onSelectCategory(idx);
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    const WATypographyScale *typo = WAThemeTypography();
    WATextMeasureEngine *engine = [WATextMeasureEngine sharedEngine];
    CGRect b = self.bounds;

    if (_searching) {
        CGColorRef secCG = WAColorCreateCG(pal->textSecondary);
        [engine drawSingleLineText:@"Search results" inContext:ctx
                              rect:CGRectMake(14.0, floor((b.size.height - typo->sectionHeader.lineHeight) * 0.5),
                                              MAX(0.0, b.size.width - 28.0), typo->sectionHeader.lineHeight)
                             style:typo->sectionHeader color:secCG alignment:NSTextAlignmentLeft];
        CGColorRelease(secCG);
        return;
    }

    NSArray<NSString *> *titles = @[ @"Quick", @"Smileys", @"Gestures", @"Symbols" ];
    CGFloat segW = MAX(0.0, b.size.width - 24.0) / 4.0;
    for (NSInteger i = 0; i < 4; i++) {
        CGRect r = CGRectMake(12.0 + (CGFloat)i * segW + 2.0, 3.0, MAX(0.0, segW - 4.0), b.size.height - 6.0);
        BOOL active = (i == _selectedCategory);
        if (active || i == _hoveredIndex) {
            CGColorRef bg = WAColorCreateCG(active ? pal->accentSubtle : pal->bgHoverAction);
            MCFillRoundedRect(ctx, r, 7.0, bg);
            CGColorRelease(bg);
        }
        CGColorRef txt = WAColorCreateCG(active ? (isDark ? pal->accent : pal->textOnline) : pal->textSecondary);
        [engine drawSingleLineText:titles[(NSUInteger)i] inContext:ctx
                              rect:CGRectMake(r.origin.x, r.origin.y + floor((r.size.height - typo->pill.lineHeight) * 0.5),
                                              r.size.width, typo->pill.lineHeight)
                             style:typo->pill color:txt alignment:NSTextAlignmentCenter];
        CGColorRelease(txt);
    }
}

@end

#pragma mark - WAEmojiGridView

@interface WAEmojiGridView : MCDrawnView
@property (nonatomic, copy) NSArray<NSString *> *emojis;
@property (nonatomic, copy, nullable) void (^onPickEmoji)(NSString *emoji);
@end

@implementation WAEmojiGridView {
    NSInteger _hoveredIndex;
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _emojis = @[];
    _hoveredIndex = -1;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)setEmojis:(NSArray<NSString *> *)emojis {
    _emojis = [emojis ?: @[] copy];
    _hoveredIndex = -1;
    NSUInteger rows = (_emojis.count + kWAEmojiCols - 1) / kWAEmojiCols;
    CGFloat contentH = (rows > 0) ? (kWAEmojiGridPadY * 2.0 + (CGFloat)rows * kWAEmojiCellSize) : 120.0;
    CGFloat w = self.frame.size.width > 0.0 ? self.frame.size.width : kWAPickerWidth;
    if (fabs(self.frame.size.height - contentH) > 0.5) [self setFrameSize:NSMakeSize(w, contentH)];
    [self setNeedsDisplay:YES];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                   owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (NSInteger)_indexAtPoint:(NSPoint)pt {
    CGFloat x = pt.x - kWAEmojiGridPadX, y = pt.y - kWAEmojiGridPadY;
    if (x < 0.0 || y < 0.0) return -1;
    NSUInteger col = (NSUInteger)floor(x / kWAEmojiCellSize), row = (NSUInteger)floor(y / kWAEmojiCellSize);
    if (col >= kWAEmojiCols) return -1;
    NSUInteger idx = row * kWAEmojiCols + col;
    return (idx < _emojis.count) ? (NSInteger)idx : -1;
}

- (void)mouseMoved:(NSEvent *)ev {
    NSInteger idx = [self _indexAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx != _hoveredIndex) { _hoveredIndex = idx; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)ev { if (_hoveredIndex != -1) { _hoveredIndex = -1; [self setNeedsDisplay:YES]; } }
- (void)mouseDown:(NSEvent *)ev {
    NSInteger idx = [self _indexAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx >= 0 && (NSUInteger)idx < _emojis.count && _onPickEmoji) _onPickEmoji(_emojis[(NSUInteger)idx]);
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));

    if (_emojis.count == 0) {
        CGColorRef muted = WAColorCreateCG(pal->textMuted);
        const WATypographyScale *typo = WAThemeTypography();
        [[WATextMeasureEngine sharedEngine] drawSingleLineText:@"No matching emoji" inContext:ctx
                                                          rect:CGRectMake(16.0, 48.0, MAX(0.0, self.bounds.size.width - 32.0), typo->preview.lineHeight)
                                                         style:typo->preview color:muted alignment:NSTextAlignmentCenter];
        CGColorRelease(muted);
        return;
    }

    NSUInteger totalRows = (_emojis.count + kWAEmojiCols - 1) / kWAEmojiCols;
    NSUInteger firstRow = (NSUInteger)floor(MAX(0.0, dirtyRect.origin.y - kWAEmojiGridPadY) / kWAEmojiCellSize);
    NSUInteger lastRow = MIN(totalRows, (NSUInteger)ceil(MAX(0.0, CGRectGetMaxY(dirtyRect) - kWAEmojiGridPadY) / kWAEmojiCellSize) + 1);

    CGColorRef textCG = WAColorCreateCG(pal->textPrimary);
    CGColorRef hoverCG = WAColorCreateCG(pal->bgHoverAction);
    NSDictionary *attrs = @{
        (__bridge NSString *)kCTFontAttributeName: (__bridge id)WAEmojiSharedFont(),
        (__bridge NSString *)kCTForegroundColorAttributeName: (__bridge id)textCG,
    };

    for (NSUInteger row = firstRow; row < lastRow; row++) {
        for (NSUInteger col = 0; col < kWAEmojiCols; col++) {
            NSUInteger idx = row * kWAEmojiCols + col;
            if (idx >= _emojis.count) break;
            CGRect cell = CGRectMake(kWAEmojiGridPadX + (CGFloat)col * kWAEmojiCellSize,
                                     kWAEmojiGridPadY + (CGFloat)row * kWAEmojiCellSize, kWAEmojiCellSize, kWAEmojiCellSize);
            if ((NSInteger)idx == _hoveredIndex) MCFillRoundedRect(ctx, CGRectInset(cell, 2.0, 2.0), 8.0, hoverCG);

            NSAttributedString *as = [[NSAttributedString alloc] initWithString:_emojis[idx] attributes:attrs];
            CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
            if (line) {
                CGFloat asc = 0.0, desc = 0.0, lead = 0.0;
                double lw = CTLineGetTypographicBounds(line, &asc, &desc, &lead);
                CGContextSaveGState(ctx);
                CGContextSetTextMatrix(ctx, CGAffineTransformMakeScale(1.0, -1.0));
                CGContextSetTextPosition(ctx, cell.origin.x + floor((cell.size.width - (CGFloat)lw) * 0.5),
                                         cell.origin.y + floor((cell.size.height + asc - desc) * 0.5));
                CTLineDraw(line, ctx);
                CGContextRestoreGState(ctx);
                CFRelease(line);
            }
        }
    }
    CGColorRelease(hoverCG);
    CGColorRelease(textCG);
}

@end

#pragma mark - WAStickerGridView (Official WhatsApp 4-Col 72x72 Grid + Create Tile + Edit Multi-Select + Hover Animation)

@interface WAStickerGridView : MCDrawnView
@property (nonatomic, copy) NSArray<WAStickerItem *> *stickers;
@property (nonatomic, copy) NSString *emptyMessage;
@property (nonatomic) BOOL showCreateTile;
@property (nonatomic) BOOL showFavoriteDot;
@property (nonatomic) BOOL editMode;
@property (nonatomic, readonly) NSSet<NSString *> *selectedStickerIDs;
@property (nonatomic, copy, nullable) void (^onPickSticker)(WAStickerItem *sticker);
@property (nonatomic, copy, nullable) void (^onCreateStickerClick)(void);
@property (nonatomic, copy, nullable) void (^onToggleFavorite)(WAStickerItem *sticker);
@property (nonatomic, copy, nullable) void (^onRemoveSticker)(WAStickerItem *sticker);
@property (nonatomic, copy, nullable) void (^onRequestDownload)(WAStickerItem *sticker);
@property (nonatomic, copy, nullable) void (^onSelectionChanged)(NSUInteger selectedCount);

- (void)updateStickers:(NSArray<WAStickerItem *> *)stickers visibleRect:(CGRect)visibleRect;
- (void)prefetchStickersForVisibleRect:(CGRect)visibleRect;
- (void)clearSelection;
- (void)releaseImages;
@end

@implementation WAStickerGridView {
    NSInteger _hoveredSlot; // grid slot index (slot 0 = Create tile when _showCreateTile)
    BOOL _hoveredStar;
    NSTrackingArea *_trackingArea;
    NSMutableDictionary<NSString *, id> *_imagesByID;
    NSMutableSet<NSString *> *_inFlightIDs;
    NSMutableSet<NSString *> *_downloadRequestedIDs;
    NSMutableSet<NSString *> *_selectedIDs;

    // Lightweight single-cell animated WebP hover preview (released immediately on hover exit / close).
    NSString *_animStickerID;
    NSArray *_animFrames; // array of CGImageRef bridged as id
    NSArray<NSNumber *> *_animDelays;
    NSUInteger _animFrameIndex;
    NSTimer *_animTimer;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _stickers = @[];
    _hoveredSlot = -1;
    _imagesByID = [NSMutableDictionary new];
    _inFlightIDs = [NSMutableSet new];
    _downloadRequestedIDs = [NSMutableSet new];
    _selectedIDs = [NSMutableSet new];
    return self;
}

- (void)dealloc {
    [self _stopHoverAnimation];
    [self releaseImages];
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }
- (NSSet<NSString *> *)selectedStickerIDs { return [_selectedIDs copy]; }

- (void)_stopHoverAnimation {
    [_animTimer invalidate];
    _animTimer = nil;
    _animStickerID = nil;
    _animFrames = nil;
    _animDelays = nil;
    _animFrameIndex = 0;
}

- (void)releaseImages {
    [self _stopHoverAnimation];
    [_imagesByID removeAllObjects];
    [_inFlightIDs removeAllObjects];
    [self mcClearBackingStore];
}

- (void)clearSelection {
    if (_selectedIDs.count == 0) return;
    [_selectedIDs removeAllObjects];
    if (_onSelectionChanged) _onSelectionChanged(0);
    [self setNeedsDisplay:YES];
}

- (void)setEditMode:(BOOL)editMode {
    if (_editMode == editMode) return;
    _editMode = editMode;
    [self _stopHoverAnimation];
    if (!editMode) {
        [_selectedIDs removeAllObjects];
        if (_onSelectionChanged) _onSelectionChanged(0);
    }
    [self _resizeToFit];
    [self setNeedsDisplay:YES];
}

- (void)setShowCreateTile:(BOOL)showCreateTile {
    if (_showCreateTile == showCreateTile) return;
    _showCreateTile = showCreateTile;
    [self _resizeToFit];
    [self setNeedsDisplay:YES];
}

- (NSUInteger)_totalSlotCount {
    return _stickers.count + (_showCreateTile ? 1u : 0u);
}

- (void)_resizeToFit {
    NSUInteger slots = [self _totalSlotCount];
    NSUInteger rows = (slots + kWAStickerCols - 1) / kWAStickerCols;
    CGFloat rowStride = kWAStickerCellSize + kWAStickerRowGap;
    CGFloat minH = 320.0;
    CGFloat h = rows > 0 ? MAX(minH, kWAStickerGridPadY * 2.0 + (CGFloat)rows * rowStride - kWAStickerRowGap) : minH;
    CGFloat w = self.frame.size.width > 0.0 ? self.frame.size.width : kWAPickerWidth;
    if (fabs(self.frame.size.height - h) > 0.5) {
        [self setFrameSize:NSMakeSize(w, h)];
    }
}

- (void)setStickers:(NSArray<WAStickerItem *> *)stickers {
    [self updateStickers:stickers visibleRect:self.visibleRect];
}

- (void)updateStickers:(NSArray<WAStickerItem *> *)stickers visibleRect:(CGRect)visibleRect {
    _stickers = [stickers ?: @[] copy];
    // Prune selection IDs that are no longer present.
    if (_selectedIDs.count > 0) {
        NSMutableSet<NSString *> *live = [NSMutableSet setWithCapacity:_stickers.count];
        for (WAStickerItem *st in _stickers) if (st.stickerID.length) [live addObject:st.stickerID];
        [_selectedIDs intersectSet:live];
    }
    [self _resizeToFit];
    [self prefetchStickersForVisibleRect:visibleRect];
    [self setNeedsDisplay:YES];
}

- (void)prefetchStickersForVisibleRect:(CGRect)visibleRect {
    if (_stickers.count == 0) return;
    CGFloat rowStride = kWAStickerCellSize + kWAStickerRowGap;
    CGFloat visTop = CGRectIsEmpty(visibleRect) ? 0.0 : MAX(0.0, visibleRect.origin.y);
    CGFloat visH = (CGRectIsEmpty(visibleRect) || visibleRect.size.height < 40.0) ? 400.0 : visibleRect.size.height;
    NSInteger firstRow = MAX((NSInteger)0, (NSInteger)floor((visTop - kWAStickerGridPadY) / rowStride) - 1);
    NSInteger lastRow = (NSInteger)ceil((visTop + visH - kWAStickerGridPadY) / rowStride) + 2;

    NSUInteger offset = _showCreateTile ? 1u : 0u;
    NSUInteger firstSlot = (NSUInteger)firstRow * kWAStickerCols;
    NSUInteger lastSlot = MIN([self _totalSlotCount], (NSUInteger)MAX((NSInteger)1, lastRow) * kWAStickerCols);

    MCImageCache *cache = [MCImageCache sharedCache];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSUInteger downloadsThisPass = 0;

    for (NSUInteger slot = firstSlot; slot < lastSlot; slot++) {
        if (slot < offset) continue;
        NSUInteger idx = slot - offset;
        if (idx >= _stickers.count) break;
        WAStickerItem *st = _stickers[idx];
        if (!st.stickerID.length) continue;
        if (_imagesByID[st.stickerID]) continue;

        if (st.localPath.length && [fm fileExistsAtPath:st.localPath]) {
            CGImageRef cached = [cache cachedImageForPath:st.localPath maxPixelSize:160];
            if (cached) {
                _imagesByID[st.stickerID] = (__bridge id)cached;
                continue;
            }
            if ([_inFlightIDs containsObject:st.stickerID]) continue;
            [_inFlightIDs addObject:st.stickerID];
            NSString *sid = [st.stickerID copy];
            NSString *path = [st.localPath copy];
            __weak typeof(self) weakSelf = self;
            [cache loadImageAtPath:path maxPixelSize:160 completion:^(CGImageRef _Nullable image) {
                WAStickerGridView *s = weakSelf;
                if (!s) return;
                [s->_inFlightIDs removeObject:sid];
                if (image) {
                    s->_imagesByID[sid] = (__bridge id)image;
                    [s setNeedsDisplay:YES];
                }
            }];
        } else if (st.directPath.length && _onRequestDownload &&
                   ![_downloadRequestedIDs containsObject:st.stickerID] &&
                   downloadsThisPass < kWAStickerMaxBatchDownloads) {
            [_downloadRequestedIDs addObject:st.stickerID];
            downloadsThisPass++;
            _onRequestDownload(st);
        }
    }
}

- (CGRect)_cellRectAtSlot:(NSUInteger)slot {
    CGFloat w = self.bounds.size.width > 0.0 ? self.bounds.size.width : kWAPickerWidth;
    CGFloat colGap = MAX(0.0, floor((w - kWAStickerGridPadX * 2.0 - kWAStickerCellSize * kWAStickerCols) / MAX(1.0, (CGFloat)(kWAStickerCols - 1))));
    NSUInteger col = slot % kWAStickerCols;
    NSUInteger row = slot / kWAStickerCols;
    return CGRectMake(kWAStickerGridPadX + (CGFloat)col * (kWAStickerCellSize + colGap),
                      kWAStickerGridPadY + (CGFloat)row * (kWAStickerCellSize + kWAStickerRowGap),
                      kWAStickerCellSize, kWAStickerCellSize);
}

- (CGRect)_starRectForCell:(CGRect)cell {
    return CGRectMake(CGRectGetMaxX(cell) - 22.0, CGRectGetMinY(cell) + 2.0, 20.0, 20.0);
}

- (NSInteger)_slotAtPoint:(NSPoint)pt {
    NSUInteger total = [self _totalSlotCount];
    for (NSUInteger i = 0; i < total; i++) {
        if (CGRectContainsPoint([self _cellRectAtSlot:i], pt)) return (NSInteger)i;
    }
    return -1;
}

- (nullable WAStickerItem *)_stickerAtSlot:(NSInteger)slot {
    if (slot < 0) return nil;
    NSUInteger offset = _showCreateTile ? 1u : 0u;
    if ((NSUInteger)slot < offset) return nil;
    NSUInteger idx = (NSUInteger)slot - offset;
    return (idx < _stickers.count) ? _stickers[idx] : nil;
}

- (void)_startHoverAnimationIfNeededForSticker:(nullable WAStickerItem *)st {
    if (_editMode || !st || !st.localPath.length ||
        !(st.isAnimated || [st.localPath.lowercaseString hasSuffix:@".webp"])) {
        [self _stopHoverAnimation];
        return;
    }
    if ([_animStickerID isEqualToString:st.stickerID]) return;
    [self _stopHoverAnimation];

    NSString *sid = [st.stickerID copy];
    NSString *path = [st.localPath copy];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURL *url = [NSURL fileURLWithPath:path];
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        if (!src) return;
        size_t count = CGImageSourceGetCount(src);
        if (count <= 1) { CFRelease(src); return; }

        size_t maxFrames = MIN(count, (size_t)30);
        NSMutableArray *frames = [NSMutableArray arrayWithCapacity:maxFrames];
        NSMutableArray<NSNumber *> *delays = [NSMutableArray arrayWithCapacity:maxFrames];
        NSDictionary *thumbOpts = @{
            (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @144,
            (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        };
        for (size_t i = 0; i < maxFrames; i++) {
            CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, i, (__bridge CFDictionaryRef)thumbOpts);
            if (!cg) continue;
            [frames addObject:(__bridge_transfer id)cg];
            double delay = 0.08;
            CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, i, NULL);
            if (props) {
                NSDictionary *d = (__bridge NSDictionary *)props;
                NSDictionary *webp = d[(__bridge id)kCGImagePropertyWebPDictionary];
                NSNumber *n = webp[(__bridge id)kCGImagePropertyWebPUnclampedDelayTime]
                           ?: webp[(__bridge id)kCGImagePropertyWebPDelayTime];
                if (n && n.doubleValue >= 0.02) delay = MIN(0.5, n.doubleValue);
                CFRelease(props);
            }
            [delays addObject:@(delay)];
        }
        CFRelease(src);
        if (frames.count <= 1) return;

        dispatch_async(dispatch_get_main_queue(), ^{
            WAStickerGridView *s = weakSelf;
            if (!s || s->_editMode) return;
            WAStickerItem *cur = [s _stickerAtSlot:s->_hoveredSlot];
            if (!cur || ![cur.stickerID isEqualToString:sid]) return;
            s->_animStickerID = sid;
            s->_animFrames = frames;
            s->_animDelays = delays;
            s->_animFrameIndex = 0;
            [s _scheduleNextAnimFrame];
        });
    });
}

- (void)_scheduleNextAnimFrame {
    [_animTimer invalidate];
    _animTimer = nil;
    if (_animFrames.count <= 1) return;
    NSTimeInterval delay = (_animFrameIndex < _animDelays.count) ? _animDelays[_animFrameIndex].doubleValue : 0.08;
    __weak typeof(self) weakSelf = self;
    _animTimer = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
        (void)timer;
        WAStickerGridView *s = weakSelf;
        if (!s || s->_animFrames.count <= 1) return;
        s->_animFrameIndex = (s->_animFrameIndex + 1) % s->_animFrames.count;
        [s setNeedsDisplay:YES];
        [s _scheduleNextAnimFrame];
    }];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                   owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger next = [self _slotAtPoint:pt];
    WAStickerItem *st = [self _stickerAtSlot:next];
    BOOL overStar = (!_editMode && st != nil && CGRectContainsPoint([self _starRectForCell:[self _cellRectAtSlot:(NSUInteger)next]], pt));
    if (next != _hoveredSlot || overStar != _hoveredStar) {
        _hoveredSlot = next;
        _hoveredStar = overStar;
        [self _startHoverAnimationIfNeededForSticker:st];
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseExited:(NSEvent *)event {
    if (_hoveredSlot != -1 || _hoveredStar) {
        _hoveredSlot = -1;
        _hoveredStar = NO;
        [self _stopHoverAnimation];
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger slot = [self _slotAtPoint:pt];
    if (slot < 0) return;

    if (_showCreateTile && slot == 0) {
        if (_onCreateStickerClick) _onCreateStickerClick();
        return;
    }

    WAStickerItem *st = [self _stickerAtSlot:slot];
    if (!st) return;

    if (_editMode) {
        if ([_selectedIDs containsObject:st.stickerID]) [_selectedIDs removeObject:st.stickerID];
        else [_selectedIDs addObject:st.stickerID];
        if (_onSelectionChanged) _onSelectionChanged(_selectedIDs.count);
        [self setNeedsDisplay:YES];
        return;
    }

    CGRect cell = [self _cellRectAtSlot:(NSUInteger)slot];
    if (CGRectContainsPoint([self _starRectForCell:cell], pt)) {
        if (_onToggleFavorite) _onToggleFavorite(st);
        return;
    }
    if (_onPickSticker) _onPickSticker(st);
}

- (nullable NSMenu *)menuForEvent:(NSEvent *)event {
    if (_editMode) return nil;
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger slot = [self _slotAtPoint:pt];
    WAStickerItem *st = [self _stickerAtSlot:slot];
    if (!st) return nil;

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    NSMenuItem *sendItem = [[NSMenuItem alloc] initWithTitle:@"Send Sticker" action:@selector(_menuSendSticker:) keyEquivalent:@""];
    sendItem.target = self;
    sendItem.representedObject = st;
    [menu addItem:sendItem];

    NSMenuItem *favItem = [[NSMenuItem alloc] initWithTitle:(st.favorite ? @"Remove from Favorites" : @"Add to Favorites")
                                                     action:@selector(_menuToggleFav:)
                                              keyEquivalent:@""];
    favItem.target = self;
    favItem.representedObject = st;
    [menu addItem:favItem];

    if (_onRemoveSticker) {
        [menu addItem:[NSMenuItem separatorItem]];
        NSMenuItem *rmItem = [[NSMenuItem alloc] initWithTitle:@"Remove Sticker" action:@selector(_menuRemoveSticker:) keyEquivalent:@""];
        rmItem.target = self;
        rmItem.representedObject = st;
        [menu addItem:rmItem];
    }
    return menu;
}

- (void)_menuSendSticker:(NSMenuItem *)sender {
    WAStickerItem *st = sender.representedObject;
    if (st && _onPickSticker) _onPickSticker(st);
}

- (void)_menuToggleFav:(NSMenuItem *)sender {
    WAStickerItem *st = sender.representedObject;
    if (st && _onToggleFavorite) _onToggleFavorite(st);
}

- (void)_menuRemoveSticker:(NSMenuItem *)sender {
    WAStickerItem *st = sender.representedObject;
    if (st && _onRemoveSticker) _onRemoveSticker(st);
}

- (void)_drawCreateStickerTileInContext:(CGContextRef)ctx rect:(CGRect)cell hovered:(BOOL)hovered isDark:(BOOL)isDark pal:(const WAColorPalette *)pal {
    CGColorRef fillCG = WAColorCreateCG(WAColorHex(isDark ? (hovered ? 0x353939 : 0x2A2D2D) : (hovered ? 0xE2E5E8 : 0xECEEF0), 1.0));
    CGColorRef borderCG = WAColorCreateCG(WAColorHex(isDark ? 0x545657 : 0xC6CACF, 1.0));
    CGColorRef txtCG = WAColorCreateCG(pal->textPrimary);
    CGColorRef iconBgCG = WAColorCreateCG(WAColorHex(isDark ? 0x3E4343 : 0xDCE0E4, 1.0));

    CGRect tile = CGRectInset(cell, 1.0, 1.0);
    MCFillRoundedRect(ctx, tile, 14.0, fillCG);

    CGContextSaveGState(ctx);
    CGFloat dash[2] = { 4.0, 3.0 };
    CGContextSetLineDash(ctx, 0.0, dash, 2);
    MCStrokeRoundedRect(ctx, CGRectInset(tile, 0.5, 0.5), 14.0, 1.0, borderCG);
    CGContextRestoreGState(ctx);

    CGRect badge = CGRectMake(floor(CGRectGetMidX(tile) - 12.0), CGRectGetMinY(tile) + 12.0, 24.0, 24.0);
    MCFillRoundedRect(ctx, badge, 12.0, iconBgCG);
    WADrawIcon(ctx, WAIconPlus, CGRectInset(badge, 5.0, 5.0), txtCG);

    WATextStyle lblStyle = { 10.5, NSFontWeightMedium, 12.5, 0.0, NO };
    [[WATextMeasureEngine sharedEngine] drawWrappedText:@"Create\nsticker" inContext:ctx
                                                   rect:CGRectMake(tile.origin.x + 4.0, CGRectGetMaxY(badge) + 4.0, tile.size.width - 8.0, 26.0)
                                                  style:lblStyle italic:NO alignment:NSTextAlignmentCenter color:txtCG];

    CGColorRelease(fillCG);
    CGColorRelease(borderCG);
    CGColorRelease(txtCG);
    CGColorRelease(iconBgCG);
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    WATextMeasureEngine *eng = [WATextMeasureEngine sharedEngine];

    NSUInteger totalSlots = [self _totalSlotCount];
    if (_stickers.count == 0 && !_showCreateTile) {
        NSString *msg = _emptyMessage.length ? _emptyMessage : @"No stickers yet";
        CGColorRef secCG = WAColorCreateCG(pal->textSecondary);
        CGRect iconRect = CGRectMake(floor((self.bounds.size.width - 30.0) * 0.5), 84.0, 30.0, 30.0);
        WADrawIcon(ctx, WAIconSticker, iconRect, secCG);
        [eng drawWrappedText:msg inContext:ctx
                        rect:CGRectMake(28.0, 124.0, MAX(40.0, self.bounds.size.width - 56.0), 54.0)
                       style:WAThemeTypography()->preview italic:NO alignment:NSTextAlignmentCenter color:secCG];
        CGColorRelease(secCG);
        return;
    }

    CGColorRef hoverCG = WAColorCreateCG(WAColorHex(isDark ? 0xFFFFFF : 0x000000, isDark ? 0.08 : 0.06));
    CGColorRef surfaceCG = WAColorCreateCG(WAColorHex(isDark ? 0x282A2B : 0xECEEF0, 1.0));
    CGColorRef secCG = WAColorCreateCG(pal->textSecondary);
    CGColorRef accentCG = WAColorCreateCG(pal->accent);
    CGColorRef whiteCG = WAColorCreateCG(WAColorHex(0xFFFFFF, 1.0));

    for (NSUInteger slot = 0; slot < totalSlots; slot++) {
        CGRect cell = [self _cellRectAtSlot:slot];
        if (!CGRectIntersectsRect(cell, dirtyRect)) continue;
        BOOL hovered = ((NSInteger)slot == _hoveredSlot);

        if (_showCreateTile && slot == 0) {
            [self _drawCreateStickerTileInContext:ctx rect:cell hovered:hovered isDark:isDark pal:pal];
            continue;
        }

        WAStickerItem *st = [self _stickerAtSlot:(NSInteger)slot];
        if (!st) continue;
        BOOL selected = _editMode && [_selectedIDs containsObject:st.stickerID];

        if (hovered || selected) {
            MCFillRoundedRect(ctx, cell, 12.0, hoverCG);
        }

        CGRect imgBox = CGRectInset(cell, 4.0, 4.0);
        CGImageRef img = NULL;
        if (!_editMode && [_animStickerID isEqualToString:st.stickerID] && _animFrameIndex < _animFrames.count) {
            img = (__bridge CGImageRef)_animFrames[_animFrameIndex];
        }
        if (!img) {
            img = (__bridge CGImageRef)_imagesByID[st.stickerID];
        }

        if (img) {
            CGFloat iw = (CGFloat)CGImageGetWidth(img);
            CGFloat ih = (CGFloat)CGImageGetHeight(img);
            CGRect drawR = imgBox;
            if (iw > 0.0 && ih > 0.0) {
                CGFloat sc = MIN(imgBox.size.width / iw, imgBox.size.height / ih);
                CGFloat dw = iw * sc, dh = ih * sc;
                drawR = CGRectMake(imgBox.origin.x + (imgBox.size.width - dw) * 0.5,
                                   imgBox.origin.y + (imgBox.size.height - dh) * 0.5, dw, dh);
            }
            CGContextSaveGState(ctx);
            if (_editMode && !selected) CGContextSetAlpha(ctx, 0.85);
            CGContextTranslateCTM(ctx, CGRectGetMinX(drawR), CGRectGetMaxY(drawR));
            CGContextScaleCTM(ctx, 1.0, -1.0);
            CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, drawR.size.width, drawR.size.height), img);
            CGContextRestoreGState(ctx);
        } else {
            MCFillRoundedRect(ctx, CGRectInset(cell, 6.0, 6.0), 12.0, surfaceCG);
            WADrawIcon(ctx, WAIconSticker, CGRectInset(cell, 23.0, 23.0), secCG);
        }

        if (_editMode) {
            CGRect chkR = [self _starRectForCell:cell];
            if (selected) {
                MCFillRoundedRect(ctx, chkR, 10.0, accentCG);
                WADrawIcon(ctx, WAIconCheck, CGRectInset(chkR, 4.0, 4.0), whiteCG);
            } else {
                CGColorRef ringBg = WAColorCreateCG(WAColorHex(0x000000, 0.35));
                CGColorRef ringBorder = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.85));
                MCFillRoundedRect(ctx, chkR, 10.0, ringBg);
                MCStrokeRoundedRect(ctx, CGRectInset(chkR, 0.75, 0.75), 9.5, 1.5, ringBorder);
                CGColorRelease(ringBg);
                CGColorRelease(ringBorder);
            }
        } else if (hovered) {
            CGRect starR = [self _starRectForCell:cell];
            CGColorRef starBg = WAColorCreateCG(WAColorHex(isDark ? 0x18191A : 0xFFFFFF, 0.90));
            MCFillRoundedRect(ctx, starR, 10.0, starBg);
            CGColorRelease(starBg);
            WADrawIcon(ctx, st.favorite ? WAIconStarFilled : WAIconStar,
                       CGRectInset(starR, 4.0, 4.0),
                       (st.favorite || _hoveredStar) ? accentCG : secCG);
        } else if (st.favorite && _showFavoriteDot) {
            // Subtle non-intrusive favorite indicator in All view without cluttering the sticker.
            CGRect dotR = CGRectMake(CGRectGetMaxX(cell) - 15.0, CGRectGetMaxY(cell) - 15.0, 12.0, 12.0);
            CGColorRef dotBg = WAColorCreateCG(WAColorHex(isDark ? 0x1D1E1E : 0xFFFFFF, 0.82));
            MCFillRoundedRect(ctx, dotR, 6.0, dotBg);
            CGColorRelease(dotBg);
            WADrawIcon(ctx, WAIconStarFilled, CGRectInset(dotR, 2.0, 2.0), accentCG);
        }
    }

    CGColorRelease(hoverCG);
    CGColorRelease(surfaceCG);
    CGColorRelease(secCG);
    CGColorRelease(accentCG);
    CGColorRelease(whiteCG);
}

@end

#pragma mark - WAStickerBottomBar (Official WhatsApp 40pt Bottom Pack/Action & Edit Toolbar)

@interface WAStickerBottomBar : MCDrawnView
@property (nonatomic) BOOL editMode;
@property (nonatomic) NSUInteger selectedCount;
@property (nonatomic) WAStickerFilterKind activeFilter;
@property (nonatomic, copy, nullable) void (^onJumpFilter)(WAStickerFilterKind filter);
@property (nonatomic, copy, nullable) void (^onPressCreate)(void);
@property (nonatomic, copy, nullable) void (^onPressEditFavorite)(void);
@property (nonatomic, copy, nullable) void (^onPressEditRemove)(void);
@end

@implementation WAStickerBottomBar {
    WAButton *_recentBtn;
    WAButton *_favBtn;
    WAButton *_createBtn;
    WAButton *_editStarBtn;
    WAButton *_editTrashBtn;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    __weak typeof(self) weakSelf = self;

    _recentBtn = [[WAButton alloc] initWithFrame:NSMakeRect(12.0, 4.0, 32.0, 32.0)
                                           title:nil icon:WAIconClock hasIcon:YES style:WAButtonStyleIcon];
    _recentBtn.accessibilityTitle = @"Recent stickers";
    _recentBtn.onPress = ^{ WAStickerBottomBar *s = weakSelf; if (s && s.onJumpFilter) s.onJumpFilter(WAStickerFilterAll); };
    [self addSubview:_recentBtn];

    _favBtn = [[WAButton alloc] initWithFrame:NSMakeRect(48.0, 4.0, 32.0, 32.0)
                                        title:nil icon:WAIconStarFilled hasIcon:YES style:WAButtonStyleIcon];
    _favBtn.accessibilityTitle = @"Favorite stickers";
    _favBtn.onPress = ^{ WAStickerBottomBar *s = weakSelf; if (s && s.onJumpFilter) s.onJumpFilter(WAStickerFilterFavorites); };
    [self addSubview:_favBtn];

    _createBtn = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 4.0, 32.0, 32.0)
                                           title:nil icon:WAIconPlus hasIcon:YES style:WAButtonStyleIcon];
    _createBtn.accessibilityTitle = @"Create sticker";
    _createBtn.onPress = ^{ WAStickerBottomBar *s = weakSelf; if (s && s.onPressCreate) s.onPressCreate(); };
    [self addSubview:_createBtn];

    _editStarBtn = [[WAButton alloc] initWithFrame:NSMakeRect(12.0, 4.0, 34.0, 32.0)
                                             title:nil icon:WAIconStar hasIcon:YES style:WAButtonStyleIcon];
    _editStarBtn.accessibilityTitle = @"Toggle favorite";
    _editStarBtn.hidden = YES;
    _editStarBtn.onPress = ^{ WAStickerBottomBar *s = weakSelf; if (s && s.onPressEditFavorite) s.onPressEditFavorite(); };
    [self addSubview:_editStarBtn];

    _editTrashBtn = [[WAButton alloc] initWithFrame:NSMakeRect(0.0, 4.0, 34.0, 32.0)
                                              title:nil icon:WAIconTrash hasIcon:YES style:WAButtonStyleIcon];
    _editTrashBtn.accessibilityTitle = @"Remove selected stickers";
    _editTrashBtn.hidden = YES;
    _editTrashBtn.onPress = ^{ WAStickerBottomBar *s = weakSelf; if (s && s.onPressEditRemove) s.onPressEditRemove(); };
    [self addSubview:_editTrashBtn];

    [self _syncState];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)setEditMode:(BOOL)editMode {
    _editMode = editMode;
    [self _syncState];
    [self setNeedsDisplay:YES];
}

- (void)setSelectedCount:(NSUInteger)selectedCount {
    _selectedCount = selectedCount;
    [self _syncState];
    [self setNeedsDisplay:YES];
}

- (void)setActiveFilter:(WAStickerFilterKind)activeFilter {
    _activeFilter = activeFilter;
    [self _syncState];
    [self setNeedsDisplay:YES];
}

- (void)_syncState {
    _recentBtn.hidden = _editMode;
    _favBtn.hidden = _editMode;
    _createBtn.hidden = _editMode;
    _editStarBtn.hidden = !_editMode;
    _editTrashBtn.hidden = !_editMode;
    _editStarBtn.enabled = (_selectedCount > 0);
    _editTrashBtn.enabled = (_selectedCount > 0);
    _recentBtn.selected = (_activeFilter != WAStickerFilterFavorites);
    _favBtn.selected = (_activeFilter == WAStickerFilterFavorites);
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width;
    _recentBtn.frame = CGRectMake(12.0, 4.0, 32.0, 32.0);
    _favBtn.frame = CGRectMake(48.0, 4.0, 32.0, 32.0);
    _createBtn.frame = CGRectMake(MAX(90.0, w - 44.0), 4.0, 32.0, 32.0);
    _editStarBtn.frame = CGRectMake(12.0, 4.0, 34.0, 32.0);
    _editTrashBtn.frame = CGRectMake(MAX(90.0, w - 46.0), 4.0, 34.0, 32.0);
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    CGColorRef sepCG = WAColorCreateCG(pal->separator);
    CGContextSetFillColorWithColor(ctx, sepCG);
    CGContextFillRect(ctx, CGRectMake(0.0, 0.0, self.bounds.size.width, 0.5));
    CGColorRelease(sepCG);

    if (_editMode) {
        NSString *lbl = [NSString stringWithFormat:@"%lu selected", (unsigned long)_selectedCount];
        CGColorRef txtCG = WAColorCreateCG(_selectedCount > 0 ? pal->textPrimary : pal->textSecondary);
        WATextStyle st = WAThemeTypography()->preview;
        [[WATextMeasureEngine sharedEngine] drawSingleLineText:lbl inContext:ctx
                                                          rect:CGRectMake(56.0, floor((self.bounds.size.height - st.lineHeight) * 0.5),
                                                                          MAX(40.0, self.bounds.size.width - 112.0), st.lineHeight)
                                                         style:st color:txtCG alignment:NSTextAlignmentCenter];
        CGColorRelease(txtCG);
    }
}

@end

#pragma mark - WAEmojiPickerContentView & WAEmojiPickerPopover

@interface WAEmojiPickerContentView : MCDrawnView
@property (nonatomic, readonly) WASearchField *searchField;
@property (nonatomic, readonly) WAButton *editButton;
@property (nonatomic, readonly) WAButton *cancelEditButton;
@property (nonatomic, readonly) WAExpressionModeControl *modeControl;
@property (nonatomic, readonly) WAStickerFilterBar *stickerFilterBar;
@property (nonatomic, readonly) WAEmojiCategoryBar *categoryBar;
@property (nonatomic, readonly) NSScrollView *scrollView;
@property (nonatomic, readonly) WAEmojiGridView *gridView;
@property (nonatomic, readonly) WAStickerGridView *stickerGridView;
@property (nonatomic, readonly) WAStickerBottomBar *stickerBottomBar;
@property (nonatomic) BOOL showStickersModeSwitch;
@property (nonatomic) NSInteger activeMode;
@property (nonatomic) BOOL editMode;
@end

@implementation WAEmojiPickerContentView {
    NSView *_dividerView;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.clipsToBounds = YES;

    _searchField = [[WASearchField alloc] initWithFrame:NSZeroRect];
    _searchField.placeholder = @"Search with text or emoji";
    _searchField.showKeyCap = NO;
    [self addSubview:_searchField];

    _editButton = [[WAButton alloc] initWithFrame:NSZeroRect title:nil icon:WAIconEdit hasIcon:YES style:WAButtonStyleIcon];
    _editButton.accessibilityTitle = @"Edit stickers";
    _editButton.hidden = YES;
    [self addSubview:_editButton];

    _cancelEditButton = [[WAButton alloc] initWithFrame:NSZeroRect title:@"Cancel" icon:WAIconClose hasIcon:NO style:WAButtonStyleSecondary];
    _cancelEditButton.accessibilityTitle = @"Cancel editing";
    _cancelEditButton.hidden = YES;
    [self addSubview:_cancelEditButton];

    _modeControl = [[WAExpressionModeControl alloc] initWithFrame:NSZeroRect];
    _modeControl.selectedSegment = 0;
    _modeControl.hidden = YES;
    [self addSubview:_modeControl];

    _stickerFilterBar = [[WAStickerFilterBar alloc] initWithFrame:NSZeroRect];
    _stickerFilterBar.hidden = YES;
    [self addSubview:_stickerFilterBar];

    _categoryBar = [[WAEmojiCategoryBar alloc] initWithFrame:NSZeroRect];
    [self addSubview:_categoryBar];

    _dividerView = [[NSView alloc] initWithFrame:NSZeroRect];
    _dividerView.wantsLayer = YES;
    [self addSubview:_dividerView];

    _scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _scrollView.drawsBackground = NO;
    _scrollView.borderType = NSNoBorder;
    _scrollView.hasHorizontalScroller = NO;
    _scrollView.hasVerticalScroller = YES;
    _scrollView.autohidesScrollers = YES;
    _scrollView.scrollerStyle = NSScrollerStyleOverlay;
    _scrollView.automaticallyAdjustsContentInsets = NO;
    _scrollView.contentView.postsBoundsChangedNotifications = YES;

    _gridView = [[WAEmojiGridView alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWAPickerWidth, 240.0)];
    _stickerGridView = [[WAStickerGridView alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWAPickerWidth, 320.0)];
    _scrollView.documentView = _gridView;
    [self addSubview:_scrollView];

    _stickerBottomBar = [[WAStickerBottomBar alloc] initWithFrame:NSZeroRect];
    _stickerBottomBar.hidden = YES;
    [self addSubview:_stickerBottomBar];

    [self _syncColors];
    [self _layoutChildren];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }

- (void)setShowStickersModeSwitch:(BOOL)show {
    _showStickersModeSwitch = show;
    if (!show) { _activeMode = 0; _editMode = NO; }
    [self _syncVisibility];
    [self _layoutChildren];
    [self setNeedsDisplay:YES];
}

- (void)setActiveMode:(NSInteger)activeMode {
    _activeMode = (activeMode == 1 && _showStickersModeSwitch) ? 1 : 0;
    if (_activeMode != 1) _editMode = NO;
    _modeControl.selectedSegment = _activeMode;
    _searchField.placeholder = (_activeMode == 1) ? @"Search with text or emoji" : @"Search emoji";
    _scrollView.documentView = (_activeMode == 1) ? (NSView *)_stickerGridView : (NSView *)_gridView;
    [self _syncVisibility];
    [self _layoutChildren];
    [self setNeedsDisplay:YES];
}

- (void)setEditMode:(BOOL)editMode {
    BOOL next = (editMode && _activeMode == 1);
    if (_editMode == next) return;
    _editMode = next;
    _stickerGridView.editMode = next;
    _stickerBottomBar.editMode = next;
    [self _syncVisibility];
    [self _layoutChildren];
    [self setNeedsDisplay:YES];
}

- (void)_syncVisibility {
    BOOL stickerMode = (_activeMode == 1);
    _searchField.hidden = _editMode;
    _editButton.hidden = (!stickerMode || _editMode);
    _cancelEditButton.hidden = !_editMode;
    _modeControl.hidden = (!_showStickersModeSwitch || _editMode);
    _stickerFilterBar.hidden = (!stickerMode || _editMode);
    _categoryBar.hidden = stickerMode;
    _stickerBottomBar.hidden = !stickerMode;
    _dividerView.hidden = stickerMode;
}

- (void)_syncColors {
    if (!_dividerView.layer) return;
    const WAColorPalette *pal = WAThemePaletteForDark(MCAppearanceIsDark(self.effectiveAppearance));
    CGColorRef sep = WAColorCreateCG(pal->separator);
    _dividerView.layer.backgroundColor = sep;
    CGColorRelease(sep);
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _syncColors];
    [_modeControl setNeedsDisplay:YES];
    [_stickerFilterBar setNeedsDisplay:YES];
    [_searchField setNeedsDisplay:YES];
    [_categoryBar setNeedsDisplay:YES];
    [_gridView setNeedsDisplay:YES];
    [_stickerGridView setNeedsDisplay:YES];
    [_stickerBottomBar setNeedsDisplay:YES];
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    CGRect b = self.bounds;

    // Exact official WhatsApp dark tray surface (#1D1E1E) or crisp light card with subtle hairline border.
    CGColorRef bgCG = WAColorCreateCG(isDark ? WAColorHex(0x1D1E1E, 0.985) : WAColorHex(0xFFFFFF, 0.99));
    CGColorRef borderCG = WAColorCreateCG(isDark ? WAColorHex(0xFFFFFF, 0.12) : WAColorHex(0x000000, 0.10));
    MCFillRoundedRect(ctx, b, 16.0, bgCG);
    MCStrokeRoundedRect(ctx, CGRectInset(b, 0.5, 0.5), 15.5, 1.0, borderCG);
    CGColorRelease(bgCG);
    CGColorRelease(borderCG);

    if (_editMode) {
        WATextStyle titleStyle = { 14.0, NSFontWeightSemibold, 18.0, 0.0, NO };
        CGColorRef txtCG = WAColorCreateCG(pal->textPrimary);
        [[WATextMeasureEngine sharedEngine] drawSingleLineText:@"Edit" inContext:ctx
                                                          rect:CGRectMake(64.0, 14.0, MAX(40.0, self.bounds.size.width - 128.0), 20.0)
                                                         style:titleStyle color:txtCG alignment:NSTextAlignmentCenter];
        CGColorRelease(txtCG);
    }
}

- (void)_layoutChildren {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat y = 12.0;

    if (_editMode) {
        _cancelEditButton.frame = CGRectMake(MAX(0.0, w - 68.0), 10.0, 56.0, 26.0);
        y = 44.0;
    } else {
        BOOL stickerMode = (_activeMode == 1);
        CGFloat searchW = stickerMode ? MAX(80.0, w - 56.0) : MAX(80.0, w - 24.0);
        _searchField.frame = CGRectMake(12.0, y, searchW, kWASearchBarHeight);
        if (stickerMode) {
            _editButton.frame = CGRectMake(w - 38.0, y + 3.0, 28.0, 28.0);
        }
        y += kWASearchBarHeight + 8.0;

        if (_showStickersModeSwitch) {
            CGFloat pillW = 184.0;
            _modeControl.frame = CGRectMake(floor((w - pillW) * 0.5), y + 2.0, pillW, 32.0);
            y += kWAModeToolbarHeight;
        }

        if (stickerMode) {
            _stickerFilterBar.frame = CGRectMake(0.0, y, w, kWAStickerFilterBarHeight);
            y += kWAStickerFilterBarHeight + 4.0;
        } else {
            _categoryBar.frame = CGRectMake(0.0, y, w, kWACategoryBarHeight);
            y += kWACategoryBarHeight + 2.0;
            _dividerView.frame = CGRectMake(0.0, y, w, 0.5);
            y += 1.0;
        }
    }

    CGFloat bottomReserve = (_activeMode == 1) ? kWAStickerBottomBarHeight : 0.0;
    _scrollView.frame = CGRectMake(0.0, y, w, MAX(0.0, h - y - bottomReserve));
    if (_activeMode == 1) {
        _stickerBottomBar.frame = CGRectMake(0.0, MAX(0.0, h - kWAStickerBottomBarHeight), w, kWAStickerBottomBarHeight);
        [_stickerBottomBar layout];
    }
    if (fabs(_gridView.frame.size.width - w) > 0.5) [_gridView setFrameSize:NSMakeSize(w, _gridView.frame.size.height)];
    if (fabs(_stickerGridView.frame.size.width - w) > 0.5) [_stickerGridView setFrameSize:NSMakeSize(w, _stickerGridView.frame.size.height)];
}

- (void)layout { [super layout]; [self _layoutChildren]; }
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; [self _layoutChildren]; }

@end

#pragma mark - Lightweight Floating Popover Panel (avoids Tahoe NSPopover +180MB Metal Glass bloat)

@interface WAPopoverPanel : NSPanel
@property (nonatomic) BOOL allowsKeyFocus;
@property (nonatomic, copy, nullable) void (^onEscape)(void);
@end

@implementation WAPopoverPanel
- (BOOL)canBecomeKeyWindow { return _allowsKeyFocus; }
- (BOOL)canBecomeMainWindow { return NO; }
- (void)cancelOperation:(id)sender {
    (void)sender;
    if (_onEscape) _onEscape();
}
@end

static WAPopoverPanel *WACreatePopoverPanel(NSSize size, BOOL allowsKeyFocus, CGFloat cornerRadius, NSView *contentView) {
    NSWindowStyleMask mask = NSWindowStyleMaskBorderless | (allowsKeyFocus ? 0 : NSWindowStyleMaskNonactivatingPanel);
    WAPopoverPanel *panel = [[WAPopoverPanel alloc] initWithContentRect:NSMakeRect(0.0, 0.0, size.width, size.height)
                                                              styleMask:mask
                                                                backing:NSBackingStoreBuffered
                                                                  defer:NO];
    panel.allowsKeyFocus = allowsKeyFocus;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.hidesOnDeactivate = NO;
    panel.releasedWhenClosed = NO;
    panel.movable = NO;
    contentView.wantsLayer = YES;
    contentView.layer.cornerRadius = cornerRadius;
    contentView.layer.masksToBounds = YES;
    panel.contentView = contentView;
    return panel;
}

static NSRect WAPositionPopoverFrame(NSRect anchorRectInView, NSView *view, NSRectEdge preferredEdge, NSSize size, BOOL alignLeftEdge) {
    NSWindow *win = view.window;
    NSRect inWin = [view convertRect:anchorRectInView toView:nil];
    NSRect anchorScreen = [win convertRectToScreen:inWin];
    NSScreen *screen = win.screen ?: NSScreen.mainScreen;
    NSRect vis = screen ? screen.visibleFrame : NSMakeRect(0.0, 0.0, 1440.0, 900.0);
    const CGFloat margin = 8.0;
    const CGFloat gap = 6.0;

    // For flipped AppKit views, preferredEdge == NSRectEdgeMinY means above the anchor in screen coords.
    BOOL placeAbove = (preferredEdge == NSRectEdgeMinY && view.isFlipped) ||
                      (preferredEdge == NSRectEdgeMaxY && !view.isFlipped);
    CGFloat y = placeAbove ? (NSMaxY(anchorScreen) + gap) : (NSMinY(anchorScreen) - size.height - gap);
    if (placeAbove && y + size.height > NSMaxY(vis) - margin) {
        CGFloat alt = NSMinY(anchorScreen) - size.height - gap;
        if (alt >= NSMinY(vis) + margin) y = alt;
    } else if (!placeAbove && y < NSMinY(vis) + margin) {
        CGFloat alt = NSMaxY(anchorScreen) + gap;
        if (alt + size.height <= NSMaxY(vis) - margin) y = alt;
    }
    if (y + size.height > NSMaxY(vis) - margin) y = NSMaxY(vis) - margin - size.height;
    if (y < NSMinY(vis) + margin) y = NSMinY(vis) + margin;

    CGFloat x = alignLeftEdge ? (NSMinX(anchorScreen) - 8.0) : (NSMidX(anchorScreen) - size.width * 0.5);
    if (x + size.width > NSMaxX(vis) - margin) x = NSMaxX(vis) - margin - size.width;
    if (x < NSMinX(vis) + margin) x = NSMinX(vis) + margin;
    return NSMakeRect(floor(x), floor(y), size.width, size.height);
}

@implementation WAEmojiPickerPopover {
    WAPopoverPanel *_panel;
    WAEmojiPickerContentView *_contentView;
    BOOL _shown;
    id _outsideClickMonitor;
    NSMutableArray<NSString *> *_recentEmojis;
    NSArray<WAStickerItem *> *_allStickers;
    NSInteger _selectedCategory;
    NSInteger _lastSelectedMode;
    WAStickerFilterKind _stickerFilter;
    NSString *_searchQuery;
    __weak NSWindow *_anchorWindow;
    void (^_onSelect)(NSString *emoji);
    void (^_onSelectSticker)(WAStickerItem *sticker);
    void (^_onToggleFavorite)(WAStickerItem *sticker);
    void (^_onRequestDownload)(WAStickerItem *sticker);
    void (^_onCreateSticker)(NSString *filePath);
    void (^_onRemoveStickers)(NSArray<WAStickerItem *> *stickers);
}

+ (instancetype)sharedPicker {
    static WAEmojiPickerPopover *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[WAEmojiPickerPopover alloc] init]; });
    return shared;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _recentEmojis = [NSMutableArray arrayWithCapacity:kWAMaxRecentEmojis];
    const size_t n = sizeof(kWADefaultQuickEmojis) / sizeof(kWADefaultQuickEmojis[0]);
    for (size_t i = 0; i < n; i++) [_recentEmojis addObject:[NSString stringWithUTF8String:kWADefaultQuickEmojis[i]]];
    _allStickers = @[];
    _searchQuery = @"";
    _stickerFilter = WAStickerFilterAll;
    _lastSelectedMode = 1; // Open straight to Stickers by default from composer, remembering last pick.
    return self;
}

- (void)dealloc {
    if (_outsideClickMonitor) {
        [NSEvent removeMonitor:_outsideClickMonitor];
        _outsideClickMonitor = nil;
    }
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (BOOL)isShown { return _shown && _panel != nil; }
- (NSInteger)activeMode { return _contentView ? _contentView.activeMode : 0; }
- (BOOL)isEditMode { return _contentView ? _contentView.editMode : NO; }

- (void)_ensurePopover {
    if (_panel) return;
    _contentView = [[WAEmojiPickerContentView alloc] initWithFrame:NSMakeRect(0.0, 0.0, kWAPickerWidth, kWAPickerHeight)];
    __weak typeof(self) weakSelf = self;

    _contentView.modeControl.onSelectSegment = ^(NSInteger seg) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s) return;
        s->_lastSelectedMode = seg;
        s->_contentView.activeMode = seg;
        if (seg == 1) [s _refreshStickersResetScroll:YES];
        else [s _refreshEmojis];
    };
    _contentView.editButton.onPress = ^{
        WAEmojiPickerPopover *s = weakSelf;
        if (!s) return;
        s->_contentView.editMode = YES;
        s->_contentView.stickerBottomBar.selectedCount = 0;
        [s _refreshStickersResetScroll:NO];
    };
    _contentView.cancelEditButton.onPress = ^{
        WAEmojiPickerPopover *s = weakSelf;
        if (!s) return;
        s->_contentView.editMode = NO;
        [s _refreshStickersResetScroll:NO];
    };
    _contentView.stickerFilterBar.onSelectFilter = ^(WAStickerFilterKind filter) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s) return;
        s->_stickerFilter = filter;
        [s _refreshStickersResetScroll:YES];
    };
    _contentView.stickerBottomBar.onJumpFilter = ^(WAStickerFilterKind filter) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s) return;
        s->_stickerFilter = filter;
        [s _refreshStickersResetScroll:YES];
    };
    _contentView.stickerBottomBar.onPressCreate = ^{
        [weakSelf _presentCreateStickerPanel];
    };
    _contentView.stickerBottomBar.onPressEditFavorite = ^{
        [weakSelf _toggleFavoriteSelectedStickers];
    };
    _contentView.stickerBottomBar.onPressEditRemove = ^{
        [weakSelf _removeSelectedStickers];
    };
    _contentView.searchField.onTextChange = ^(NSString *text) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s) return;
        s->_searchQuery = [text ?: @"" copy];
        if (s->_contentView.activeMode == 1) [s _refreshStickersResetScroll:YES];
        else [s _refreshEmojis];
    };
    _contentView.searchField.onEscape = ^{ [weakSelf close]; };
    _contentView.categoryBar.onSelectCategory = ^(NSInteger index) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s) return;
        s->_selectedCategory = index;
        s->_contentView.categoryBar.selectedCategory = index;
        [s _refreshEmojis];
    };
    _contentView.gridView.onPickEmoji = ^(NSString *emoji) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s || !emoji.length) return;
        [s->_recentEmojis removeObject:emoji];
        [s->_recentEmojis insertObject:emoji atIndex:0];
        while (s->_recentEmojis.count > kWAMaxRecentEmojis) [s->_recentEmojis removeLastObject];
        void (^cb)(NSString *) = s->_onSelect;
        [s close];
        if (cb) cb(emoji);
    };
    _contentView.stickerGridView.onPickSticker = ^(WAStickerItem *sticker) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s || !sticker) return;
        void (^cb)(WAStickerItem *) = s->_onSelectSticker;
        [s close];
        if (cb) cb(sticker);
    };
    _contentView.stickerGridView.onCreateStickerClick = ^{
        [weakSelf _presentCreateStickerPanel];
    };
    _contentView.stickerGridView.onToggleFavorite = ^(WAStickerItem *sticker) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s || !sticker) return;
        if (s->_onToggleFavorite) s->_onToggleFavorite(sticker);
    };
    _contentView.stickerGridView.onRemoveSticker = ^(WAStickerItem *sticker) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s || !sticker) return;
        if (s->_onRemoveStickers) s->_onRemoveStickers(@[ sticker ]);
    };
    _contentView.stickerGridView.onRequestDownload = ^(WAStickerItem *sticker) {
        WAEmojiPickerPopover *s = weakSelf;
        if (!s || !sticker) return;
        if (s->_onRequestDownload) s->_onRequestDownload(sticker);
    };
    _contentView.stickerGridView.onSelectionChanged = ^(NSUInteger count) {
        WAEmojiPickerPopover *s = weakSelf;
        if (s) s->_contentView.stickerBottomBar.selectedCount = count;
    };

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(_scrollBoundsChanged:)
                                               name:NSViewBoundsDidChangeNotification
                                             object:_contentView.scrollView.contentView];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(_appDidResignActive:)
                                               name:NSApplicationDidResignActiveNotification
                                             object:nil];

    _panel = WACreatePopoverPanel(NSMakeSize(kWAPickerWidth, kWAPickerHeight), YES, 16.0, _contentView);
    _panel.onEscape = ^{ [weakSelf close]; };
}

- (void)_appDidResignActive:(NSNotification *)note {
    (void)note;
    if (_shown) [self close];
}

- (void)_anchorWindowWillClose:(NSNotification *)note {
    (void)note;
    if (_shown) [self close];
}

- (void)_scrollBoundsChanged:(NSNotification *)note {
    (void)note;
    if (_shown && _contentView.activeMode == 1) {
        [_contentView.stickerGridView prefetchStickersForVisibleRect:_contentView.scrollView.documentVisibleRect];
    }
}

- (void)_presentCreateStickerPanel {
    if (!_onCreateSticker) return;
    void (^cb)(NSString *) = [_onCreateSticker copy];
    NSWindow *hostWin = _anchorWindow;
    [self close];

    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = NO;
    panel.prompt = @"Create & Send";
    panel.title = @"Create Sticker from Image";
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    panel.allowedFileTypes = @[ @"webp", @"png", @"jpg", @"jpeg", @"gif", @"heic", @"heif", @"tif", @"tiff", @"bmp" ];
#pragma clang diagnostic pop

    void (^done)(NSModalResponse) = ^(NSModalResponse res) {
        if (res == NSModalResponseOK && panel.URL.path.length) {
            cb(panel.URL.path);
        }
    };
    if (hostWin) [panel beginSheetModalForWindow:hostWin completionHandler:done];
    else [panel beginWithCompletionHandler:done];
}

- (NSArray<WAStickerItem *> *)_selectedStickerItems {
    NSSet<NSString *> *ids = _contentView.stickerGridView.selectedStickerIDs;
    if (!ids.count) return @[];
    NSMutableArray<WAStickerItem *> *picked = [NSMutableArray arrayWithCapacity:ids.count];
    for (WAStickerItem *st in _allStickers) {
        if ([ids containsObject:st.stickerID]) [picked addObject:st];
    }
    return picked;
}

- (void)_toggleFavoriteSelectedStickers {
    NSArray<WAStickerItem *> *picked = [self _selectedStickerItems];
    if (!picked.count || !_onToggleFavorite) return;
    for (WAStickerItem *st in picked) {
        _onToggleFavorite(st);
    }
    [_contentView.stickerGridView clearSelection];
    _contentView.editMode = NO;
    [self _refreshStickersResetScroll:NO];
}

- (void)_removeSelectedStickers {
    NSArray<WAStickerItem *> *picked = [self _selectedStickerItems];
    if (!picked.count || !_onRemoveStickers) return;
    _onRemoveStickers(picked);
    [_contentView.stickerGridView clearSelection];
    _contentView.editMode = NO;
    [self _refreshStickersResetScroll:NO];
}

- (void)_refreshStickersResetScroll:(BOOL)resetScroll {
    NSUInteger favCount = 0;
    NSUInteger animCount = 0;
    for (WAStickerItem *st in _allStickers) {
        if (st.favorite) favCount++;
        if (st.isAnimated) animCount++;
    }
    _contentView.stickerFilterBar.favoriteCount = favCount;
    _contentView.stickerFilterBar.animatedCount = animCount;
    if (_stickerFilter == WAStickerFilterAnimated && animCount == 0) {
        _stickerFilter = WAStickerFilterAll;
    }
    _contentView.stickerFilterBar.selectedFilter = _stickerFilter;
    _contentView.stickerBottomBar.activeFilter = _stickerFilter;

    NSString *trimmed = [_searchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    BOOL searching = (trimmed.length > 0);

    NSMutableArray<WAStickerItem *> *filtered = [NSMutableArray arrayWithCapacity:_allStickers.count];
    for (WAStickerItem *st in _allStickers) {
        if (_stickerFilter == WAStickerFilterFavorites && !st.favorite) continue;
        if (_stickerFilter == WAStickerFilterAnimated && !st.isAnimated) continue;
        if (searching) {
            BOOL matchFav = st.favorite && ([@"favorite" containsString:trimmed] || [@"favorita" containsString:trimmed] || [trimmed isEqualToString:@"⭐"] || [trimmed isEqualToString:@"★"]);
            BOOL matchAnim = st.isAnimated && ([@"animated" containsString:trimmed] || [@"animada" containsString:trimmed] || [@"gif" containsString:trimmed]);
            BOOL matchID = [st.stickerID.lowercaseString containsString:trimmed] ||
                           (st.localPath.lastPathComponent.lowercaseString && [st.localPath.lastPathComponent.lowercaseString containsString:trimmed]);
            if (!matchFav && !matchAnim && !matchID) continue;
        }
        [filtered addObject:st];
    }

    if (_stickerFilter == WAStickerFilterRecent) {
        [filtered sortUsingComparator:^NSComparisonResult(WAStickerItem *a, WAStickerItem *b) {
            if (a.lastUsedMs != b.lastUsedMs) return a.lastUsedMs > b.lastUsedMs ? NSOrderedAscending : NSOrderedDescending;
            return [a.stickerID compare:b.stickerID];
        }];
    }

    if (_stickerFilter == WAStickerFilterFavorites) {
        _contentView.stickerGridView.emptyMessage = @"No favorite stickers yet.\nHover any sticker and click the star, or right-click a sticker in chat.";
    } else if (searching) {
        _contentView.stickerGridView.emptyMessage = @"No matching stickers.\nTry \"favorites\" or \"animated\", or switch to Emoji.";
    } else {
        _contentView.stickerGridView.emptyMessage = @"No stickers yet.\nClick Create sticker or send/receive stickers in any chat.";
    }

    BOOL showCreate = (_onCreateSticker != nil) && !searching && !_contentView.editMode &&
                      (_stickerFilter == WAStickerFilterAll || _stickerFilter == WAStickerFilterRecent);
    _contentView.stickerGridView.showCreateTile = showCreate;
    _contentView.stickerGridView.showFavoriteDot = (_stickerFilter == WAStickerFilterAll || _stickerFilter == WAStickerFilterRecent);

    CGRect visRect = resetScroll ? CGRectMake(0.0, 0.0, kWAPickerWidth, 400.0) : _contentView.scrollView.documentVisibleRect;
    [_contentView.stickerGridView updateStickers:filtered visibleRect:visRect];

    if (resetScroll) {
        [_contentView.scrollView.contentView scrollToPoint:NSZeroPoint];
        [_contentView.scrollView reflectScrolledClipView:_contentView.scrollView.contentView];
    }
}

- (void)updateStickers:(NSArray<WAStickerItem *> *)stickers {
    _allStickers = [stickers ?: @[] copy];
    if (_shown && _contentView.activeMode == 1) {
        [self _refreshStickersResetScroll:NO];
    }
}

- (void)_refreshEmojis {
    NSString *trimmed = [_searchQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    BOOL searching = (trimmed.length > 0);
    _contentView.categoryBar.searching = searching;

    NSMutableArray<NSString *> *list = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    if (searching) {
        for (size_t i = 0; i < kWAEmojiCatalogCount; i++) {
            NSString *kw = [NSString stringWithUTF8String:kWAEmojiCatalog[i].keywords];
            NSString *em = [NSString stringWithUTF8String:kWAEmojiCatalog[i].emoji];
            if (([kw containsString:trimmed] || [em containsString:trimmed]) && ![seen containsObject:em]) {
                [seen addObject:em];
                [list addObject:em];
            }
        }
    } else if (_selectedCategory == 0) {
        [list addObjectsFromArray:_recentEmojis];
    } else {
        for (size_t i = 0; i < kWAEmojiCatalogCount; i++) {
            if (kWAEmojiCatalog[i].category != (uint8_t)_selectedCategory) continue;
            NSString *em = [NSString stringWithUTF8String:kWAEmojiCatalog[i].emoji];
            if (![seen containsObject:em]) { [seen addObject:em]; [list addObject:em]; }
        }
    }

    _contentView.gridView.emojis = list;
    [_contentView.scrollView.contentView scrollToPoint:NSZeroPoint];
    [_contentView.scrollView reflectScrolledClipView:_contentView.scrollView.contentView];
}

- (void)showRelativeToRect:(NSRect)rect ofView:(NSView *)view preferredEdge:(NSRectEdge)edge onSelect:(void (^)(NSString *emoji))onSelect {
    [self showRelativeToRect:rect
                      ofView:view
               preferredEdge:edge
                    stickers:nil
                 initialMode:0
               onSelectEmoji:onSelect
             onSelectSticker:nil
            onToggleFavorite:nil
           onRequestDownload:nil
             onCreateSticker:nil
            onRemoveStickers:nil];
}

- (void)showRelativeToRect:(NSRect)rect
                    ofView:(NSView *)view
             preferredEdge:(NSRectEdge)edge
                  stickers:(NSArray<WAStickerItem *> *)stickers
               initialMode:(NSInteger)initialMode
             onSelectEmoji:(void (^)(NSString *emoji))onSelectEmoji
           onSelectSticker:(void (^)(WAStickerItem *sticker))onSelectSticker
          onToggleFavorite:(void (^)(WAStickerItem *sticker))onToggleFavorite
         onRequestDownload:(void (^)(WAStickerItem *sticker))onRequestDownload {
    [self showRelativeToRect:rect
                      ofView:view
               preferredEdge:edge
                    stickers:stickers
                 initialMode:initialMode
               onSelectEmoji:onSelectEmoji
             onSelectSticker:onSelectSticker
            onToggleFavorite:onToggleFavorite
           onRequestDownload:onRequestDownload
             onCreateSticker:nil
            onRemoveStickers:nil];
}

- (void)showRelativeToRect:(NSRect)rect
                    ofView:(NSView *)view
             preferredEdge:(NSRectEdge)edge
                  stickers:(NSArray<WAStickerItem *> *)stickers
               initialMode:(NSInteger)initialMode
             onSelectEmoji:(void (^)(NSString *emoji))onSelectEmoji
           onSelectSticker:(void (^)(WAStickerItem *sticker))onSelectSticker
          onToggleFavorite:(void (^)(WAStickerItem *sticker))onToggleFavorite
         onRequestDownload:(void (^)(WAStickerItem *sticker))onRequestDownload
           onCreateSticker:(void (^)(NSString *filePath))onCreateSticker
          onRemoveStickers:(void (^)(NSArray<WAStickerItem *> *stickers))onRemoveStickers {
    if (!view || !view.window) return;
    [self _ensurePopover];
    if (_shown) [self close];
    _anchorWindow = view.window;
    _onSelect = [onSelectEmoji copy];
    _onSelectSticker = [onSelectSticker copy];
    _onToggleFavorite = [onToggleFavorite copy];
    _onRequestDownload = [onRequestDownload copy];
    _onCreateSticker = [onCreateSticker copy];
    _onRemoveStickers = [onRemoveStickers copy];
    _allStickers = [stickers ?: @[] copy];
    _searchQuery = @"";
    _contentView.searchField.text = @"";
    _contentView.categoryBar.selectedCategory = _selectedCategory;
    _contentView.editMode = NO;

    BOOL allowStickers = (_onSelectSticker != nil);
    CGFloat popH = allowStickers ? kWAPickerHeight : kWAEmojiOnlyHeight;
    NSSize popSize = NSMakeSize(kWAPickerWidth, popH);
    _panel.appearance = view.window.effectiveAppearance;
    _contentView.frame = NSMakeRect(0.0, 0.0, popSize.width, popSize.height);
    _contentView.showStickersModeSwitch = allowStickers;

    NSInteger resolvedMode = 0;
    if (allowStickers) {
        resolvedMode = (initialMode < 0) ? _lastSelectedMode : initialMode;
        _lastSelectedMode = resolvedMode;
    }
    _stickerFilter = WAStickerFilterAll;
    _contentView.activeMode = resolvedMode;
    if (_contentView.activeMode == 1) [self _refreshStickersResetScroll:YES];
    else [self _refreshEmojis];

    NSRect panelFrame = WAPositionPopoverFrame(rect, view, edge, popSize, allowStickers);
    [_panel setFrame:panelFrame display:YES];
    [view.window addChildWindow:_panel ordered:NSWindowAbove];
    [_panel orderFront:nil];
    _shown = YES;

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(_anchorWindowWillClose:)
                                               name:NSWindowWillCloseNotification
                                             object:view.window];
    __weak typeof(self) weakSelf = self;
    _outsideClickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:
                            (NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown)
                                                                 handler:^NSEvent * _Nullable(NSEvent *ev) {
        WAEmojiPickerPopover *s = weakSelf;
        if (s && s->_shown && ev.window != s->_panel) {
            [s close];
        }
        return ev;
    }];
}

- (void)close {
    if (_outsideClickMonitor) {
        [NSEvent removeMonitor:_outsideClickMonitor];
        _outsideClickMonitor = nil;
    }
    NSWindow *anchor = _anchorWindow;
    if (anchor) {
        [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowWillCloseNotification object:anchor];
        if (_panel) [anchor removeChildWindow:_panel];
    }
    _shown = NO;
    _anchorWindow = nil;
    _onSelect = nil;
    _onSelectSticker = nil;
    _onToggleFavorite = nil;
    _onRequestDownload = nil;
    _onCreateSticker = nil;
    _onRemoveStickers = nil;
    if (_panel) [_panel orderOut:nil];
    _searchQuery = @"";
    _contentView.editMode = NO;
    [_contentView.searchField clearAndResign:YES];
    [_contentView.gridView mcClearBackingStore];
    [_contentView.stickerGridView releaseImages];
    [_contentView.categoryBar mcClearBackingStore];
    [_contentView.stickerFilterBar mcClearBackingStore];
}

@end

#pragma mark - WAQuickReactionBarView & WAQuickReactionPopover

static const CGFloat kWAQuickBarPadX = 8.0;
static const CGFloat kWAQuickBarCell = 36.0;
static const CGFloat kWAQuickBarHeight = 44.0;
static const NSUInteger kWAQuickReactionCount = 6;

@interface WAQuickReactionBarView : MCDrawnView
@property (nonatomic, copy, nullable) void (^onPickEmoji)(NSString *emoji);
@property (nonatomic, copy, nullable) void (^onPressMore)(void);
@end

@implementation WAQuickReactionBarView {
    NSInteger _hoveredSlot;
    NSTrackingArea *_trackingArea;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _hoveredSlot = -1;
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self setNeedsDisplay:YES]; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                   owner:self userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (NSInteger)_slotAtPoint:(NSPoint)pt {
    if (!NSPointInRect(pt, self.bounds) || pt.x < kWAQuickBarPadX) return -1;
    NSInteger idx = (NSInteger)floor((pt.x - kWAQuickBarPadX) / kWAQuickBarCell);
    return (idx >= 0 && idx <= (NSInteger)kWAQuickReactionCount) ? idx : -1;
}

- (void)mouseMoved:(NSEvent *)ev {
    NSInteger idx = [self _slotAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx != _hoveredSlot) { _hoveredSlot = idx; [self setNeedsDisplay:YES]; }
}
- (void)mouseExited:(NSEvent *)ev { if (_hoveredSlot != -1) { _hoveredSlot = -1; [self setNeedsDisplay:YES]; } }

- (void)mouseDown:(NSEvent *)ev {
    NSInteger idx = [self _slotAtPoint:[self convertPoint:ev.locationInWindow fromView:nil]];
    if (idx >= 0 && idx < (NSInteger)kWAQuickReactionCount) {
        if (_onPickEmoji) _onPickEmoji([NSString stringWithUTF8String:kWADefaultQuickEmojis[(NSUInteger)idx]]);
    } else if (idx == (NSInteger)kWAQuickReactionCount) {
        if (_onPressMore) _onPressMore();
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    if (!ctx) return;
    const BOOL isDark = MCAppearanceIsDark(self.effectiveAppearance);
    const WAColorPalette *pal = WAThemePaletteForDark(isDark);
    CGRect b = self.bounds;
    CGFloat radius = floor(b.size.height * 0.5);
    CGColorRef bgCG = WAColorCreateCG(isDark ? WAColorHex(0x242626, 0.985) : WAColorHex(0xFFFFFF, 0.99));
    CGColorRef borderCG = WAColorCreateCG(isDark ? WAColorHex(0xFFFFFF, 0.14) : WAColorHex(0x000000, 0.10));
    MCFillRoundedRect(ctx, b, radius, bgCG);
    MCStrokeRoundedRect(ctx, CGRectInset(b, 0.5, 0.5), radius - 0.5, 1.0, borderCG);
    CGColorRelease(bgCG);
    CGColorRelease(borderCG);

    CGColorRef textCG = WAColorCreateCG(pal->textPrimary);
    CGColorRef secCG = WAColorCreateCG(pal->textSecondary);
    CGColorRef hoverCG = WAColorCreateCG(pal->bgHoverAction);
    NSDictionary *attrs = @{
        (__bridge NSString *)kCTFontAttributeName: (__bridge id)WAEmojiSharedFont(),
        (__bridge NSString *)kCTForegroundColorAttributeName: (__bridge id)textCG,
    };

    CGFloat cellY = floor((self.bounds.size.height - kWAQuickBarCell) * 0.5);
    for (NSUInteger i = 0; i <= kWAQuickReactionCount; i++) {
        CGRect cell = CGRectMake(kWAQuickBarPadX + (CGFloat)i * kWAQuickBarCell, cellY, kWAQuickBarCell, kWAQuickBarCell);
        if ((NSInteger)i == _hoveredSlot) {
            MCFillRoundedRect(ctx, CGRectInset(cell, 2.0, 2.0), (kWAQuickBarCell - 4.0) * 0.5, hoverCG);
        }
        if (i < kWAQuickReactionCount) {
            NSString *em = [NSString stringWithUTF8String:kWADefaultQuickEmojis[i]];
            NSAttributedString *as = [[NSAttributedString alloc] initWithString:em attributes:attrs];
            CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
            if (line) {
                CGFloat asc = 0.0, desc = 0.0, lead = 0.0;
                double lw = CTLineGetTypographicBounds(line, &asc, &desc, &lead);
                CGContextSaveGState(ctx);
                CGContextSetTextMatrix(ctx, CGAffineTransformMakeScale(1.0, -1.0));
                CGContextSetTextPosition(ctx, cell.origin.x + floor((cell.size.width - (CGFloat)lw) * 0.5),
                                         cell.origin.y + floor((cell.size.height + asc - desc) * 0.5));
                CTLineDraw(line, ctx);
                CGContextRestoreGState(ctx);
                CFRelease(line);
            }
        } else {
            CGRect plusCircle = CGRectInset(cell, 5.0, 5.0);
            CGColorRef plusBg = WAColorCreateCG(pal->bgReplySurface);
            MCFillRoundedRect(ctx, plusCircle, plusCircle.size.height * 0.5, plusBg);
            CGColorRelease(plusBg);
            WADrawIcon(ctx, WAIconPlus, CGRectInset(plusCircle, 5.0, 5.0),
                       (_hoveredSlot == (NSInteger)i) ? textCG : secCG);
        }
    }
    CGColorRelease(hoverCG);
    CGColorRelease(secCG);
    CGColorRelease(textCG);
}

@end

@implementation WAQuickReactionPopover {
    WAPopoverPanel *_panel;
    WAQuickReactionBarView *_barView;
    BOOL _shown;
    id _outsideClickMonitor;
    __weak NSWindow *_anchorWindow;
    void (^_onSelect)(NSString *emoji);
    void (^_onMore)(void);
}

+ (instancetype)sharedQuickBar {
    static WAQuickReactionPopover *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [[WAQuickReactionPopover alloc] init]; });
    return shared;
}

- (void)dealloc {
    if (_outsideClickMonitor) {
        [NSEvent removeMonitor:_outsideClickMonitor];
        _outsideClickMonitor = nil;
    }
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (BOOL)isShown { return _shown && _panel != nil; }

- (void)_ensurePopover {
    if (_panel) return;
    CGFloat barW = kWAQuickBarPadX * 2.0 + kWAQuickBarCell * (CGFloat)(kWAQuickReactionCount + 1);
    _barView = [[WAQuickReactionBarView alloc] initWithFrame:NSMakeRect(0.0, 0.0, barW, kWAQuickBarHeight)];
    __weak typeof(self) weakSelf = self;
    _barView.onPickEmoji = ^(NSString *emoji) {
        WAQuickReactionPopover *s = weakSelf;
        if (!s || !emoji.length) return;
        void (^cb)(NSString *) = s->_onSelect;
        [s close];
        if (cb) cb(emoji);
    };
    _barView.onPressMore = ^{
        WAQuickReactionPopover *s = weakSelf;
        if (!s) return;
        void (^more)(void) = s->_onMore;
        [s close];
        if (more) more();
    };
    _panel = WACreatePopoverPanel(NSMakeSize(barW, kWAQuickBarHeight), NO, floor(kWAQuickBarHeight * 0.5), _barView);
    _panel.onEscape = ^{ [weakSelf close]; };
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(_appDidResignActive:)
                                               name:NSApplicationDidResignActiveNotification
                                             object:nil];
}

- (void)_appDidResignActive:(NSNotification *)note {
    (void)note;
    if (_shown) [self close];
}

- (void)showRelativeToRect:(NSRect)rect ofView:(NSView *)view preferredEdge:(NSRectEdge)edge
                  onSelect:(void (^)(NSString *emoji))onSelect onMore:(void (^)(void))onMore {
    if (!view || !view.window) return;
    [self _ensurePopover];
    if (_shown) [self close];
    _anchorWindow = view.window;
    _onSelect = [onSelect copy];
    _onMore = [onMore copy];
    CGFloat barW = kWAQuickBarPadX * 2.0 + kWAQuickBarCell * (CGFloat)(kWAQuickReactionCount + 1);
    _panel.appearance = view.window.effectiveAppearance;
    NSRect panelFrame = WAPositionPopoverFrame(rect, view, edge, NSMakeSize(barW, kWAQuickBarHeight), NO);
    [_panel setFrame:panelFrame display:YES];
    [view.window addChildWindow:_panel ordered:NSWindowAbove];
    [_panel orderFront:nil];
    _shown = YES;
    __weak typeof(self) weakSelf = self;
    _outsideClickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:
                            (NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown)
                                                                 handler:^NSEvent * _Nullable(NSEvent *ev) {
        WAQuickReactionPopover *s = weakSelf;
        if (s && s->_shown && ev.window != s->_panel) {
            [s close];
        }
        return ev;
    }];
}

- (void)close {
    if (_outsideClickMonitor) {
        [NSEvent removeMonitor:_outsideClickMonitor];
        _outsideClickMonitor = nil;
    }
    NSWindow *anchor = _anchorWindow;
    if (anchor && _panel) [anchor removeChildWindow:_panel];
    _shown = NO;
    _anchorWindow = nil;
    _onSelect = nil;
    _onMore = nil;
    if (_panel) [_panel orderOut:nil];
    [_barView mcClearBackingStore];
}

@end
