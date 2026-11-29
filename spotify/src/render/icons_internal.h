// Internal vector icon rendering entry point shared between render/icons.m and render/icons_paths.m.
#import "render/icons.h"

NS_ASSUME_NONNULL_BEGIN

void SPDrawVectorSymbolInContext(CGContextRef ctx,
                                 NSString *sym,
                                 CGRect rect,
                                 CGFloat pointSize,
                                 NSFontWeight weight,
                                 NSColor *_Nullable color);

NS_ASSUME_NONNULL_END
