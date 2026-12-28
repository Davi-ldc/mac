// Owns the keyboard light: ctrl+option+cmd+t turns it off and on, and so does every change of macOS's
// power mode, which by itself leaves the light alone: Low turns it off, Automatic and High turn it on.
#import <Carbon/Carbon.h>
#import <IOKit/ps/IOPowerSources.h>
#import <dlfcn.h>
#import <notify.h>

#import "features.h"
#import "hotkey.h"
#import "support.h"

/// The part of CoreBrightness's private client used here; no public API reaches the keyboard light.
@protocol DKKeyboardLight
- (NSArray<NSNumber *> *)copyKeyboardBacklightIDs;
- (float)brightnessForKeyboard:(uint64_t)light;
- (BOOL)isAutoBrightnessEnabledForKeyboard:(uint64_t)light;
- (BOOL)enableAutoBrightness:(BOOL)enabled forKeyboard:(uint64_t)light;
- (BOOL)setBrightness:(float)brightness fadeSpeed:(int)milliseconds commit:(BOOL)commit forKeyboard:(uint64_t)light;
@end

/// The power settings of each power source. Private too: the public API only tells Low Power Mode
/// from the rest, so a change between Automatic and High would go unseen.
extern CFDictionaryRef IOPMCopyActivePMPreferences(void);
static const char *const kPowerSettingsChanged = "com.apple.system.powermanagement.prefschange";

static const int kFadeMilliseconds = 300;
/// The lowest step macOS offers. Automatic adjustment goes lower without going to zero, where the
/// light can no longer be seen.
static const float kVisible = 1.0 / 16;
static const float kDefaultBrightness = 0.5;

/// "lights" is how the lights were when last turned off here, and "mode" the power mode they last
/// followed. On disk because macOS keeps a light off across a restart, and the mode can change during
/// one, with the charger.
static NSURL *StoreURL(void) { return [DKSupportDirectory() URLByAppendingPathComponent:@"keyboard-light.plist"]; }

static NSDictionary *Stored(void) { return [NSDictionary dictionaryWithContentsOfURL:StoreURL() error:nil]; }

static void Store(NSString *key, id value) {
    NSMutableDictionary *store = [NSMutableDictionary dictionaryWithDictionary:Stored() ?: @{}];
    store[key] = value;
    [store writeToURL:StoreURL() error:nil];
}

static id<DKKeyboardLight> Keyboard(void) {
    dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY);
    return [NSClassFromString(@"KeyboardBrightnessClient") new];
}

/// The lights as they are now. One keyboard can have more than one, each set on its own.
static NSArray<NSDictionary *> *Lights(void) {
    id<DKKeyboardLight> keyboard = Keyboard();
    NSMutableArray<NSDictionary *> *lights = [NSMutableArray new];
    for (NSNumber *light in [keyboard copyKeyboardBacklightIDs])
        [lights addObject:@{@"light" : light,
                            @"brightness" : @([keyboard brightnessForKeyboard:light.unsignedLongLongValue]),
                            @"auto" : @([keyboard isAutoBrightnessEnabledForKeyboard:light.unsignedLongLongValue])}];
    return lights;
}

static BOOL IsLit(NSArray<NSDictionary *> *lights) { return [[lights valueForKeyPath:@"@max.brightness"] floatValue] >= kVisible; }

/// The same lights, all with one brightness and with or without automatic adjustment.
static NSArray<NSDictionary *> *All(NSArray<NSDictionary *> *lights, float brightness, BOOL automatic) {
    NSMutableArray<NSDictionary *> *all = [NSMutableArray new];
    for (NSDictionary *light in lights)
        [all addObject:@{@"light" : light[@"light"], @"brightness" : @(brightness), @"auto" : @(automatic)}];
    return all;
}

/// Sets every light the way `lights` has it. macOS learns a brightness set while automatic adjustment
/// runs, and goes back to what it has learned for the light in the room when the adjustment starts.
/// So a light goes off only after its adjustment, or macOS would learn to keep it dark, and one goes
/// on after it to stay at its brightness, or before it (`byRoom`) to leave the brightness to macOS.
static void Set(NSArray<NSDictionary *> *lights, BOOL byRoom) {
    id<DKKeyboardLight> keyboard = Keyboard();
    for (NSDictionary *is in lights) {
        uint64_t light = [is[@"light"] unsignedLongLongValue];
        BOOL automatic = [is[@"auto"] boolValue];
        float brightness = [is[@"brightness"] floatValue];
        // From zero, macOS takes the light for one turned off by hand and leaves it there.
        if (byRoom && automatic) brightness = MAX(brightness, kVisible);
        if (!byRoom) [keyboard enableAutoBrightness:automatic forKeyboard:light];
        [keyboard setBrightness:brightness fadeSpeed:kFadeMilliseconds commit:YES forKeyboard:light];
        if (byRoom) [keyboard enableAutoBrightness:automatic forKeyboard:light];
    }
}

/// Off without automatic adjustment, which could bring the light back in a darker room.
static void TurnOff(NSArray<NSDictionary *> *now) {
    Store(@"lights", now);
    Set(All(now, 0, NO), NO);
}

static void TurnOn(NSArray<NSDictionary *> *now, BOOL byRoom) {
    NSArray<NSDictionary *> *before = Stored()[@"lights"];
    Set(IsLit(before) ? before : All(now, kDefaultBrightness, YES), byRoom);
}

static void Toggle(void) {
    NSArray<NSDictionary *> *now = Lights();
    if (IsLit(now)) TurnOff(now);
    else TurnOn(now, NO);
}

/// The mode the power source in use is set to. Despite its name, the setting holds all three:
/// 0 is Automatic, 1 Low and 2 High.
static NSNumber *PowerMode(void) {
    NSDictionary *sources = CFBridgingRelease(IOPMCopyActivePMPreferences());
    NSDictionary *settings = sources[(__bridge NSString *)IOPSGetProvidingPowerSourceType(NULL)];
    return settings[@"LowPowerMode"] ?: @0;
}

/// Acts only when the mode changes, so that between changes the shortcut has the last word.
static void FollowPowerMode(void) {
    NSNumber *mode = PowerMode();
    if ([mode isEqual:Stored()[@"mode"]]) return;
    Store(@"mode", mode);
    NSArray<NSDictionary *> *now = Lights();
    // Not IsLit: a light that automatic adjustment made too dim to see is still on.
    BOOL on = [[now valueForKeyPath:@"@max.brightness"] floatValue] > 0;
    BOOL low = mode.intValue == 1;
    if (low && on) TurnOff(now);
    if (!low && !on) TurnOn(now, YES);
}

void DKStartKeyboardLight(void) {
    FollowPowerMode();
    // The mode in use changes with its setting and with the charger, which has a setting of its own.
    int token;
    notify_register_dispatch(kPowerSettingsChanged, &token, dispatch_get_main_queue(), ^(int changed) { FollowPowerMode(); });
    notify_register_dispatch(kIOPSNotifyPowerSource, &token, dispatch_get_main_queue(), ^(int changed) { FollowPowerMode(); });
    [DKHotkey key:kVK_ANSI_T modifiers:controlKey | optionKey | cmdKey handler:^(BOOL pressed) { if (pressed) Toggle(); }];
}
