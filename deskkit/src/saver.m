// Owns the battery saver: ctrl+option+cmd+b freezes the animated wallpaper (/wallpaper) and turns the
// keyboard light off; pressed again, both go back to how they were. It adds to macOS's Low Power
// Mode, which slows the chip down but leaves both of these running.
#import <Carbon/Carbon.h>
#import <dlfcn.h>

#import "features.h"
#import "hotkey.h"
#import "hud.h"
#import "support.h"

/// The part of CoreBrightness's private client used here; no public API reaches the keyboard light.
@protocol DKKeyboardLight
- (NSArray<NSNumber *> *)copyKeyboardBacklightIDs;
- (float)brightnessForKeyboard:(uint64_t)light;
- (BOOL)isAutoBrightnessEnabledForKeyboard:(uint64_t)light;
- (BOOL)enableAutoBrightness:(BOOL)enabled forKeyboard:(uint64_t)light;
- (BOOL)setBrightness:(float)brightness fadeSpeed:(int)milliseconds commit:(BOOL)commit forKeyboard:(uint64_t)light;
@end

static const int kFadeMilliseconds = 300;

/// The keyboard's lights as they were found. The file exists exactly while the saver is on: macOS
/// keeps a light off across a restart, and only this knows what to put back.
static NSURL *StoreURL(void) { return [DKSupportDirectory() URLByAppendingPathComponent:@"saver.plist"]; }

static BOOL IsOn(void) { return [StoreURL() checkResourceIsReachableAndReturnError:nil]; }

static void FreezeWallpaper(BOOL frozen) {
    // livewall's own signals for freezing and resuming.
    [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/pkill"]
                                arguments:@[ frozen ? @"-USR1" : @"-USR2", @"-x", @"livewall" ]
                                    error:nil
                       terminationHandler:nil];
}

static id<DKKeyboardLight> KeyboardLight(void) {
    dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY);
    return [NSClassFromString(@"KeyboardBrightnessClient") new];
}

static void TurnOn(void) {
    FreezeWallpaper(YES);
    id<DKKeyboardLight> keyboard = KeyboardLight();
    // One keyboard can have more than one light, each set on its own.
    NSMutableArray<NSDictionary *> *found = [NSMutableArray new];
    for (NSNumber *light in [keyboard copyKeyboardBacklightIDs])
        [found addObject:@{@"light" : light,
                           @"brightness" : @([keyboard brightnessForKeyboard:light.unsignedLongLongValue]),
                           @"auto" : @([keyboard isAutoBrightnessEnabledForKeyboard:light.unsignedLongLongValue])}];
    [found writeToURL:StoreURL() atomically:YES];
    for (NSDictionary *was in found) {
        uint64_t light = [was[@"light"] unsignedLongLongValue];
        // Left on, it would bring the light back in a darker room.
        [keyboard enableAutoBrightness:NO forKeyboard:light];
        [keyboard setBrightness:0 fadeSpeed:kFadeMilliseconds commit:YES forKeyboard:light];
    }
}

static void TurnOff(void) {
    FreezeWallpaper(NO);
    id<DKKeyboardLight> keyboard = KeyboardLight();
    for (NSDictionary *was in [NSArray arrayWithContentsOfURL:StoreURL()]) {
        uint64_t light = [was[@"light"] unsignedLongLongValue];
        [keyboard setBrightness:[was[@"brightness"] floatValue] fadeSpeed:kFadeMilliseconds commit:YES forKeyboard:light];
        [keyboard enableAutoBrightness:[was[@"auto"] boolValue] forKeyboard:light];
    }
    [NSFileManager.defaultManager removeItemAtURL:StoreURL() error:nil];
}

void DKStartBatterySaver(void) {
    // A login starts the wallpaper playing again, so the light comes back with it.
    if (IsOn()) TurnOff();
    [DKHotkey key:kVK_ANSI_B modifiers:controlKey | optionKey | cmdKey handler:^(BOOL pressed) {
        if (!pressed) return;
        BOOL on = !IsOn();
        on ? TurnOn() : TurnOff();
        DKShowHUD(on ? @"Battery saver on" : @"Battery saver off");
    }];
}
