// Owns terminal-only behaviour for Ghostty and Rex: cmd+q quits only after being held,
// cmd+v pastes a copied image as ctrl+v for Claude Code, and in Ghostty cmd+e terminates
// the focused terminal's process tree so it closes permanently instead of holding it on the
// undo stack (Rex handles cmd+e natively in init.lua). All follow the front app.
#import <AppKit/AppKit.h>
#import <errno.h>
#import <signal.h>
#import <stdlib.h>
#import <sys/sysctl.h>
#import <time.h>
#import <unistd.h>

#import "alert.h"
#import "features.h"
#import "hotkey.h"

static NSString *const kGhostty = @"com.mitchellh.ghostty";
static NSString *const kRex = @"com.superlogical.rex";
static const NSTimeInterval kQuitHoldSeconds = 0.35;

static BOOL IsManagedTerminal(NSString *_Nullable bundleIdentifier) {
    return [bundleIdentifier isEqualToString:kGhostty] || [bundleIdentifier isEqualToString:kRex];
}

#pragma mark Hold to quit

static DKHotkey *quitKey;
static NSTimer *quitTimer;
static NSString *quitBundle;

static void CancelQuit(void) {
    [quitTimer invalidate];
    quitTimer = nil;
    DKHideAlert();
}

// The shortcut exists only while Ghostty or Rex is in front, so cmd+q stays normal elsewhere.
static void FollowQuit(NSString *_Nullable bundleIdentifier) {
    if (bundleIdentifier) {
        if (![quitBundle isEqualToString:bundleIdentifier]) CancelQuit();
        quitBundle = bundleIdentifier;
        if (!quitKey) {
            quitKey = [DKHotkey key:kVK_ANSI_Q modifiers:cmdKey handler:^(BOOL pressed) {
                // Every press starts a new hold; a timer left from an earlier one would quit early.
                CancelQuit();
                if (!pressed) return;
                NSString *target = quitBundle;
                DKShowAlert(@"hold", kQuitHoldSeconds);
                quitTimer = [NSTimer scheduledTimerWithTimeInterval:kQuitHoldSeconds repeats:NO block:^(NSTimer *t) {
                    CancelQuit();
                    if (target)
                        [[NSRunningApplication runningApplicationsWithBundleIdentifier:target].firstObject terminate];
                }];
            }];
        }
    } else if (quitKey) {
        CancelQuit();
        quitBundle = nil;
        [quitKey unregister];
        quitKey = nil;
    }
}

#pragma mark Image paste

// Ghostty and Rex paste text only on cmd+v, while Claude Code reads an image from the
// clipboard on ctrl+v. So while either terminal is in front and the clipboard holds an image
// and no text, cmd+v goes on as ctrl+v. The tap sees key presses only while a managed
// terminal is in front, and lets every other one through untouched. A paste deskkit sends
// itself (paste.m) asks DKPasteModifier for its keystroke and needs no rewriting.

static CFMachPortRef pasteTap;
static BOOL terminalInFront;
/// The v key went down as ctrl+v, so its release is sent as ctrl+v too.
static BOOL rewriting;

BOOL DKPasteboardHoldsOnlyImage(NSPasteboard *pasteboard) {
    NSArray<NSPasteboardType> *types = pasteboard.types;
    if ([types containsObject:NSPasteboardTypeString]) return NO;
    if ([types containsObject:NSPasteboardTypePNG] || [types containsObject:NSPasteboardTypeTIFF]) return YES;
    return [pasteboard canReadObjectForClasses:@[ NSURL.class ] options:@{
        NSPasteboardURLReadingFileURLsOnlyKey : @YES,
        NSPasteboardURLReadingContentsConformToTypesKey : @[ @"public.image" ],
    }];
}

CGEventFlags DKPasteModifier(NSString *bundleIdentifier, NSPasteboard *pasteboard) {
    BOOL image = IsManagedTerminal(bundleIdentifier) && DKPasteboardHoldsOnlyImage(pasteboard);
    return image ? kCGEventFlagMaskControl : kCGEventFlagMaskCommand;
}

