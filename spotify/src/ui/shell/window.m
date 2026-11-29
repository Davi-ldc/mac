// Native macOS window following system Light/Dark appearance built on MCWindow with global keyboard routing.
#import "ui/shell/window.h"
#import "render/icons.h"

const CGFloat kSPTrafficLightsInset = 19.0;

@implementation SPWindow

- (void)configureAppearanceAndChrome {
    self.titleVisibility = NSWindowTitleHidden;
    self.titlebarAppearsTransparent = YES;
    self.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    self.trafficLightsInset = kSPTrafficLightsInset;
    self.backgroundColor = SPChromeBackgroundColor();
    self.movableByWindowBackground = NO;
    self.minSize = NSMakeSize(760.0, 520.0);
    self.releasedWhenClosed = NO;
}

- (instancetype)initWithContentRect:(NSRect)contentRect {
    if (!(self = [super initWithContentRect:contentRect])) return nil;
    [self configureAppearanceAndChrome];
    return self;
}

- (instancetype)initWithContentRect:(NSRect)contentRect
                          styleMask:(NSWindowStyleMask)style
                            backing:(NSBackingStoreType)backingStoreType
                              defer:(BOOL)flag {
    if (!(self = [super initWithContentRect:contentRect styleMask:style backing:backingStoreType defer:flag])) return nil;
    [self configureAppearanceAndChrome];
    return self;
}

- (BOOL)isEditingText {
    if ([super isEditingText]) return YES;
    return [self.firstResponder isKindOfClass:NSTextField.class];
}

- (BOOL)handleHomeShortcutEvent:(NSEvent *)event {
    if (!event || event.type != NSEventTypeKeyDown || self.attachedSheet != nil) return NO;
    NSEventModifierFlags mods = MCEffectiveModifiers(event);
    if (mods != NSEventModifierFlagCommand) return NO;
    NSString *chars = event.charactersIgnoringModifiers.lowercaseString ?: @"";
    BOOL isHomeH = [chars isEqualToString:@"h"] ||
                   (chars.length > 0 && [chars characterAtIndex:0] >= 128 && event.keyCode == 4);
    if (isHomeH || [chars isEqualToString:@"1"]) {
        if (_onNavigateHome) {
            _onNavigateHome();
            return YES;
        }
    }
    return NO;
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    if (!event || event.type != NSEventTypeKeyDown) return NO;
    if ([self handleHomeShortcutEvent:event]) return YES;

    NSEventModifierFlags mods = MCEffectiveModifiers(event);
    NSString *chars = event.charactersIgnoringModifiers.lowercaseString ?: @"";

    // Space toggles play/pause ONLY when not editing text.
    if (event.keyCode == 49 && mods == 0) {
        if (![self isEditingText] && _onSpaceTogglePlayPause) {
            _onSpaceTogglePlayPause();
            return YES;
        }
        return NO;
    }

    // Cmd+K / Cmd+L / Cmd+F focus toolbar search with text selected.
    if (mods == NSEventModifierFlagCommand &&
        ([chars isEqualToString:@"k"] || [chars isEqualToString:@"l"] || [chars isEqualToString:@"f"])) {
        if (_onFocusSearch) {
            _onFocusSearch();
            return YES;
        }
    }

    // Cmd+[ / Cmd+] Back / Forward.
    if (mods == NSEventModifierFlagCommand && [chars isEqualToString:@"["]) {
        if (_onNavigateBack) { _onNavigateBack(); return YES; }
    }
    if (mods == NSEventModifierFlagCommand && [chars isEqualToString:@"]"]) {
        if (_onNavigateForward) { _onNavigateForward(); return YES; }
    }

    return NO;
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    // Intercept plain Cmd+H (and Cmd+1) before mainMenu Hide Spotify, even when search or another subview is focused.
    if ([self handleHomeShortcutEvent:event]) {
        return YES;
    }
    if (event.type == NSEventTypeKeyDown && [self isEditingText]) {
        NSEventModifierFlags cleanMods = MCEffectiveModifiers(event);
        NSString *chars = event.charactersIgnoringModifiers ?: @"";
        unichar key = chars.length ? [chars characterAtIndex:0] : 0;
        BOOL shift = (cleanMods & NSEventModifierFlagShift) != 0;
        if ((cleanMods & NSEventModifierFlagCommand) != 0 &&
            (cleanMods & ~(NSEventModifierFlagCommand | NSEventModifierFlagShift)) == 0) {
            SEL sel = NULL;
            if (key == NSLeftArrowFunctionKey) sel = shift ? @selector(moveToBeginningOfLineAndModifySelection:) : @selector(moveToBeginningOfLine:);
            else if (key == NSRightArrowFunctionKey) sel = shift ? @selector(moveToEndOfLineAndModifySelection:) : @selector(moveToEndOfLine:);
            else if (key == NSUpArrowFunctionKey) sel = shift ? @selector(moveToBeginningOfDocumentAndModifySelection:) : @selector(moveToBeginningOfDocument:);
            else if (key == NSDownArrowFunctionKey) sel = shift ? @selector(moveToEndOfDocumentAndModifySelection:) : @selector(moveToEndOfDocument:);
            if (sel && [self.firstResponder respondsToSelector:sel]) {
                [self.firstResponder doCommandBySelector:sel];
                return YES;
            }
        }
    }
    return [super performKeyEquivalent:event];
}

- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown && [self handleKeyEvent:event]) {
        return;
    }
    [super sendEvent:event];
}

@end
