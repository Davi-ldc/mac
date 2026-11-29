// Pure CoreGraphics vector icons (zero CoreSVG/SF Symbols), delivery ticks, and circular avatars.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#import "data/model.h"
#import "ui/theme.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WAIconName) {
    WAIconSearch = 0,
    WAIconCompose,
    WAIconSend,
    WAIconAttach,
    WAIconPlay,
    WAIconPause,
    WAIconCheck,
    WAIconDoubleCheck,
    WAIconClock,
    WAIconPin,
    WAIconMute,
    WAIconArchive,
    WAIconGroup,
    WAIconMore,
    WAIconClose,
    WAIconBack,
    WAIconForward,
    WAIconReply,
    WAIconSmile,
    WAIconTrash,
    WAIconDocument,
    WAIconPhoto,
    WAIconVideo,
    WAIconLock,
    WAIconQR,
    WAIconAlert,
    WAIconSidebar,
    WAIconDownArrow,
    WAIconGear,
    WAIconLogout,
    WAIconPlus,
    WAIconCheckCircle,
    WAIconPhone,
    WAIconChat,
    WAIconStatus,
    WAIconCommunities,
    WAIconStar,
    WAIconStarFilled,
    WAIconMic,
    WAIconStop,
    WAIconEdit,
    WAIconChevronDown,
    WAIconInfo,
    WAIconSticker,
    WAIconCopy,
    WAIconNewChat,
    WAIconDownload,
    WAIconEye,
    WAIconEyeSlash,
    WAIconPerson,
    WAIconLocation,
    WAIconPoll,
    WAIconFilter,
    WAIconLink,
};

/// Draws a crisp 24x24 vector CoreGraphics icon scaled into `rect` (handles both flipped and non-flipped contexts).
void WADrawIcon(CGContextRef ctx, WAIconName icon, CGRect rect, CGColorRef color);

/// Draws WhatsApp message delivery status indicator (clock / single check / double check / blue read ticks / alert).
void WADrawDeliveryTicks(CGContextRef ctx, WAMessageStatus status, CGRect rect, const WAColorPalette *palette);

/// Draws a circular contact/group avatar (clipped photo when `image != NULL`, deterministic initials/group silhouette otherwise).
void WADrawAvatar(CGContextRef ctx,
                  CGImageRef _Nullable image,
                  NSString * _Nullable name,
                  NSString * _Nullable jid,
                  BOOL isGroup,
                  CGRect rect);

NS_ASSUME_NONNULL_END
