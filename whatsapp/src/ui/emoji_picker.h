// Lightweight CoreText emoji & official-parity WhatsApp sticker Expression Tray popover.
#import <AppKit/AppKit.h>

#import "data/model.h"

NS_ASSUME_NONNULL_BEGIN

@interface WAEmojiPickerPopover : NSObject
@property (nonatomic, readonly, getter=isShown) BOOL shown;
@property (nonatomic, readonly) NSInteger activeMode; // 0 = Emoji, 1 = Stickers
@property (nonatomic, readonly, getter=isEditMode) BOOL editMode;

+ (instancetype)sharedPicker;

/// Emoji-only reaction picker (hides Stickers mode switch and forces Emoji mode).
- (void)showRelativeToRect:(NSRect)rect
                    ofView:(NSView *)view
             preferredEdge:(NSRectEdge)edge
                  onSelect:(void (^)(NSString *emoji))onSelect;

/// Full Expression Tray (Emoji + Stickers). Pass `initialMode: -1` to remember the last used tab.
- (void)showRelativeToRect:(NSRect)rect
                    ofView:(NSView *)view
             preferredEdge:(NSRectEdge)edge
                  stickers:(nullable NSArray<WAStickerItem *> *)stickers
               initialMode:(NSInteger)initialMode
             onSelectEmoji:(void (^)(NSString *emoji))onSelectEmoji
           onSelectSticker:(nullable void (^)(WAStickerItem *sticker))onSelectSticker
          onToggleFavorite:(nullable void (^)(WAStickerItem *sticker))onToggleFavorite
         onRequestDownload:(nullable void (^)(WAStickerItem *sticker))onRequestDownload;

- (void)showRelativeToRect:(NSRect)rect
                    ofView:(NSView *)view
             preferredEdge:(NSRectEdge)edge
                  stickers:(nullable NSArray<WAStickerItem *> *)stickers
               initialMode:(NSInteger)initialMode
             onSelectEmoji:(void (^)(NSString *emoji))onSelectEmoji
           onSelectSticker:(nullable void (^)(WAStickerItem *sticker))onSelectSticker
          onToggleFavorite:(nullable void (^)(WAStickerItem *sticker))onToggleFavorite
         onRequestDownload:(nullable void (^)(WAStickerItem *sticker))onRequestDownload
           onCreateSticker:(nullable void (^)(NSString *filePath))onCreateSticker
          onRemoveStickers:(nullable void (^)(NSArray<WAStickerItem *> *stickers))onRemoveStickers;

- (void)updateStickers:(NSArray<WAStickerItem *> *)stickers;
- (void)close;
@end

/// Compact 6-emoji quick-reaction bar (`👍 ❤️ 😂 😮 😢 🙏` + `+`) that expands into WAEmojiPickerPopover.
@interface WAQuickReactionPopover : NSObject
@property (nonatomic, readonly, getter=isShown) BOOL shown;

+ (instancetype)sharedQuickBar;

- (void)showRelativeToRect:(NSRect)rect
                    ofView:(NSView *)view
             preferredEdge:(NSRectEdge)edge
                  onSelect:(void (^)(NSString *emoji))onSelect
                    onMore:(void (^)(void))onMore;
- (void)close;
@end

NS_ASSUME_NONNULL_END
