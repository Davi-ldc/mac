// Pure CoreGraphics vector icons (zero CoreSVG/SF Symbols), delivery ticks, and circular avatars.
#import "ui/icons.h"

#import <CoreText/CoreText.h>
#import "mc_view.h"

#include <math.h>
#include <os/lock.h>

#pragma mark - 24x24 Pure CoreGraphics Vector Icons

void WADrawIcon(CGContextRef ctx, WAIconName icon, CGRect rect, CGColorRef color) {
    if (!ctx || !color || rect.size.width <= 0.0 || rect.size.height <= 0.0) {
        return;
    }

    BOOL flipped = MCContextIsFlipped(ctx);
    CGFloat side = MIN(rect.size.width, rect.size.height);
    CGFloat ox = rect.origin.x + (rect.size.width - side) * 0.5;
    CGFloat oy = rect.origin.y + (rect.size.height - side) * 0.5;
    CGFloat scale = side / 24.0;

    CGContextSaveGState(ctx);
    if (flipped) {
        CGContextTranslateCTM(ctx, ox, oy);
        CGContextScaleCTM(ctx, scale, scale);
    } else {
        CGContextTranslateCTM(ctx, ox, oy + side);
        CGContextScaleCTM(ctx, scale, -scale);
    }

    CGContextSetFillColorWithColor(ctx, color);
    CGContextSetStrokeColorWithColor(ctx, color);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGContextSetLineWidth(ctx, 1.85);

    switch (icon) {
        case WAIconSearch: {
            CGContextSetLineWidth(ctx, 2.0);
            CGContextAddEllipseInRect(ctx, CGRectMake(4.3, 4.3, 12.2, 12.2));
            CGContextMoveToPoint(ctx, 14.9, 14.9);
            CGContextAddLineToPoint(ctx, 20.0, 20.0);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconCompose: {
            CGContextSetLineWidth(ctx, 1.8);
            CGContextMoveToPoint(ctx, 12.5, 4.5);
            CGContextAddLineToPoint(ctx, 6.2, 4.5);
            CGContextAddArcToPoint(ctx, 4.2, 4.5, 4.2, 6.5, 2.0);
            CGContextAddLineToPoint(ctx, 4.2, 17.8);
            CGContextAddArcToPoint(ctx, 4.2, 19.8, 6.2, 19.8, 2.0);
            CGContextAddLineToPoint(ctx, 17.5, 19.8);
            CGContextAddArcToPoint(ctx, 19.5, 19.8, 19.5, 17.8, 2.0);
            CGContextAddLineToPoint(ctx, 19.5, 11.5);
            CGContextMoveToPoint(ctx, 17.6, 3.8);
            CGContextAddLineToPoint(ctx, 20.2, 6.4);
            CGContextAddLineToPoint(ctx, 11.8, 14.8);
            CGContextAddLineToPoint(ctx, 8.6, 15.4);
            CGContextAddLineToPoint(ctx, 9.2, 12.2);
            CGContextClosePath(ctx);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconSend: {
            CGContextMoveToPoint(ctx, 3.2, 4.2);
            CGContextAddLineToPoint(ctx, 21.4, 12.0);
            CGContextAddLineToPoint(ctx, 3.2, 19.8);
            CGContextAddLineToPoint(ctx, 5.8, 13.2);
            CGContextAddLineToPoint(ctx, 14.0, 12.0);
            CGContextAddLineToPoint(ctx, 5.8, 10.8);
            CGContextClosePath(ctx);
            CGContextEOFillPath(ctx);
            break;
        }
        case WAIconAttach: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextMoveToPoint(ctx, 15.6, 7.4);
            CGContextAddLineToPoint(ctx, 8.8, 14.2);
            CGContextAddCurveToPoint(ctx, 7.7, 15.3, 7.7, 17.1, 8.8, 18.2);
            CGContextAddCurveToPoint(ctx, 9.9, 19.3, 11.7, 19.3, 12.8, 18.2);
            CGContextAddLineToPoint(ctx, 19.6, 11.4);
            CGContextAddCurveToPoint(ctx, 21.5, 9.5, 21.5, 6.4, 19.6, 4.5);
            CGContextAddCurveToPoint(ctx, 17.7, 2.6, 14.6, 2.6, 12.7, 4.5);
            CGContextAddLineToPoint(ctx, 5.4, 11.8);
            CGContextAddCurveToPoint(ctx, 2.8, 14.4, 2.8, 18.6, 5.4, 21.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconPlay: {
            CGContextMoveToPoint(ctx, 7.0, 5.0);
            CGContextAddLineToPoint(ctx, 19.5, 12.0);
            CGContextAddLineToPoint(ctx, 7.0, 19.0);
            CGContextClosePath(ctx);
            CGContextFillPath(ctx);
            break;
        }
        case WAIconPause: {
            MCAddRoundedRectPath(ctx, CGRectMake(6.2, 5.0, 4.0, 14.0), 1.3);
            MCAddRoundedRectPath(ctx, CGRectMake(13.8, 5.0, 4.0, 14.0), 1.3);
            CGContextFillPath(ctx);
            break;
        }
        case WAIconCheck: {
            CGContextSetLineWidth(ctx, 2.15);
            CGContextMoveToPoint(ctx, 4.6, 12.4);
            CGContextAddLineToPoint(ctx, 9.6, 17.4);
            CGContextAddLineToPoint(ctx, 19.6, 6.8);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconDoubleCheck: {
            CGContextSetLineWidth(ctx, 2.0);
            CGContextMoveToPoint(ctx, 2.2, 12.6);
            CGContextAddLineToPoint(ctx, 6.8, 17.2);
            CGContextAddLineToPoint(ctx, 15.2, 7.0);
            CGContextMoveToPoint(ctx, 10.2, 15.7);
            CGContextAddLineToPoint(ctx, 11.7, 17.2);
            CGContextAddLineToPoint(ctx, 21.2, 7.0);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconClock: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextAddEllipseInRect(ctx, CGRectMake(3.4, 3.4, 17.2, 17.2));
            CGContextMoveToPoint(ctx, 12.0, 7.4);
            CGContextAddLineToPoint(ctx, 12.0, 12.2);
            CGContextAddLineToPoint(ctx, 15.6, 14.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconPin: {
            CGContextSetLineWidth(ctx, 1.8);
            CGContextMoveToPoint(ctx, 14.0, 4.2);
            CGContextAddLineToPoint(ctx, 19.8, 10.0);
            CGContextMoveToPoint(ctx, 15.2, 5.4);
            CGContextAddLineToPoint(ctx, 11.2, 9.4);
            CGContextAddLineToPoint(ctx, 7.4, 10.6);
            CGContextAddLineToPoint(ctx, 13.4, 16.6);
            CGContextAddLineToPoint(ctx, 14.6, 12.8);
            CGContextAddLineToPoint(ctx, 18.6, 8.8);
            CGContextMoveToPoint(ctx, 10.4, 13.6);
            CGContextAddLineToPoint(ctx, 4.4, 19.6);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconMute: {
            CGContextSetLineWidth(ctx, 1.8);
            CGContextMoveToPoint(ctx, 3.8, 9.5);
            CGContextAddLineToPoint(ctx, 7.8, 9.5);
            CGContextAddLineToPoint(ctx, 12.6, 5.5);
            CGContextAddLineToPoint(ctx, 12.6, 18.5);
            CGContextAddLineToPoint(ctx, 7.8, 14.5);
            CGContextAddLineToPoint(ctx, 3.8, 14.5);
            CGContextClosePath(ctx);
            CGContextMoveToPoint(ctx, 16.2, 9.4);
            CGContextAddLineToPoint(ctx, 20.6, 14.6);
            CGContextMoveToPoint(ctx, 20.6, 9.4);
            CGContextAddLineToPoint(ctx, 16.2, 14.6);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconArchive: {
            CGContextSetLineWidth(ctx, 1.75);
            MCAddRoundedRectPath(ctx, CGRectMake(3.4, 4.4, 17.2, 4.2), 1.2);
            CGContextMoveToPoint(ctx, 4.8, 8.6);
            CGContextAddLineToPoint(ctx, 4.8, 18.0);
            CGContextAddArcToPoint(ctx, 4.8, 19.6, 6.4, 19.6, 1.6);
            CGContextAddLineToPoint(ctx, 17.6, 19.6);
            CGContextAddArcToPoint(ctx, 19.2, 19.6, 19.2, 18.0, 1.6);
            CGContextAddLineToPoint(ctx, 19.2, 8.6);
            CGContextMoveToPoint(ctx, 9.6, 12.6);
            CGContextAddLineToPoint(ctx, 14.4, 12.6);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconGroup: {
            CGContextAddEllipseInRect(ctx, CGRectMake(6.3, 5.2, 6.2, 6.2));
            CGContextMoveToPoint(ctx, 3.2, 19.2);
            CGContextAddCurveToPoint(ctx, 3.2, 15.1, 6.0, 13.4, 9.4, 13.4);
            CGContextAddCurveToPoint(ctx, 12.8, 13.4, 15.6, 15.1, 15.6, 19.2);
            CGContextClosePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(13.6, 6.6, 4.8, 4.8));
            CGContextMoveToPoint(ctx, 15.6, 13.6);
            CGContextAddCurveToPoint(ctx, 18.5, 13.6, 20.8, 15.2, 20.8, 19.2);
            CGContextAddLineToPoint(ctx, 17.0, 19.2);
            CGContextAddCurveToPoint(ctx, 16.9, 16.8, 16.4, 15.0, 15.6, 13.6);
            CGContextClosePath(ctx);
            CGContextEOFillPath(ctx);
            break;
        }
        case WAIconMore: {
            CGContextAddEllipseInRect(ctx, CGRectMake(3.8, 10.3, 3.4, 3.4));
            CGContextAddEllipseInRect(ctx, CGRectMake(10.3, 10.3, 3.4, 3.4));
            CGContextAddEllipseInRect(ctx, CGRectMake(16.8, 10.3, 3.4, 3.4));
            CGContextFillPath(ctx);
            break;
        }
        case WAIconClose: {
            CGContextSetLineWidth(ctx, 2.05);
            CGContextMoveToPoint(ctx, 6.0, 6.0);
            CGContextAddLineToPoint(ctx, 18.0, 18.0);
            CGContextMoveToPoint(ctx, 18.0, 6.0);
            CGContextAddLineToPoint(ctx, 6.0, 18.0);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconBack: {
            CGContextSetLineWidth(ctx, 2.15);
            CGContextMoveToPoint(ctx, 15.0, 5.4);
            CGContextAddLineToPoint(ctx, 8.4, 12.0);
            CGContextAddLineToPoint(ctx, 15.0, 18.6);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconForward: {
            CGContextSetLineWidth(ctx, 1.9);
            CGContextMoveToPoint(ctx, 14.4, 5.6);
            CGContextAddLineToPoint(ctx, 19.6, 10.4);
            CGContextAddLineToPoint(ctx, 14.4, 15.2);
            CGContextMoveToPoint(ctx, 19.2, 10.4);
            CGContextAddLineToPoint(ctx, 11.0, 10.4);
            CGContextAddCurveToPoint(ctx, 6.6, 10.4, 4.6, 13.4, 4.6, 18.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconReply: {
            CGContextSetLineWidth(ctx, 1.9);
            CGContextMoveToPoint(ctx, 9.6, 5.6);
            CGContextAddLineToPoint(ctx, 4.4, 10.4);
            CGContextAddLineToPoint(ctx, 9.6, 15.2);
            CGContextMoveToPoint(ctx, 4.8, 10.4);
            CGContextAddLineToPoint(ctx, 13.0, 10.4);
            CGContextAddCurveToPoint(ctx, 17.4, 10.4, 19.4, 13.4, 19.4, 18.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconSmile: {
            CGContextSetLineWidth(ctx, 1.75);
            CGContextAddEllipseInRect(ctx, CGRectMake(3.2, 3.2, 17.6, 17.6));
            CGContextMoveToPoint(ctx, 8.2, 14.2);
            CGContextAddQuadCurveToPoint(ctx, 12.0, 18.2, 15.8, 14.2);
            CGContextStrokePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(7.9, 8.9, 2.2, 2.2));
            CGContextAddEllipseInRect(ctx, CGRectMake(13.9, 8.9, 2.2, 2.2));
            CGContextFillPath(ctx);
            break;
        }
        case WAIconTrash: {
            CGContextSetLineWidth(ctx, 1.75);
            CGContextMoveToPoint(ctx, 4.4, 6.6);
            CGContextAddLineToPoint(ctx, 19.6, 6.6);
            CGContextMoveToPoint(ctx, 9.4, 6.6);
            CGContextAddLineToPoint(ctx, 9.4, 4.2);
            CGContextAddLineToPoint(ctx, 14.6, 4.2);
            CGContextAddLineToPoint(ctx, 14.6, 6.6);
            CGContextMoveToPoint(ctx, 6.2, 6.6);
            CGContextAddLineToPoint(ctx, 7.2, 19.6);
            CGContextAddLineToPoint(ctx, 16.8, 19.6);
            CGContextAddLineToPoint(ctx, 17.8, 6.6);
            CGContextMoveToPoint(ctx, 10.2, 10.2);
            CGContextAddLineToPoint(ctx, 10.2, 16.2);
            CGContextMoveToPoint(ctx, 13.8, 10.2);
            CGContextAddLineToPoint(ctx, 13.8, 16.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconDocument: {
            CGContextSetLineWidth(ctx, 1.75);
            CGContextMoveToPoint(ctx, 6.0, 3.4);
            CGContextAddLineToPoint(ctx, 13.8, 3.4);
            CGContextAddLineToPoint(ctx, 18.6, 8.2);
            CGContextAddLineToPoint(ctx, 18.6, 20.4);
            CGContextAddLineToPoint(ctx, 6.0, 20.4);
            CGContextClosePath(ctx);
            CGContextMoveToPoint(ctx, 13.6, 3.4);
            CGContextAddLineToPoint(ctx, 13.6, 8.2);
            CGContextAddLineToPoint(ctx, 18.6, 8.2);
            CGContextMoveToPoint(ctx, 8.8, 12.6);
            CGContextAddLineToPoint(ctx, 15.6, 12.6);
            CGContextMoveToPoint(ctx, 8.8, 16.2);
            CGContextAddLineToPoint(ctx, 14.0, 16.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconPhoto: {
            CGContextSetLineWidth(ctx, 1.75);
            MCAddRoundedRectPath(ctx, CGRectMake(3.4, 4.4, 17.2, 15.2), 2.2);
            CGContextMoveToPoint(ctx, 4.4, 17.4);
            CGContextAddLineToPoint(ctx, 9.5, 12.0);
            CGContextAddLineToPoint(ctx, 13.0, 15.2);
            CGContextAddLineToPoint(ctx, 16.0, 12.4);
            CGContextAddLineToPoint(ctx, 19.6, 16.8);
            CGContextStrokePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(7.2, 7.4, 2.8, 2.8));
            CGContextFillPath(ctx);
            break;
        }
        case WAIconVideo: {
            CGContextSetLineWidth(ctx, 1.75);
            MCAddRoundedRectPath(ctx, CGRectMake(3.2, 6.2, 12.4, 11.6), 2.2);
            CGContextMoveToPoint(ctx, 15.6, 10.2);
            CGContextAddLineToPoint(ctx, 20.8, 7.4);
            CGContextAddLineToPoint(ctx, 20.8, 16.6);
            CGContextAddLineToPoint(ctx, 15.6, 13.8);
            CGContextClosePath(ctx);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconLock: {
            CGContextSetLineWidth(ctx, 1.8);
            CGContextMoveToPoint(ctx, 8.2, 10.6);
            CGContextAddLineToPoint(ctx, 8.2, 7.6);
            CGContextAddCurveToPoint(ctx, 8.2, 4.8, 10.0, 3.6, 12.0, 3.6);
            CGContextAddCurveToPoint(ctx, 14.0, 3.6, 15.8, 4.8, 15.8, 7.6);
            CGContextAddLineToPoint(ctx, 15.8, 10.6);
            CGContextStrokePath(ctx);
            MCAddRoundedRectPath(ctx, CGRectMake(5.2, 10.6, 13.6, 9.8), 2.2);
            CGContextAddEllipseInRect(ctx, CGRectMake(10.6, 13.8, 2.8, 2.8));
            CGContextEOFillPath(ctx);
            break;
        }
        case WAIconQR: {
            CGRect finders[3] = {
                CGRectMake(3.2, 3.2, 7.2, 7.2),
                CGRectMake(13.6, 3.2, 7.2, 7.2),
                CGRectMake(3.2, 13.6, 7.2, 7.2),
            };
            for (int i = 0; i < 3; i++) {
                CGRect outer = finders[i];
                MCAddRoundedRectPath(ctx, outer, 1.0);
                CGContextAddRect(ctx, CGRectInset(outer, 1.6, 1.6));
                CGContextAddRect(ctx, CGRectInset(outer, 2.6, 2.6));
            }
            CGContextAddRect(ctx, CGRectMake(13.6, 13.6, 2.6, 2.6));
            CGContextAddRect(ctx, CGRectMake(18.2, 13.6, 2.6, 2.6));
            CGContextAddRect(ctx, CGRectMake(13.6, 18.2, 2.6, 2.6));
            CGContextAddRect(ctx, CGRectMake(18.2, 18.2, 2.6, 2.6));
            CGContextAddRect(ctx, CGRectMake(16.0, 16.0, 2.2, 2.2));
            CGContextEOFillPath(ctx);
            break;
        }
        case WAIconAlert: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextAddEllipseInRect(ctx, CGRectMake(3.2, 3.2, 17.6, 17.6));
            CGContextMoveToPoint(ctx, 12.0, 7.4);
            CGContextAddLineToPoint(ctx, 12.0, 13.0);
            CGContextStrokePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(10.8, 15.6, 2.4, 2.4));
            CGContextFillPath(ctx);
            break;
        }
        case WAIconSidebar: {
            CGContextSetLineWidth(ctx, 1.75);
            MCAddRoundedRectPath(ctx, CGRectMake(3.2, 4.4, 17.6, 15.2), 2.4);
            CGContextMoveToPoint(ctx, 9.4, 4.4);
            CGContextAddLineToPoint(ctx, 9.4, 19.6);
            CGContextMoveToPoint(ctx, 5.4, 8.4);
            CGContextAddLineToPoint(ctx, 7.2, 8.4);
            CGContextMoveToPoint(ctx, 5.4, 11.4);
            CGContextAddLineToPoint(ctx, 7.2, 11.4);
            CGContextMoveToPoint(ctx, 5.4, 14.4);
            CGContextAddLineToPoint(ctx, 7.2, 14.4);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconDownArrow: {
            CGContextSetLineWidth(ctx, 2.15);
            CGContextMoveToPoint(ctx, 5.8, 9.2);
            CGContextAddLineToPoint(ctx, 12.0, 15.4);
            CGContextAddLineToPoint(ctx, 18.2, 9.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconGear: {
            const int teeth = 8;
            const CGFloat rOuter = 9.4;
            const CGFloat rInner = 6.9;
            const CGFloat cx = 12.0;
            const CGFloat cy = 12.0;
            for (int i = 0; i < teeth; i++) {
                CGFloat baseAngle = (CGFloat)i * (2.0 * M_PI / (CGFloat)teeth);
                CGFloat a0 = baseAngle - 0.17;
                CGFloat a1 = baseAngle + 0.17;
                CGFloat a2 = baseAngle + (M_PI / (CGFloat)teeth) - 0.16;
                CGFloat a3 = baseAngle + (M_PI / (CGFloat)teeth) + 0.16;
                CGPoint p0 = CGPointMake(cx + rOuter * cos(a0), cy + rOuter * sin(a0));
                CGPoint p1 = CGPointMake(cx + rOuter * cos(a1), cy + rOuter * sin(a1));
                CGPoint p2 = CGPointMake(cx + rInner * cos(a2), cy + rInner * sin(a2));
                CGPoint p3 = CGPointMake(cx + rInner * cos(a3), cy + rInner * sin(a3));
                if (i == 0) {
                    CGContextMoveToPoint(ctx, p0.x, p0.y);
                } else {
                    CGContextAddLineToPoint(ctx, p0.x, p0.y);
                }
                CGContextAddLineToPoint(ctx, p1.x, p1.y);
                CGContextAddLineToPoint(ctx, p2.x, p2.y);
                CGContextAddLineToPoint(ctx, p3.x, p3.y);
            }
            CGContextClosePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(8.7, 8.7, 6.6, 6.6));
            CGContextEOFillPath(ctx);
            break;
        }
        case WAIconLogout: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextMoveToPoint(ctx, 11.4, 4.6);
            CGContextAddLineToPoint(ctx, 5.2, 4.6);
            CGContextAddLineToPoint(ctx, 5.2, 19.4);
            CGContextAddLineToPoint(ctx, 11.4, 19.4);
            CGContextMoveToPoint(ctx, 10.2, 12.0);
            CGContextAddLineToPoint(ctx, 19.4, 12.0);
            CGContextMoveToPoint(ctx, 15.8, 8.4);
            CGContextAddLineToPoint(ctx, 19.4, 12.0);
            CGContextAddLineToPoint(ctx, 15.8, 15.6);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconPlus: {
            CGContextSetLineWidth(ctx, 2.15);
            CGContextMoveToPoint(ctx, 12.0, 5.0);
            CGContextAddLineToPoint(ctx, 12.0, 19.0);
            CGContextMoveToPoint(ctx, 5.0, 12.0);
            CGContextAddLineToPoint(ctx, 19.0, 12.0);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconCheckCircle: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextAddEllipseInRect(ctx, CGRectMake(3.2, 3.2, 17.6, 17.6));
            CGContextMoveToPoint(ctx, 7.8, 12.2);
            CGContextAddLineToPoint(ctx, 10.8, 15.2);
            CGContextAddLineToPoint(ctx, 16.4, 9.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconPhone: {
            CGContextSetLineWidth(ctx, 1.8);
            CGContextMoveToPoint(ctx, 6.8, 4.2);
            CGContextAddLineToPoint(ctx, 9.8, 4.8);
            CGContextAddLineToPoint(ctx, 10.8, 8.6);
            CGContextAddLineToPoint(ctx, 8.8, 10.2);
            CGContextAddCurveToPoint(ctx, 9.9, 12.5, 11.5, 14.1, 13.8, 15.2);
            CGContextAddLineToPoint(ctx, 15.4, 13.2);
            CGContextAddLineToPoint(ctx, 19.2, 14.2);
            CGContextAddLineToPoint(ctx, 19.8, 17.2);
            CGContextAddCurveToPoint(ctx, 19.8, 19.2, 18.0, 20.2, 15.8, 19.8);
            CGContextAddCurveToPoint(ctx, 9.8, 18.6, 5.4, 14.2, 4.2, 8.2);
            CGContextAddCurveToPoint(ctx, 3.8, 6.0, 4.8, 4.2, 6.8, 4.2);
            CGContextClosePath(ctx);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconChat: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextMoveToPoint(ctx, 6.5, 4.5);
            CGContextAddLineToPoint(ctx, 17.5, 4.5);
            CGContextAddArcToPoint(ctx, 20.5, 4.5, 20.5, 7.5, 3.0);
            CGContextAddLineToPoint(ctx, 20.5, 14.5);
            CGContextAddArcToPoint(ctx, 20.5, 17.5, 17.5, 17.5, 3.0);
            CGContextAddLineToPoint(ctx, 8.6, 17.5);
            CGContextAddLineToPoint(ctx, 4.2, 20.4);
            CGContextAddLineToPoint(ctx, 4.8, 16.4);
            CGContextAddArcToPoint(ctx, 3.5, 15.6, 3.5, 14.0, 2.2);
            CGContextAddLineToPoint(ctx, 3.5, 7.5);
            CGContextAddArcToPoint(ctx, 3.5, 4.5, 6.5, 4.5, 3.0);
            CGContextClosePath(ctx);
            CGContextMoveToPoint(ctx, 8.0, 9.5);
            CGContextAddLineToPoint(ctx, 16.0, 9.5);
            CGContextMoveToPoint(ctx, 8.0, 13.0);
            CGContextAddLineToPoint(ctx, 13.5, 13.0);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconStatus: {
            CGContextSetLineWidth(ctx, 2.0);
            for (int i = 0; i < 3; i++) {
                CGFloat a0 = -M_PI * 0.5 + (CGFloat)i * (2.0 * M_PI / 3.0) + 0.22;
                CGFloat a1 = -M_PI * 0.5 + (CGFloat)(i + 1) * (2.0 * M_PI / 3.0) - 0.22;
                CGContextBeginPath(ctx);
                CGContextAddArc(ctx, 12.0, 12.0, 8.2, a0, a1, 0);
                CGContextStrokePath(ctx);
            }
            CGContextAddEllipseInRect(ctx, CGRectMake(10.4, 10.4, 3.2, 3.2));
            CGContextFillPath(ctx);
            break;
        }
        case WAIconCommunities: {
            CGContextSetLineWidth(ctx, 1.75);
            CGContextAddEllipseInRect(ctx, CGRectMake(9.6, 4.6, 4.8, 4.8));
            CGContextMoveToPoint(ctx, 7.2, 18.8);
            CGContextAddCurveToPoint(ctx, 7.4, 14.2, 16.6, 14.2, 16.8, 18.8);
            CGContextAddEllipseInRect(ctx, CGRectMake(3.6, 7.0, 3.8, 3.8));
            CGContextMoveToPoint(ctx, 2.4, 18.2);
            CGContextAddCurveToPoint(ctx, 2.6, 15.1, 6.2, 14.6, 7.8, 15.6);
            CGContextAddEllipseInRect(ctx, CGRectMake(16.6, 7.0, 3.8, 3.8));
            CGContextMoveToPoint(ctx, 16.2, 15.6);
            CGContextAddCurveToPoint(ctx, 17.8, 14.6, 21.4, 15.1, 21.6, 18.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconStar:
        case WAIconStarFilled: {
            const CGFloat cx = 12.0, cy = 12.3, rOut = 8.6, rIn = 3.7;
            for (int i = 0; i < 10; i++) {
                CGFloat r = (i % 2 == 0) ? rOut : rIn;
                CGFloat a = -M_PI * 0.5 + (CGFloat)i * (M_PI / 5.0);
                CGFloat px = cx + r * cos(a);
                CGFloat py = cy + r * sin(a);
                if (i == 0) CGContextMoveToPoint(ctx, px, py);
                else CGContextAddLineToPoint(ctx, px, py);
            }
            CGContextClosePath(ctx);
            if (icon == WAIconStarFilled) {
                CGContextFillPath(ctx);
            } else {
                CGContextSetLineWidth(ctx, 1.75);
                CGContextStrokePath(ctx);
            }
            break;
        }
        case WAIconMic: {
            CGContextSetLineWidth(ctx, 1.85);
            MCAddRoundedRectPath(ctx, CGRectMake(9.0, 3.4, 6.0, 10.4), 3.0);
            CGContextStrokePath(ctx);
            CGContextAddArc(ctx, 12.0, 11.4, 6.0, 0.0, M_PI, 0);
            CGContextMoveToPoint(ctx, 12.0, 17.4);
            CGContextAddLineToPoint(ctx, 12.0, 20.6);
            CGContextMoveToPoint(ctx, 8.6, 20.6);
            CGContextAddLineToPoint(ctx, 15.4, 20.6);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconStop: {
            MCAddRoundedRectPath(ctx, CGRectMake(5.5, 5.5, 13.0, 13.0), 2.8);
            CGContextFillPath(ctx);
            break;
        }
        case WAIconEdit: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextMoveToPoint(ctx, 16.4, 4.2);
            CGContextAddLineToPoint(ctx, 19.8, 7.6);
            CGContextAddLineToPoint(ctx, 8.6, 18.8);
            CGContextAddLineToPoint(ctx, 4.2, 19.8);
            CGContextAddLineToPoint(ctx, 5.2, 15.4);
            CGContextClosePath(ctx);
            CGContextMoveToPoint(ctx, 13.8, 6.8);
            CGContextAddLineToPoint(ctx, 17.2, 10.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconChevronDown: {
            CGContextSetLineWidth(ctx, 2.05);
            CGContextMoveToPoint(ctx, 6.0, 9.2);
            CGContextAddLineToPoint(ctx, 12.0, 15.2);
            CGContextAddLineToPoint(ctx, 18.0, 9.2);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconInfo: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextAddEllipseInRect(ctx, CGRectMake(3.2, 3.2, 17.6, 17.6));
            CGContextMoveToPoint(ctx, 12.0, 11.2);
            CGContextAddLineToPoint(ctx, 12.0, 16.4);
            CGContextStrokePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(10.9, 7.1, 2.2, 2.2));
            CGContextFillPath(ctx);
            break;
        }
        case WAIconSticker: {
            CGContextSetLineWidth(ctx, 1.8);
            CGContextMoveToPoint(ctx, 7.0, 4.0);
            CGContextAddLineToPoint(ctx, 17.0, 4.0);
            CGContextAddArcToPoint(ctx, 20.0, 4.0, 20.0, 7.0, 3.0);
            CGContextAddLineToPoint(ctx, 20.0, 14.0);
            CGContextAddLineToPoint(ctx, 14.0, 20.0);
            CGContextAddLineToPoint(ctx, 7.0, 20.0);
            CGContextAddArcToPoint(ctx, 4.0, 20.0, 4.0, 17.0, 3.0);
            CGContextAddLineToPoint(ctx, 4.0, 7.0);
            CGContextAddArcToPoint(ctx, 4.0, 4.0, 7.0, 4.0, 3.0);
            CGContextClosePath(ctx);
            CGContextMoveToPoint(ctx, 14.0, 19.6);
            CGContextAddLineToPoint(ctx, 14.0, 15.5);
            CGContextAddArcToPoint(ctx, 14.0, 14.0, 15.5, 14.0, 1.5);
            CGContextAddLineToPoint(ctx, 19.6, 14.0);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconCopy: {
            CGContextSetLineWidth(ctx, 1.8);
            MCAddRoundedRectPath(ctx, CGRectMake(8.6, 8.6, 11.2, 11.2), 2.0);
            CGContextMoveToPoint(ctx, 15.4, 8.6);
            CGContextAddLineToPoint(ctx, 15.4, 6.2);
            CGContextAddArcToPoint(ctx, 15.4, 4.2, 13.4, 4.2, 2.0);
            CGContextAddLineToPoint(ctx, 6.2, 4.2);
            CGContextAddArcToPoint(ctx, 4.2, 4.2, 4.2, 6.2, 2.0);
            CGContextAddLineToPoint(ctx, 4.2, 13.4);
            CGContextAddArcToPoint(ctx, 4.2, 15.4, 6.2, 15.4, 2.0);
            CGContextAddLineToPoint(ctx, 8.6, 15.4);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconNewChat: {
            CGContextSetLineWidth(ctx, 1.8);
            CGContextMoveToPoint(ctx, 12.6, 4.6);
            CGContextAddLineToPoint(ctx, 6.4, 4.6);
            CGContextAddArcToPoint(ctx, 4.2, 4.6, 4.2, 6.8, 2.2);
            CGContextAddLineToPoint(ctx, 4.2, 17.6);
            CGContextAddArcToPoint(ctx, 4.2, 19.8, 6.4, 19.8, 2.2);
            CGContextAddLineToPoint(ctx, 17.2, 19.8);
            CGContextAddArcToPoint(ctx, 19.4, 19.8, 19.4, 17.6, 2.2);
            CGContextAddLineToPoint(ctx, 19.4, 11.4);
            CGContextMoveToPoint(ctx, 17.4, 3.8);
            CGContextAddLineToPoint(ctx, 20.2, 6.6);
            CGContextAddLineToPoint(ctx, 12.0, 14.8);
            CGContextAddLineToPoint(ctx, 8.8, 15.4);
            CGContextAddLineToPoint(ctx, 9.4, 12.2);
            CGContextClosePath(ctx);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconDownload: {
            CGContextSetLineWidth(ctx, 2.0);
            CGContextMoveToPoint(ctx, 12.0, 4.2);
            CGContextAddLineToPoint(ctx, 12.0, 15.6);
            CGContextMoveToPoint(ctx, 7.2, 11.2);
            CGContextAddLineToPoint(ctx, 12.0, 16.0);
            CGContextAddLineToPoint(ctx, 16.8, 11.2);
            CGContextMoveToPoint(ctx, 5.8, 19.6);
            CGContextAddLineToPoint(ctx, 18.2, 19.6);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconEye: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextMoveToPoint(ctx, 2.6, 12.0);
            CGContextAddCurveToPoint(ctx, 5.4, 7.2, 8.6, 5.8, 12.0, 5.8);
            CGContextAddCurveToPoint(ctx, 15.4, 5.8, 18.6, 7.2, 21.4, 12.0);
            CGContextAddCurveToPoint(ctx, 18.6, 16.8, 15.4, 18.2, 12.0, 18.2);
            CGContextAddCurveToPoint(ctx, 8.6, 18.2, 5.4, 16.8, 2.6, 12.0);
            CGContextClosePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(9.2, 9.2, 5.6, 5.6));
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconEyeSlash: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextMoveToPoint(ctx, 2.6, 12.0);
            CGContextAddCurveToPoint(ctx, 5.4, 7.2, 8.6, 5.8, 12.0, 5.8);
            CGContextAddCurveToPoint(ctx, 15.4, 5.8, 18.6, 7.2, 21.4, 12.0);
            CGContextAddCurveToPoint(ctx, 18.6, 16.8, 15.4, 18.2, 12.0, 18.2);
            CGContextAddCurveToPoint(ctx, 8.6, 18.2, 5.4, 16.8, 2.6, 12.0);
            CGContextClosePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(9.4, 9.4, 5.2, 5.2));
            CGContextMoveToPoint(ctx, 4.2, 4.2);
            CGContextAddLineToPoint(ctx, 19.8, 19.8);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconPerson: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextAddEllipseInRect(ctx, CGRectMake(8.2, 4.0, 7.6, 7.6));
            CGContextMoveToPoint(ctx, 4.6, 19.8);
            CGContextAddCurveToPoint(ctx, 5.0, 14.4, 19.0, 14.4, 19.4, 19.8);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconLocation: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextMoveToPoint(ctx, 12.0, 20.6);
            CGContextAddCurveToPoint(ctx, 6.2, 14.8, 5.0, 11.4, 5.0, 9.2);
            CGContextAddCurveToPoint(ctx, 5.0, 5.4, 8.1, 3.2, 12.0, 3.2);
            CGContextAddCurveToPoint(ctx, 15.9, 3.2, 19.0, 5.4, 19.0, 9.2);
            CGContextAddCurveToPoint(ctx, 19.0, 11.4, 17.8, 14.8, 12.0, 20.6);
            CGContextClosePath(ctx);
            CGContextAddEllipseInRect(ctx, CGRectMake(9.6, 6.8, 4.8, 4.8));
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconPoll: {
            CGContextSetLineWidth(ctx, 2.0);
            CGContextMoveToPoint(ctx, 5.0, 7.0);
            CGContextAddLineToPoint(ctx, 16.0, 7.0);
            CGContextMoveToPoint(ctx, 5.0, 12.0);
            CGContextAddLineToPoint(ctx, 19.2, 12.0);
            CGContextMoveToPoint(ctx, 5.0, 17.0);
            CGContextAddLineToPoint(ctx, 12.5, 17.0);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconFilter: {
            CGContextSetLineWidth(ctx, 1.9);
            CGContextMoveToPoint(ctx, 4.0, 6.5);
            CGContextAddLineToPoint(ctx, 20.0, 6.5);
            CGContextMoveToPoint(ctx, 6.8, 12.0);
            CGContextAddLineToPoint(ctx, 17.2, 12.0);
            CGContextMoveToPoint(ctx, 9.6, 17.5);
            CGContextAddLineToPoint(ctx, 14.4, 17.5);
            CGContextStrokePath(ctx);
            break;
        }
        case WAIconLink: {
            CGContextSetLineWidth(ctx, 1.85);
            CGContextMoveToPoint(ctx, 10.2, 13.8);
            CGContextAddLineToPoint(ctx, 13.8, 10.2);
            CGContextMoveToPoint(ctx, 8.2, 15.8);
            CGContextAddLineToPoint(ctx, 6.4, 17.6);
            CGContextAddCurveToPoint(ctx, 4.8, 19.2, 2.2, 16.6, 3.8, 15.0);
            CGContextAddLineToPoint(ctx, 7.6, 11.2);
            CGContextAddCurveToPoint(ctx, 9.2, 9.6, 11.8, 12.2, 10.2, 13.8);
            CGContextMoveToPoint(ctx, 15.8, 8.2);
            CGContextAddLineToPoint(ctx, 17.6, 6.4);
            CGContextAddCurveToPoint(ctx, 19.2, 4.8, 21.8, 7.4, 20.2, 9.0);
            CGContextAddLineToPoint(ctx, 16.4, 12.8);
            CGContextAddCurveToPoint(ctx, 14.8, 14.4, 12.2, 11.8, 13.8, 10.2);
            CGContextStrokePath(ctx);
            break;
        }
    }

    CGContextRestoreGState(ctx);
}

#pragma mark - Delivery Status Ticks

void WADrawDeliveryTicks(CGContextRef ctx,
                         WAMessageStatus status,
                         CGRect rect,
                         const WAColorPalette *palette) {
    if (!ctx || !palette || rect.size.width <= 0.0 || rect.size.height <= 0.0) {
        return;
    }

    WAIconName icon = WAIconCheck;
    WAColorToken token = palette->sentTick;

    switch (status) {
        case WAMessageStatusPending:
            icon = WAIconClock;
            token = palette->sentTick;
            break;
        case WAMessageStatusSent:
            icon = WAIconCheck;
            token = palette->sentTick;
            break;
        case WAMessageStatusDelivered:
            icon = WAIconDoubleCheck;
            token = palette->sentTick;
            break;
        case WAMessageStatusRead:
        case WAMessageStatusPlayed:
            icon = WAIconDoubleCheck;
            token = palette->readTick;
            break;
        case WAMessageStatusFailed:
            icon = WAIconAlert;
            token = palette->textError;
            break;
    }

    CGColorRef color = WAColorCreateCG(token);
    WADrawIcon(ctx, icon, rect, color);
    CGColorRelease(color);
}

#pragma mark - Circular Avatars

static CTFontRef WAAvatarCachedFont(CGFloat size) CF_RETURNS_NOT_RETAINED {
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static struct {
        int32_t size10;
        CTFontRef font;
    } cache[16];
    static int count = 0;

    int32_t key = (int32_t)llround(MAX(8.0, size) * 10.0);
    os_unfair_lock_lock(&lock);
    for (int i = 0; i < count; i++) {
        if (cache[i].size10 == key) {
            CTFontRef f = cache[i].font;
            os_unfair_lock_unlock(&lock);
            return f;
        }
    }
    os_unfair_lock_unlock(&lock);

    CGFloat pt = (CGFloat)key / 10.0;
    CTFontRef base = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, pt, NULL);
    CTFontRef created = base;
    if (base) {
        NSDictionary *traits = @{(__bridge NSString *)kCTFontWeightTrait : @(0.23)};
        NSDictionary *attrs = @{(__bridge NSString *)kCTFontTraitsAttribute : traits};
        CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attrs);
        if (desc) {
            CTFontRef weighted = CTFontCreateCopyWithAttributes(base, pt, NULL, desc);
            CFRelease(desc);
            if (weighted) {
                CFRelease(base);
                created = weighted;
            }
        }
    }

    os_unfair_lock_lock(&lock);
    for (int i = 0; i < count; i++) {
        if (cache[i].size10 == key) {
            CTFontRef existing = cache[i].font;
            os_unfair_lock_unlock(&lock);
            if (created) CFRelease(created);
            return existing;
        }
    }
    if (created && count < 16) {
        cache[count].size10 = key;
        cache[count].font = created;
        count++;
        os_unfair_lock_unlock(&lock);
        return created;
    }
    os_unfair_lock_unlock(&lock);
    if (created) {
        return (CTFontRef)CFAutorelease(created);
    }
    return NULL;
}

static CGColorSpaceRef WAAvatarSRGBColorSpace(void) {
    static CGColorSpaceRef cs = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    });
    return cs;
}

void WADrawAvatar(CGContextRef ctx,
                  CGImageRef image,
                  NSString *name,
                  NSString *jid,
                  BOOL isGroup,
                  CGRect rect) {
    if (!ctx || rect.size.width <= 0.0 || rect.size.height <= 0.0) {
        return;
    }

    BOOL flipped = MCContextIsFlipped(ctx);
    CGContextSaveGState(ctx);
    CGContextAddEllipseInRect(ctx, rect);
    CGContextClip(ctx);

    if (image != NULL) {
        CGFloat imgW = (CGFloat)CGImageGetWidth(image);
        CGFloat imgH = (CGFloat)CGImageGetHeight(image);
        CGRect drawRect = rect;
        if (imgW > 0.0 && imgH > 0.0) {
            CGFloat fillScale = MAX(rect.size.width / imgW, rect.size.height / imgH);
            CGFloat w = imgW * fillScale;
            CGFloat h = imgH * fillScale;
            drawRect = CGRectMake(rect.origin.x + (rect.size.width - w) * 0.5,
                                  rect.origin.y + (rect.size.height - h) * 0.5,
                                  w, h);
        }
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        if (flipped) {
            CGContextSaveGState(ctx);
            CGContextTranslateCTM(ctx, 0.0, CGRectGetMinY(rect) + CGRectGetMaxY(rect));
            CGContextScaleCTM(ctx, 1.0, -1.0);
            CGContextDrawImage(ctx, drawRect, image);
            CGContextRestoreGState(ctx);
        } else {
            CGContextDrawImage(ctx, drawRect, image);
        }
        CGContextRestoreGState(ctx);
        return;
    }

    WAColorToken baseColor = WAAvatarColorForJID(jid);
    CGColorSpaceRef cs = WAAvatarSRGBColorSpace();
    if (cs) {
        CGFloat comps[8] = {
            MIN(1.0, baseColor.r + 0.09), MIN(1.0, baseColor.g + 0.09), MIN(1.0, baseColor.b + 0.09), 1.0,
            MAX(0.0, baseColor.r * 0.80), MAX(0.0, baseColor.g * 0.80), MAX(0.0, baseColor.b * 0.80), 1.0,
        };
        CGFloat locs[2] = {0.0, 1.0};
        CGGradientRef grad = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
        if (grad) {
            CGPoint startPt = flipped ? CGPointMake(CGRectGetMidX(rect), CGRectGetMinY(rect))
                                      : CGPointMake(CGRectGetMidX(rect), CGRectGetMaxY(rect));
            CGPoint endPt = flipped ? CGPointMake(CGRectGetMidX(rect), CGRectGetMaxY(rect))
                                    : CGPointMake(CGRectGetMidX(rect), CGRectGetMinY(rect));
            CGContextDrawLinearGradient(ctx, grad, startPt, endPt, 0);
            CGGradientRelease(grad);
        }
    }

    CGColorRef fgColor = WAColorCreateCG(WAColorHex(0xFFFFFF, 0.96));
    if (isGroup) {
        CGFloat inset = MIN(rect.size.width, rect.size.height) * 0.21;
        WADrawIcon(ctx, WAIconGroup, CGRectInset(rect, inset, inset), fgColor);
    } else {
        NSString *initials = WAInitialsForName(name);
        if (initials.length > 0) {
            CGFloat fontSize = floor(MIN(rect.size.width, rect.size.height) * 0.39);
            CTFontRef font = WAAvatarCachedFont(fontSize);
            if (font) {
                const void *keys[2] = {kCTFontAttributeName, kCTForegroundColorAttributeName};
                const void *vals[2] = {font, fgColor};
                CFDictionaryRef attrs = CFDictionaryCreate(kCFAllocatorDefault, keys, vals, 2,
                                                           &kCFTypeDictionaryKeyCallBacks,
                                                           &kCFTypeDictionaryValueCallBacks);
                if (attrs) {
                    CFAttributedStringRef attrStr = CFAttributedStringCreate(kCFAllocatorDefault,
                                                                             (__bridge CFStringRef)initials,
                                                                             attrs);
                    CFRelease(attrs);
                    if (attrStr) {
                        CTLineRef line = CTLineCreateWithAttributedString(attrStr);
                        CFRelease(attrStr);
                        if (line) {
                            CGFloat ascent = 0.0, descent = 0.0, leading = 0.0;
                            double lineWidth = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
                            CGFloat capH = CTFontGetCapHeight(font);
                            CGFloat localX = (rect.size.width - (CGFloat)lineWidth) * 0.5;
                            CGFloat localY = (rect.size.height - capH) * 0.5;

                            CGContextSaveGState(ctx);
                            CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
                            if (flipped) {
                                CGContextTranslateCTM(ctx, rect.origin.x, rect.origin.y + rect.size.height);
                                CGContextScaleCTM(ctx, 1.0, -1.0);
                                CGContextSetTextPosition(ctx, localX, localY);
                            } else {
                                CGContextSetTextPosition(ctx, rect.origin.x + localX, rect.origin.y + localY);
                            }
                            CTLineDraw(line, ctx);
                            CGContextRestoreGState(ctx);
                            CFRelease(line);
                        }
                    }
                }
            }
        }
    }
    CGColorRelease(fgColor);
    CGContextRestoreGState(ctx);
}
