// Owns the fn+l soundboard shortcut: pressing fn+l anywhere toggles playback of the configured
// clip (~/Library/Application Support/deskkit/fn-l.mp3, falling back to vacaciones.mp3) without
// typing the letter 'l' into the focused app.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

#import "features.h"
#import "support.h"

static CFMachPortRef soundTap;
static BOOL swallowedL;
static NSSound *activeSound;

@interface DKSoundDelegate : NSObject <NSSoundDelegate>
@end

@implementation DKSoundDelegate
- (void)sound:(NSSound *)sound didFinishPlaying:(BOOL)flag {
    (void)flag;
    if (activeSound == sound) activeSound = nil;
}
@end

static DKSoundDelegate *soundDelegate;

static NSURL *_Nullable SoundURL(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSURL *> *candidates = @[
        [DKSupportDirectory() URLByAppendingPathComponent:@"fn-l.mp3"],
        [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Desktop/clad/cladmeets/vacaciones.mp3"]],
        [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Desktop/cladmeets/vacaciones.mp3"]],
    ];
    for (NSURL *url in candidates) {
        if ([fm isReadableFileAtPath:url.path]) return url;
    }
    return nil;
}

BOOL DKSoundboardMatchesKey(int64_t keyCode, CGEventFlags flags) {
    if (keyCode != kVK_ANSI_L) return NO;
    const CGEventFlags disallowed = kCGEventFlagMaskCommand | kCGEventFlagMaskControl |
                                    kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;
    return (flags & kCGEventFlagMaskSecondaryFn) != 0 && (flags & disallowed) == 0;
}

static void ToggleSound(void) {
    if (activeSound && activeSound.isPlaying) {
        [activeSound stop];
        activeSound = nil;
        return;
    }
    NSURL *url = SoundURL();
    if (!url) return;
    NSSound *sound = [[NSSound alloc] initWithContentsOfURL:url byReference:YES];
    if (!sound) return;
    if (!soundDelegate) soundDelegate = [DKSoundDelegate new];
    sound.delegate = soundDelegate;
    activeSound = sound;
    if (![sound play]) activeSound = nil;
}

static CGEventRef HandleSoundboardEvent(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *info) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (soundTap) CGEventTapEnable(soundTap, true);
        return event;
    }
    int64_t keyCode = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    if (keyCode != kVK_ANSI_L) return event;

    if (type == kCGEventKeyUp) {
        if (!swallowedL) return event;
        swallowedL = NO;
        return NULL;
    }
    if (type == kCGEventKeyDown && DKSoundboardMatchesKey(keyCode, CGEventGetFlags(event))) {
        swallowedL = YES;
        if (CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{ ToggleSound(); });
        }
        return NULL;
    }
    return event;
}

static void InstallTap(void) {
    if (soundTap || !SoundURL()) return;
    CGEventMask mask = CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp);
    soundTap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                mask, HandleSoundboardEvent, NULL);
    if (!soundTap) return;
    CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, soundTap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
    CFRelease(source);
    CGEventTapEnable(soundTap, true);
}

static void SoundboardAccessibilityChanged(CFNotificationCenterRef center, void *observer, CFNotificationName name,
                                           const void *object, CFDictionaryRef info) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ InstallTap(); });
}

void DKStartSoundboard(void) {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDistributedCenter(), NULL, SoundboardAccessibilityChanged,
                                    CFSTR("com.apple.accessibility.api"), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    InstallTap();
}