static CGEventRef RewritePaste(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *info) {
    // The system turns off a tap it thinks is too slow. The same report also follows FollowPaste
    // turning the tap off, even when it already was: turning it off again from here never ends.
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (terminalInFront) CGEventTapEnable(pasteTap, true);
        return event;
    }
    if (CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) != kVK_ANSI_V) return event;
    CGEventFlags flags = CGEventGetFlags(event);
    if (type == kCGEventKeyUp) {
        if (!rewriting) return event;
        rewriting = NO;
    } else {
        const CGEventFlags modifiers =
            kCGEventFlagMaskCommand | kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;
        rewriting = terminalInFront && (flags & modifiers) == kCGEventFlagMaskCommand &&
                    DKPasteboardHoldsOnlyImage(NSPasteboard.generalPasteboard);
        if (!rewriting) return event;
    }
    CGEventSetFlags(event, (flags & ~kCGEventFlagMaskCommand) | kCGEventFlagMaskControl);
    return event;
}

// Making the tap needs Accessibility; without it this is tried again on the next switch to
// Ghostty or Rex, or on a change of the permission.
static void FollowPaste(BOOL terminal) {
    terminalInFront = terminal;
    if (terminal && !pasteTap) {
        pasteTap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                    CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp), RewritePaste, NULL);
        if (!pasteTap) return;
        CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(NULL, pasteTap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
        CFRelease(source);
    }
    if (pasteTap) CGEventTapEnable(pasteTap, terminal);
}

#pragma mark Force close surface

static void SleepMS(long ms) {
    struct timespec ts = {ms / 1000, (ms % 1000) * 1000000L};
    nanosleep(&ts, NULL);
}

static struct kinfo_proc *SnapshotProcesses(size_t *outCount) {
    *outCount = 0;
    int mib[3] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL};
    for (int attempt = 0; attempt < 4; attempt++) {
        size_t size = 0;
        if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size == 0) return NULL;
        size += size / 8 + 4096;
        struct kinfo_proc *buf = malloc(size);
        if (!buf) return NULL;
        if (sysctl(mib, 3, buf, &size, NULL, 0) == 0) {
            *outCount = size / sizeof(struct kinfo_proc);
            return buf;
        }
        int err = errno;
        free(buf);
        if (err != ENOMEM) return NULL;
    }
    return NULL;
}

static BOOL ProcessIsAlive(pid_t pid) {
    if (pid <= 1) return NO;
    struct kinfo_proc kp;
    size_t size = sizeof(kp);
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    if (sysctl(mib, 4, &kp, &size, NULL, 0) != 0 || size == 0) return NO;
    return kp.kp_proc.p_stat != SZOMB;
}

static BOOL ContainsPID(const pid_t *list, size_t count, pid_t target) {
    for (size_t i = 0; i < count; i++) {
        if (list[i] == target) return YES;
    }
    return NO;
}

// Walks up to the direct child of Ghostty (e.g. /usr/bin/login) if Ghostty ever reports a
// deeper foreground process PID.
static pid_t ResolveGhosttySurfaceRoot(pid_t pid, pid_t ghosttyPID) {
    if (pid <= 1 || ghosttyPID <= 1 || pid == ghosttyPID) return pid;
    size_t n = 0;
    struct kinfo_proc *procs = SnapshotProcesses(&n);
    if (!procs) return pid;

    pid_t cur = pid;
    pid_t resolved = pid;
    for (int step = 0; step < 64 && cur > 1; step++) {
        pid_t ppid = 0;
        for (size_t i = 0; i < n; i++) {
            if (procs[i].kp_proc.p_pid == cur) {
                ppid = procs[i].kp_eproc.e_ppid;
                break;
            }
        }
        if (ppid == ghosttyPID) {
            resolved = cur;
            break;
        }
        if (ppid <= 1 || ppid == cur) break;
        cur = ppid;
    }
    free(procs);
    return resolved;
}

typedef struct {
    pid_t *pids;
    int *depths;
    size_t count;
    size_t cap;
    pid_t *pgids;
    size_t pgidCount;
    size_t pgidCap;
} DKSubtreeTargets;

