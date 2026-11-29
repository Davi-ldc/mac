// Borderless WhatsApp window built on MCWindow with Shift+Cmd+H privacy blur and modal-safe shortcut routing.
#import "ui/window.h"

#import "ui/theme.h"

@implementation WAWindow

- (instancetype)initWithContentRect:(NSRect)contentRect {
    if (!(self = [super initWithContentRect:contentRect])) return nil;

    self.title = @"WhatsApp";
    self.minSize = NSMakeSize(760.0, 520.0);
    // Concentric (26, 26) with the 8pt-inset, 18pt-radius floating Liquid Glass sidebar (8 + 18 = 26).
    self.trafficLightsInset = 19.0;

    const WAColorPalette *light = WAThemeLightPalette();
    const WAColorPalette *dark = WAThemeDarkPalette();
    self.backgroundColor = MCDynamicColor(light->bgWindow.hex, light->bgWindow.a,
                                          dark->bgWindow.hex, dark->bgWindow.a);
    return self;
}

- (BOOL)handleKeyEvent:(NSEvent *)event {
    if (!event || event.type != NSEventTypeKeyDown) return NO;

    NSEventModifierFlags mods = MCEffectiveModifiers(event);
    NSString *chars = event.charactersIgnoringModifiers.lowercaseString ?: @"";

    // Cmd+K always toggles the Quick Switcher (opens when closed, dismisses when open).
    if (mods == NSEventModifierFlagCommand && [chars isEqualToString:@"k"]) {
        if (self.onToggleSwitcher) {
            self.onToggleSwitcher();
            return YES;
        }
    }

    // Shift+Cmd+H toggles conversation Privacy Blur; plain Cmd+H stays free for macOS Hide WhatsApp.
    if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagShift) && [chars isEqualToString:@"h"]) {
        if (self.onTogglePrivacyBlur) {
            self.onTogglePrivacyBlur();
            return YES;
        }
    }

    // While a modal overlay is open, let IME commit marked text first, forward modal keys,
    // and consume background navigation shortcuts so they never act behind the overlay.
    BOOL modalOpen = self.isModalOverlayOpen ? self.isModalOverlayOpen() : NO;
    if (modalOpen) {
        if (!self.hasActiveIMEMarkedText && self.onModalKeyEvent && self.onModalKeyEvent(event)) {
            return YES;
        }
        if (mods == NSEventModifierFlagCommand) {
            if ([chars isEqualToString:@"f"] || [chars isEqualToString:@"n"] || [chars isEqualToString:@"i"]) {
                return YES;
            }
            if (chars.length == 1) {
                unichar c = [chars characterAtIndex:0];
                if ((c >= '1' && c <= '9') || c == '[' || c == ']' || c == '\\') {
                    return YES;
                }
            }
        } else if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagOption)) {
            if ([chars isEqualToString:@"f"] || [chars isEqualToString:@"s"]) return YES;
        } else if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagShift)) {
            if ([chars isEqualToString:@"f"] || [chars isEqualToString:@"i"] ||
                [chars isEqualToString:@"["] || [chars isEqualToString:@"{"] ||
                [chars isEqualToString:@"]"] || [chars isEqualToString:@"}"]) {
                return YES;
            }
        }
        return NO;
    }

    if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagShift)) {
        if ([chars isEqualToString:@"f"]) {
            if (self.onToggleInChatSearch) { self.onToggleInChatSearch(); return YES; }
        } else if ([chars isEqualToString:@"i"]) {
            if (self.onToggleInspector) { self.onToggleInspector(); return YES; }
        } else if ([chars isEqualToString:@"["] || [chars isEqualToString:@"{"]) {
            if (self.onPrevChat) { self.onPrevChat(); return YES; }
        } else if ([chars isEqualToString:@"]"] || [chars isEqualToString:@"}"]) {
            if (self.onNextChat) { self.onNextChat(); return YES; }
        }
    }

    if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagOption)) {
        if ([chars isEqualToString:@"f"]) {
            if (self.onToggleInChatSearch) { self.onToggleInChatSearch(); return YES; }
        } else if ([chars isEqualToString:@"s"]) {
            if (self.onToggleSidebar) { self.onToggleSidebar(); return YES; }
        }
    }

    if (mods == NSEventModifierFlagCommand) {
        if ([chars isEqualToString:@"f"]) {
            if (self.onFocusSearch) {
                self.onFocusSearch();
                return YES;
            }
        } else if ([chars isEqualToString:@"n"]) {
            if (self.onNewChat) {
                self.onNewChat();
                return YES;
            }
        } else if ([chars isEqualToString:@"i"]) {
            if (self.onToggleInspector) {
                self.onToggleInspector();
                return YES;
            }
        } else if ([chars isEqualToString:@"v"]) {
            NSPasteboard *pb = self.pasteboardOverride ?: [NSPasteboard generalPasteboard];
            if (self.onPaste && self.onPaste(pb)) {
                return YES;
            }
        } else if (chars.length == 1) {
            unichar c = [chars characterAtIndex:0];
            if (c >= '1' && c <= '9') {
                if (self.onSelectChatIndex) {
                    self.onSelectChatIndex((NSUInteger)(c - '1'));
                    return YES;
                }
            } else if (c == '[') {
                if (self.onPrevChat) {
                    self.onPrevChat();
                    return YES;
                }
            } else if (c == ']') {
                if (self.onNextChat) {
                    self.onNextChat();
                    return YES;
                }
            } else if (c == '\\') {
                if (self.onToggleSidebar) {
                    self.onToggleSidebar();
                    return YES;
                }
            }
        }
    }

    return NO;
}

- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown) {
        BOOL modalOpen = self.isModalOverlayOpen ? self.isModalOverlayOpen() : NO;
        if (modalOpen) {
            NSEventModifierFlags mods = MCEffectiveModifiers(event);
            NSString *chars = event.charactersIgnoringModifiers.lowercaseString ?: @"";
            if (mods == NSEventModifierFlagCommand && [chars isEqualToString:@"k"]) {
                if (self.onToggleSwitcher) {
                    self.onToggleSwitcher();
                    return;
                }
            }
            if (mods == (NSEventModifierFlagCommand | NSEventModifierFlagShift) && [chars isEqualToString:@"h"]) {
                if (self.onTogglePrivacyBlur) {
                    self.onTogglePrivacyBlur();
                    return;
                }
            }
            if (!self.hasActiveIMEMarkedText && self.onModalKeyEvent && self.onModalKeyEvent(event)) {
                return;
            }
        }
    }
    [super sendEvent:event];
}

- (BOOL)_canValidateWindowPasteAction:(SEL)action {
    if (action != @selector(paste:)) return NO;
    BOOL modalOpen = self.isModalOverlayOpen ? self.isModalOverlayOpen() : NO;
    NSPasteboard *pb = self.pasteboardOverride ?: [NSPasteboard generalPasteboard];
    return !modalOpen && self.canHandlePaste && self.canHandlePaste(pb);
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item {
    if ([self _canValidateWindowPasteAction:item.action]) return YES;
    return [super validateUserInterfaceItem:item];
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
    if ([self _canValidateWindowPasteAction:menuItem.action]) return YES;
    return [super validateMenuItem:menuItem];
}

- (void)paste:(nullable id)sender {
    (void)sender;
    BOOL modalOpen = self.isModalOverlayOpen ? self.isModalOverlayOpen() : NO;
    NSPasteboard *pb = self.pasteboardOverride ?: [NSPasteboard generalPasteboard];
    if (!modalOpen && self.onPaste) {
        (void)self.onPaste(pb);
    }
}

@end
