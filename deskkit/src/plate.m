// Owns the Plate's window: a white screen, one field of large black text kept in the middle.
#import <AppKit/AppKit.h>

#import "plate.h"

// The text's size as a share of the screen's height: three short words fill the width.
static const CGFloat kTextHeightShare = 0.16, kSideMargin = 0.06;

@interface DKPlateWindow : NSWindow <NSTextFieldDelegate>
@end

@implementation DKPlateWindow {
    NSTextField *_field;
}

// Borderless windows refuse the keyboard by default.
- (BOOL)canBecomeKeyWindow { return YES; }

- (instancetype)initOnScreen:(NSScreen *)screen {
    if (!(self = [super initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO]))
        return nil;
    self.releasedWhenClosed = NO;
    self.level = NSScreenSaverWindowLevel;
    self.backgroundColor = NSColor.whiteColor;
    self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    self.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    _field = [NSTextField wrappingLabelWithString:@""];
    _field.editable = YES;
    _field.selectable = YES;
    _field.focusRingType = NSFocusRingTypeNone;
    _field.alignment = NSTextAlignmentCenter;
    _field.textColor = NSColor.blackColor;
    _field.font = [NSFont systemFontOfSize:screen.frame.size.height * kTextHeightShare weight:NSFontWeightBold];
    _field.delegate = self;
    [self.contentView addSubview:_field];
    [self centreField];
    return self;
}

/// Keeps the text in the middle of the screen as its lines come and go.
- (void)centreField {
    NSSize screen = self.contentView.bounds.size;
    CGFloat width = screen.width * (1 - 2 * kSideMargin);
    CGFloat height = MAX(_field.font.pointSize * 1.3, [_field.cell cellSizeForBounds:NSMakeRect(0, 0, width, CGFLOAT_MAX)].height);
    _field.frame = NSMakeRect((screen.width - width) / 2, (screen.height - height) / 2, width, height);
}

- (void)controlTextDidChange:(NSNotification *)note { [self centreField]; }

- (void)cancelOperation:(id)sender { [self close]; }

- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    if (command != @selector(cancelOperation:)) return NO;
    [self close];
    return YES;
}

- (void)show {
    [NSApp activate];
    [self makeKeyAndOrderFront:nil];
    [self makeFirstResponder:_field];
}

@end

void DKShowPlate(void) {
    static DKPlateWindow *plate;
    [plate close];
    plate = [[DKPlateWindow alloc] initOnScreen:NSScreen.mainScreen];
    [plate show];
}
