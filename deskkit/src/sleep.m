// Owns the sleep shortcut: ctrl+option+cmd with the right shift sleeps the Mac at once. This
// Mac runs with `pmset disablesleep 1`, so that work goes on with the lid closed, and that
// setting also refuses a sleep that is asked for: it is lifted for the sleep and put back.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

#import "alert.h"
#import "features.h"

// The two `sudo` commands are the ones scripts/install.sh allows without a password.
static NSString *const kPmset = @"/usr/bin/pmset";

static int Run(NSString *path, NSArray<NSString *> *arguments) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:path];
    task.arguments = arguments;
    if (![task launchAndReturnError:nil]) return -1;
    [task waitUntilExit];
    return task.terminationStatus;
}

static BOOL SetSleepDisabled(BOOL disabled) {
    return Run(@"/usr/bin/sudo", @[ @"-n", kPmset, @"-a", @"disablesleep", disabled ? @"1" : @"0" ]) == 0;
}

/// The setting was lifted for a sleep and goes back on at the wake.
static BOOL lifted;

static void SleepNow(void) {
    NSDictionary *settings = CFBridgingRelease(CFPreferencesCopyValue(CFSTR("SystemPowerSettings"), CFSTR("com.apple.PowerManagement"),
                                                                      kCFPreferencesAnyUser, kCFPreferencesCurrentHost));
    if ([settings[@"SleepDisabled"] boolValue] || lifted) {
        if (!lifted && !SetSleepDisabled(NO)) {
            fprintf(stderr, "deskkit: cannot sleep: no sudo rule for pmset (scripts/install.sh adds it)\n");
            return DKShowAlert(@"sleep needs scripts/install.sh", 3);
        }
        lifted = YES;
    }
    Run(kPmset, @[ @"sleepnow" ]);
}

void DKStartSleepShortcut(void) {
    // A shortcut of modifiers alone is not one Carbon registers, and only the key code of the
    // change tells the right shift from the left.
    [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged handler:^(NSEvent *event) {
        const NSEventModifierFlags modifiers = NSEventModifierFlagControl | NSEventModifierFlagOption |
                                               NSEventModifierFlagCommand | NSEventModifierFlagShift;
        if (event.keyCode == kVK_RightShift && (event.modifierFlags & modifiers) == modifiers) SleepNow();
    }];
    // Put back at the wake and not on a timer: back before the Mac is asleep, it calls the sleep off.
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:nil
                                                            usingBlock:^(NSNotification *note) {
        if (lifted && SetSleepDisabled(YES)) lifted = NO;
    }];
}
