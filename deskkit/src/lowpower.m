// Owns the Low Power Mode shortcut: ctrl+option+cmd+b turns macOS's own mode on and off. The keyboard
// light (keyboardlight.m) and the animated wallpaper (/wallpaper) follow the mode by themselves.
#import <Carbon/Carbon.h>
#import <IOKit/ps/IOPowerSources.h>

#import "alert.h"
#import "features.h"
#import "hotkey.h"
#import "hud.h"

static void Toggle(void) {
    BOOL on = !NSProcessInfo.processInfo.lowPowerModeEnabled;
    // macOS keeps one setting for the battery and one for the charger; this is the one in use.
    BOOL battery = CFEqual(IOPSGetProvidingPowerSourceType(NULL), CFSTR(kIOPMBatteryPowerKey));
    // Only root may change it: scripts/install.sh allows this command without a password.
    [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/sudo"]
                                arguments:@[ @"-n", @"/usr/bin/pmset", battery ? @"-b" : @"-c", @"lowpowermode", on ? @"1" : @"0" ]
                                    error:nil
                       terminationHandler:^(NSTask *task) {
        BOOL worked = task.terminationStatus == 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (worked) DKShowHUD(on ? @"Low Power Mode on" : @"Low Power Mode off");
            else DKShowAlert(@"low power mode needs scripts/install.sh", 3);
        });
    }];
}

void DKStartLowPowerMode(void) {
    [DKHotkey key:kVK_ANSI_B modifiers:controlKey | optionKey | cmdKey handler:^(BOOL pressed) { if (pressed) Toggle(); }];
}
