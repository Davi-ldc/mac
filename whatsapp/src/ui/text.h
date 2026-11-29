// Pure CoreText message layout engine with bounded height cache for 120Hz timeline scrolling.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

#import "data/model.h"
#import "ui/theme.h"

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    CGFloat totalHeight;
    CGRect dateHeaderRect;
    CGRect bubbleRect;
    CGRect avatarRect;
    CGRect senderRect;
    CGRect forwardedRect;
    CGRect replyRect;
    CGRect linkPreviewRect;
    CGRect mediaRect;
    CGRect textRect;
    CGRect metaRect;
    CGRect reactionsRect;
    BOOL showDateHeader;
    BOOL showSenderName;
    BOOL showForwarded;
    BOOL showAvatar;
    BOOL isFirstInGroup;
    BOOL isLastInGroup;
    BOOL hasReply;
    BOOL hasLinkPreview;
    BOOL hasMedia;
    BOOL metaOverMedia;
    BOOL hasReactions;
} WABubbleLayout;

/// Replaces CR/LF line breaks with single spaces for single-line preview/title rendering.
NSString *WASanitizeSingleLine(NSString * _Nullable text);

@interface WADetectedLink : NSObject
@property (nonatomic, readonly) NSRange range;
@property (nonatomic, readonly, copy) NSString *urlString;
- (instancetype)initWithRange:(NSRange)range urlString:(NSString *)urlString;
@end

/// Extracts `http://`, `https://`, and `www.` link ranges from message text without DataDetectors overhead.
NSArray<WADetectedLink *> *WADetectLinksInText(NSString * _Nullable text);

@interface WATextMeasureEngine : NSObject
@property (nonatomic, readonly) NSUInteger cacheEntryCount;

+ (instancetype)sharedEngine;

/// Computes exact bubble geometry and total row height (cached by message content + width).
- (WABubbleLayout)measureMessage:(WAMessage *)message
                     maxRowWidth:(CGFloat)rowWidth
                  showDateHeader:(BOOL)showDate
                  showSenderName:(BOOL)showSender;

/// Computes bubble geometry with consecutive-sender grouping and incoming group avatar indentation.
- (WABubbleLayout)measureMessage:(WAMessage *)message
                     maxRowWidth:(CGFloat)rowWidth
                  showDateHeader:(BOOL)showDate
                  showSenderName:(BOOL)showSender
                  isFirstInGroup:(BOOL)isFirstInGroup
                   isLastInGroup:(BOOL)isLastInGroup
                     isGroupChat:(BOOL)isGroupChat;

/// Draws wrapped multi-line message text inside `rect` in a flipped CoreGraphics context using CoreText.
- (void)drawWrappedText:(NSString *)text
              inContext:(CGContextRef)ctx
                   rect:(CGRect)rect
                  style:(WATextStyle)style
                  color:(CGColorRef)color;

/// Draws wrapped multi-line message text with optional italic font trait.
- (void)drawWrappedText:(NSString *)text
              inContext:(CGContextRef)ctx
                   rect:(CGRect)rect
                  style:(WATextStyle)style
                 italic:(BOOL)italic
                  color:(CGColorRef)color;

/// Draws wrapped multi-line text with optional italic font trait and explicit paragraph alignment.
- (void)drawWrappedText:(NSString *)text
              inContext:(CGContextRef)ctx
                   rect:(CGRect)rect
                  style:(WATextStyle)style
                 italic:(BOOL)italic
              alignment:(NSTextAlignment)alignment
                  color:(CGColorRef)color;

/// Draws wrapped multi-line text highlighting detected URLs in `linkColor` with subtle underline.
- (void)drawWrappedText:(NSString *)text
              inContext:(CGContextRef)ctx
                   rect:(CGRect)rect
                  style:(WATextStyle)style
                 italic:(BOOL)italic
              alignment:(NSTextAlignment)alignment
                  color:(CGColorRef)color
              linkColor:(CGColorRef _Nullable)linkColor;

/// Hit-tests a flipped-coordinate click point inside `rect` against detected URLs in `text`.
- (nullable NSURL *)linkURLAtPoint:(CGPoint)point
                            inText:(NSString *)text
                              rect:(CGRect)rect
                             style:(WATextStyle)style;

/// Draws truncated single-line text inside `rect` in a flipped CoreGraphics context using CoreText.
- (void)drawSingleLineText:(NSString *)text
                 inContext:(CGContextRef)ctx
                      rect:(CGRect)rect
                     style:(WATextStyle)style
                     color:(CGColorRef)color
                 alignment:(NSTextAlignment)alignment;

/// Measures single-line advance width using cached CTFontRef (zero NSFont/NSAttributedString churn).
- (CGFloat)measureSingleLineWidth:(NSString *)text style:(WATextStyle)style;

/// Clears cached bubble measurements (called on window close or dynamic resize threshold).
- (void)invalidateCache;
@end

NS_ASSUME_NONNULL_END