static void FreeSubtreeTargets(DKSubtreeTargets *t) {
    free(t->pids);
    free(t->depths);
    free(t->pgids);
    *t = (DKSubtreeTargets){0};
}

static void AppendTargetPID(DKSubtreeTargets *t, pid_t pid, int depth) {
    if (ContainsPID(t->pids, t->count, pid)) return;
    if (t->count == t->cap) {
        size_t newCap = t->cap ? t->cap * 2 : 16;
        pid_t *np = realloc(t->pids, newCap * sizeof(pid_t));
        int *nd = realloc(t->depths, newCap * sizeof(int));
        if (!np || !nd) {
            if (np) t->pids = np;
            if (nd) t->depths = nd;
            return;
        }
        t->pids = np;
        t->depths = nd;
        t->cap = newCap;
    }
    t->pids[t->count] = pid;
    t->depths[t->count] = depth;
    t->count++;
}

static void AppendTargetPGID(DKSubtreeTargets *t, pid_t pgid) {
    if (ContainsPID(t->pgids, t->pgidCount, pgid)) return;
    if (t->pgidCount == t->pgidCap) {
        size_t newCap = t->pgidCap ? t->pgidCap * 2 : 8;
        pid_t *ng = realloc(t->pgids, newCap * sizeof(pid_t));
        if (!ng) return;
        t->pgids = ng;
        t->pgidCap = newCap;
    }
    t->pgids[t->pgidCount++] = pgid;
}

// Collects all user-owned non-zombie processes reachable from `rootPID` and any previously
// tracked target PIDs (so descendants reparented to launchd after a parent exits are never
// lost between signal phases). Traverses through root-owned wrappers such as /usr/bin/login.
static void MergeSubtreeTargets(DKSubtreeTargets *acc, pid_t rootPID) {
    size_t n = 0;
    struct kinfo_proc *procs = SnapshotProcesses(&n);
    if (!procs || n == 0) {
        free(procs);
        return;
    }

    // Build our own ancestor chain so we can never signal ourselves or an ancestor.
    pid_t selfAncestors[64];
    size_t selfAncCount = 0;
    pid_t cur = getpid();
    for (int step = 0; step < 64 && cur > 1; step++) {
        selfAncestors[selfAncCount++] = cur;
        pid_t ppid = 0;
        for (size_t i = 0; i < n; i++) {
            if (procs[i].kp_proc.p_pid == cur) {
                ppid = procs[i].kp_eproc.e_ppid;
                break;
            }
        }
        if (ppid <= 1 || ppid == cur) break;
        cur = ppid;
    }

    pid_t *treePIDs = calloc(n, sizeof(pid_t));
    int *treeDepths = calloc(n, sizeof(int));
    size_t *treeIdx = calloc(n, sizeof(size_t));
    size_t treeCount = 0;

    if (treePIDs && treeDepths && treeIdx) {
        // Seed BFS with rootPID (depth 0) and every previously known target still in procs[].
        for (size_t i = 0; i < n; i++) {
            pid_t p = procs[i].kp_proc.p_pid;
            if (p == rootPID) {
                treePIDs[treeCount] = p;
                treeDepths[treeCount] = 0;
                treeIdx[treeCount] = i;
                treeCount++;
                break;
            }
        }
        for (size_t k = 0; k < acc->count; k++) {
            pid_t known = acc->pids[k];
            if (ContainsPID(treePIDs, treeCount, known)) continue;
            for (size_t i = 0; i < n; i++) {
                if (procs[i].kp_proc.p_pid == known) {
                    treePIDs[treeCount] = known;
                    treeDepths[treeCount] = acc->depths[k];
                    treeIdx[treeCount] = i;
                    treeCount++;
                    break;
                }
            }
        }
        for (size_t q = 0; q < treeCount; q++) {
            pid_t parent = treePIDs[q];
            int nextDepth = treeDepths[q] + 1;
            for (size_t i = 0; i < n; i++) {
                pid_t p = procs[i].kp_proc.p_pid;
                if (p <= 1 || procs[i].kp_eproc.e_ppid != parent) continue;
                if (ContainsPID(selfAncestors, selfAncCount, p)) continue;
                if (ContainsPID(treePIDs, treeCount, p)) continue;
                treePIDs[treeCount] = p;
                treeDepths[treeCount] = nextDepth;
                treeIdx[treeCount] = i;
                treeCount++;
            }
        }
    }

    uid_t myUID = getuid();
    pid_t myPgrp = getpgrp();
    for (size_t i = 0; i < treeCount; i++) {
        const struct kinfo_proc *kp = &procs[treeIdx[i]];
        pid_t p = kp->kp_proc.p_pid;
        if (kp->kp_proc.p_stat == SZOMB) continue;
        if (kp->kp_eproc.e_ucred.cr_uid != myUID) continue;
        if (ContainsPID(selfAncestors, selfAncCount, p)) continue;
        AppendTargetPID(acc, p, treeDepths[i]);

        pid_t pg = kp->kp_eproc.e_pgid;
        if (pg > 1 && pg != myPgrp &&
            !ContainsPID(selfAncestors, selfAncCount, pg) &&
            ContainsPID(treePIDs, treeCount, pg)) {
            AppendTargetPGID(acc, pg);
        }
    }

    free(treePIDs);
    free(treeDepths);
    free(treeIdx);
    free(procs);
}

