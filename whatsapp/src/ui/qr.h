// Pure C/CoreGraphics ISO/IEC 18004 QR Code encoder & renderer (zero CoreImage/Metal/AppKit overhead).
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WAQRMatrix : NSObject
/// Width and height of the QR symbol in modules (21..89, Versions 1..18), excluding quiet zone.
@property (nonatomic, readonly) NSInteger size;

/// Encodes a UTF-8 string (Versions 1..18, up to 718 bytes, including 150–250 byte WhatsApp multi-device pairing payloads) at ECC level L.
+ (nullable instancetype)encodeString:(NSString *)text;

/// Returns YES if the module at (x, y) is dark (0 <= x, y < size).
- (BOOL)moduleAtX:(NSInteger)x y:(NSInteger)y;
@end

/// Renders `matrix` cleanly with a 4-module quiet zone into `rect` using backing device-pixel-aligned CoreGraphics rects.
void WADrawQRMatrix(CGContextRef ctx,
                    WAQRMatrix *matrix,
                    CGRect rect,
                    CGColorRef darkColor,
                    CGColorRef lightColor);

NS_ASSUME_NONNULL_END