static void SignalTargets(const DKSubtreeTargets *t, int sig, int minDepth) {
    int maxDepth = -1;
    for (size_t i = 0; i < t->count; i++) {
        if (t->depths[i] > maxDepth) maxDepth = t->depths[i];
    }
    // Deepest descendants first so child jobs exit before their parent shell/wrapper.
    for (int d = maxDepth; d >= minDepth; d--) {
        for (size_t i = 0; i < t->count; i++) {
            if (t->depths[i] != d) continue;
            pid_t p = t->pids[i];
            if (!ProcessIsAlive(p)) continue;
            kill(p, sig);
            if (sig == SIGHUP) kill(p, SIGCONT);
        }
    }
    if (minDepth == 0) {
        for (size_t i = 0; i < t->pgidCount; i++) {
            kill(-t->pgids[i], sig);
            if (sig == SIGHUP) kill(-t->pgids[i], SIGCONT);
        }
    }
}

static BOOL AnyTargetAlive(const DKSubtreeTargets *t) {
    for (size_t i = 0; i < t->count; i++) {
        if (ProcessIsAlive(t->pids[i])) return YES;
    }
    return NO;
}

static BOOL WaitForTargetsExit(const DKSubtreeTargets *t, int maxSteps) {
    for (int step = 0; step < maxSteps; step++) {
        if (!AnyTargetAlive(t)) return YES;
        SleepMS(10);
    }
    return !AnyTargetAlive(t);
}

BOOL DKTerminateProcessTree(pid_t rootPID) {
    if (rootPID <= 1 || rootPID == getpid()) return NO;

    DKSubtreeTargets t = {0};
    MergeSubtreeTargets(&t, rootPID);
    if (t.count == 0) {
        FreeSubtreeTargets(&t);
        return NO;
    }

    SignalTargets(&t, SIGHUP, 0);
    if (WaitForTargetsExit(&t, 15)) {
        FreeSubtreeTargets(&t);
        return YES;
    }

    // Re-scan to include any children spawned during SIGHUP without losing reparented targets.
    MergeSubtreeTargets(&t, rootPID);
    SignalTargets(&t, SIGTERM, 0);
    if (WaitForTargetsExit(&t, 25)) {
        FreeSubtreeTargets(&t);
        return YES;
    }

    MergeSubtreeTargets(&t, rootPID);

    // Kill deeper live children first so a wrapper (such as ttyhints) can notice EOF and clean up.
    int minLiveDepth = -1;
    int maxLiveDepth = -1;
    for (size_t i = 0; i < t.count; i++) {
        if (!ProcessIsAlive(t.pids[i])) continue;
        if (minLiveDepth < 0 || t.depths[i] < minLiveDepth) minLiveDepth = t.depths[i];
        if (t.depths[i] > maxLiveDepth) maxLiveDepth = t.depths[i];
    }
    if (minLiveDepth >= 0 && maxLiveDepth > minLiveDepth) {
        SignalTargets(&t, SIGKILL, minLiveDepth + 1);
        if (WaitForTargetsExit(&t, 4)) {
            FreeSubtreeTargets(&t);
            return YES;
        }
    }

    SignalTargets(&t, SIGKILL, 0);
    BOOL done = WaitForTargetsExit(&t, 10);
    FreeSubtreeTargets(&t);
    return done;
}

static pid_t FocusedGhosttyTerminalPID(void) {
    static NSString *const kScript =
        @"tell application \"Ghostty\"\n"
         "  with timeout of 2 seconds\n"
         "    try\n"
         "      return pid of focused terminal of selected tab of front window\n"
         "    on error\n"
         "      return 0\n"
         "    end try\n"
         "  end timeout\n"
         "end tell";
    NSDictionary *error = nil;
    NSAppleEventDescriptor *result = [[[NSAppleScript alloc] initWithSource:kScript] executeAndReturnError:&error];
    if (!result) {
        fprintf(stderr, "deskkit: cannot query Ghostty terminal: %s\n",
                [error[NSAppleScriptErrorMessage] UTF8String] ?: "unknown error");
        return 0;
    }
    return (pid_t)result.int32Value;
}

static DKHotkey *forceCloseKey;
static dispatch_queue_t forceCloseQueue;
static pid_t forceClosingPID;

static void FollowForceClose(BOOL ghostty) {
    if (ghostty && !forceCloseKey) {
        forceCloseKey = [DKHotkey key:kVK_ANSI_E modifiers:cmdKey handler:^(BOOL pressed) {
            if (!pressed) return;
            pid_t reported = FocusedGhosttyTerminalPID();
            if (reported <= 1) return;
            NSRunningApplication *app = [NSRunningApplication runningApplicationsWithBundleIdentifier:kGhostty].firstObject;
            pid_t ghosttyPID = app ? app.processIdentifier : 0;
            pid_t rootPID = ResolveGhosttySurfaceRoot(reported, ghosttyPID);
            if (rootPID <= 1 || rootPID == ghosttyPID || rootPID == forceClosingPID) return;
            forceClosingPID = rootPID;
            if (!forceCloseQueue) {
                forceCloseQueue = dispatch_queue_create("local.deskkit.ghostty-close", DISPATCH_QUEUE_SERIAL);
            }
            dispatch_async(forceCloseQueue, ^{
                DKTerminateProcessTree(rootPID);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (forceClosingPID == rootPID) forceClosingPID = 0;
                });
            });
        }];
    } else if (!ghostty && forceCloseKey) {
        [forceCloseKey unregister];
        forceCloseKey = nil;
    }
}

#pragma mark Following the front app

static void Follow(NSRunningApplication *front) {
    NSString *bundleID = front.bundleIdentifier;
    BOOL ghostty = [bundleID isEqualToString:kGhostty];
    BOOL terminal = IsManagedTerminal(bundleID);
    FollowQuit(terminal ? bundleID : nil);
    FollowPaste(terminal);
    FollowForceClose(ghostty);
}

static void AccessibilityChanged(CFNotificationCenterRef center, void *observer, CFNotificationName name,
                                 const void *object, CFDictionaryRef info) {
    // The new permission applies a moment after the notification.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(),
                   ^{ Follow(NSWorkspace.sharedWorkspace.frontmostApplication); });
}

void DKStartGhostty(void) {
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidActivateApplicationNotification
                                                                object:nil
                                                                 queue:nil
                                                            usingBlock:^(NSNotification *note) {
        Follow(note.userInfo[NSWorkspaceApplicationKey]);
    }];
    CFNotificationCenterAddObserver(CFNotificationCenterGetDistributedCenter(), NULL, AccessibilityChanged,
                                    CFSTR("com.apple.accessibility.api"), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    Follow(NSWorkspace.sharedWorkspace.frontmostApplication);
}
