// Physical footprint probes, post-CA malloc pressure relief, reusable timer, and reclaim lifecycle.
#import "mc_mem.h"

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#include <libproc.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <objc/message.h>
#include <os/lock.h>
#include <stdatomic.h>

#pragma mark - Footprint & Utility Queue

uint64_t MCPhysicalFootprintBytes(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    return (kr == KERN_SUCCESS) ? (uint64_t)info.phys_footprint : 0;
}

uint64_t MCChildFootprintBytes(pid_t pid) {
    if (pid <= 0) return 0;
    struct rusage_info_v4 ri;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ri) != 0) {
        return 0;
    }
    return ri.ri_phys_footprint;
}

dispatch_queue_t MCUtilityQueue(void) {
    static dispatch_queue_t queue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        attr = dispatch_queue_attr_make_with_autorelease_frequency(
            attr, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
        queue = dispatch_queue_create("local.mac-common.utility", attr);
    });
    return queue;
}

#pragma mark - Malloc Pressure Relief

static atomic_bool gReliefObserverArmed = false;
static atomic_bool gReliefWorkPending = false;

void MCRelieveMallocPressureNow(void) {
    malloc_zone_pressure_relief(NULL, 0);
}

static void MCArmReliefObserverOnMain(void) {
    // Core Animation commits at BeforeWaiting order 2000000; run at 2500000 so freed layer
    // backing buffers are already unreferenced before returning heap pages to the OS.
    CFRunLoopObserverRef observer = CFRunLoopObserverCreateWithHandler(
        kCFAllocatorDefault,
        kCFRunLoopBeforeWaiting,
        false,
        2500000,
        ^(CFRunLoopObserverRef obs, CFRunLoopActivity activity) {
            (void)activity;
            atomic_store(&gReliefObserverArmed, false);
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), obs, kCFRunLoopCommonModes);
            if (!atomic_exchange(&gReliefWorkPending, true)) {
                dispatch_async(MCUtilityQueue(), ^{
                    atomic_store(&gReliefWorkPending, false);
                    MCRelieveMallocPressureNow();
                });
            }
        });
    if (!observer) {
        atomic_store(&gReliefObserverArmed, false);
        return;
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
    CFRelease(observer);
}

void MCRelieveMallocPressureAfterCommit(void) {
    if (atomic_exchange(&gReliefObserverArmed, true)) {
        return;
    }
    if (NSThread.isMainThread) {
        MCArmReliefObserverOnMain();
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            MCArmReliefObserverOnMain();
        });
    }
}

#pragma mark - View Layer Reclaim Helpers

BOOL MCViewIsGlassSurface(NSView *view) {
    if (!view) return NO;
    if ([view isKindOfClass:[NSVisualEffectView class]]) {
        return YES;
    }
    NSString *clsName = NSStringFromClass(view.class);
    return [clsName containsString:@"Glass"] || [clsName containsString:@"Backdrop"];
}

static BOOL MCViewIsPrivateGlassInternal(NSView *view) {
    NSString *clsName = NSStringFromClass(view.class);
    return [clsName hasPrefix:@"_NS"] ||
           [clsName hasPrefix:@"_CA"] ||
           [clsName containsString:@"Hosting"] ||
           [clsName containsString:@"Backdrop"];
}

/// If `view` exposes an `NSView *contentView` property (e.g. NSGlassEffectView), writes it to
/// `*outContentView` and returns YES so callers never descend into private glass backdrop subviews.
static BOOL MCTryGetGlassContentView(NSView *view, NSView * _Nullable *outContentView) {
    SEL contentSel = NSSelectorFromString(@"contentView");
    if (![view respondsToSelector:contentSel]) return NO;
    NSMethodSignature *sig = [view methodSignatureForSelector:contentSel];
    if (!sig || sig.numberOfArguments != 2 || !sig.methodReturnType || sig.methodReturnType[0] != '@') {
        return NO;
    }
    id cv = ((id (*)(id, SEL))objc_msgSend)(view, contentSel);
    *outContentView = [cv isKindOfClass:[NSView class]] ? (NSView *)cv : nil;
    return YES;
}

void MCClearLayerContentsRecursively(NSView *view) {
    if (!view) return;

    if (MCViewIsGlassSurface(view)) {
        NSView *contentView = nil;
        if (MCTryGetGlassContentView(view, &contentView)) {
            if (contentView) {
                MCClearLayerContentsRecursively(contentView);
            }
            return;
        }
        NSArray<NSView *> *subviews = [view.subviews copy];
        for (NSView *sub in subviews) {
            if (!MCViewIsPrivateGlassInternal(sub)) {
                MCClearLayerContentsRecursively(sub);
            }
        }
        return;
    }

    // Only clear backing stores on MCDrawnView subclasses; never stomp AppKit/Glass/scroller/text layers.
    SEL clearSel = NSSelectorFromString(@"mcClearBackingStore");
    if ([view respondsToSelector:clearSel]) {
        ((void (*)(id, SEL))objc_msgSend)(view, clearSel);
    }

    NSArray<NSView *> *subviews = [view.subviews copy];
    for (NSView *sub in subviews) {
        if (!MCViewIsPrivateGlassInternal(sub)) {
            MCClearLayerContentsRecursively(sub);
        }
    }
}

void MCMarkNeedsDisplayRecursively(NSView *view) {
    if (!view || view.hidden) return;

    if (MCViewIsGlassSurface(view)) {
        NSView *contentView = nil;
        if (MCTryGetGlassContentView(view, &contentView)) {
            if (contentView) {
                MCMarkNeedsDisplayRecursively(contentView);
            }
            return;
        }
        NSArray<NSView *> *subviews = [view.subviews copy];
        for (NSView *sub in subviews) {
            if (!MCViewIsPrivateGlassInternal(sub)) {
                MCMarkNeedsDisplayRecursively(sub);
            }
        }
        return;
    }

    view.needsDisplay = YES;
    NSArray<NSView *> *subviews = [view.subviews copy];
    for (NSView *sub in subviews) {
        if (!MCViewIsPrivateGlassInternal(sub)) {
            MCMarkNeedsDisplayRecursively(sub);
        }
    }
}

#pragma mark - MCCoalescedTimer

@implementation MCCoalescedTimer {
    os_unfair_lock _lock;
    dispatch_source_t _timer;
    uint64_t _leewayNs;
    uint64_t _generation;
    BOOL _scheduled;
    BOOL _invalidated;
    dispatch_block_t _handler;
}

- (instancetype)initWithQueue:(dispatch_queue_t)queue
                       leeway:(NSTimeInterval)leeway
                      handler:(dispatch_block_t)handler {
    if (!(self = [super init])) return nil;
    _lock = OS_UNFAIR_LOCK_INIT;
    _handler = [handler copy];
    double clampedLeeway = leeway > 0.0 ? leeway : 0.01;
    _leewayNs = (uint64_t)(clampedLeeway * (double)NSEC_PER_SEC);

    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue ?: dispatch_get_main_queue());
    dispatch_source_set_timer(_timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, _leewayNs);

    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        dispatch_block_t block = nil;
        os_unfair_lock_lock(&s->_lock);
        if (!s->_invalidated && s->_scheduled) {
            s->_scheduled = NO;
            s->_generation++;
            dispatch_source_set_timer(s->_timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, s->_leewayNs);
            block = s->_handler;
        }
        os_unfair_lock_unlock(&s->_lock);
        if (block) {
            block();
        }
    });

    // Always keep the source resumed with DISPATCH_TIME_FOREVER; never dispatch_suspend.
    dispatch_resume(_timer);
    return self;
}

- (instancetype)initWithQueue:(dispatch_queue_t)queue handler:(dispatch_block_t)handler {
    return [self initWithQueue:queue leeway:0.05 handler:handler];
}

- (void)dealloc {
    [self invalidate];
}

- (BOOL)isScheduled {
    os_unfair_lock_lock(&_lock);
    BOOL s = _scheduled && !_invalidated;
    os_unfair_lock_unlock(&_lock);
    return s;
}

- (void)_armLockedWithDelay:(NSTimeInterval)delay {
    int64_t deltaNs = delay > 0.0 ? (int64_t)(delay * (double)NSEC_PER_SEC) : 0;
    dispatch_time_t start = dispatch_time(DISPATCH_TIME_NOW, deltaNs);
    _scheduled = YES;
    _generation++;
    dispatch_source_set_timer(_timer, start, DISPATCH_TIME_FOREVER, _leewayNs);
}

- (void)scheduleAfter:(NSTimeInterval)delay {
    os_unfair_lock_lock(&_lock);
    if (!_invalidated && _timer) {
        [self _armLockedWithDelay:delay];
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)scheduleIfIdleAfter:(NSTimeInterval)delay {
    os_unfair_lock_lock(&_lock);
    if (!_invalidated && _timer && !_scheduled) {
        [self _armLockedWithDelay:delay];
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)cancel {
    os_unfair_lock_lock(&_lock);
    if (!_invalidated && _timer) {
        _scheduled = NO;
        _generation++;
        dispatch_source_set_timer(_timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, _leewayNs);
    }
    os_unfair_lock_unlock(&_lock);
}

- (void)invalidate {
    os_unfair_lock_lock(&_lock);
    if (_invalidated) {
        os_unfair_lock_unlock(&_lock);
        return;
    }
    _invalidated = YES;
    _scheduled = NO;
    _generation++;
    dispatch_source_t timer = _timer;
    _timer = nil;
    _handler = nil;
    os_unfair_lock_unlock(&_lock);

    if (timer) {
        dispatch_source_cancel(timer);
    }
}

@end

#pragma mark - MCMemoryReclaimCoordinator

@implementation MCMemoryReclaimCoordinator {
    dispatch_source_t _pressureSource;
    MCCoalescedTimer *_debounceTimer;
    __weak NSWindow *_window;
    BOOL _reclaimed;
    BOOL _invalidated;
}

- (instancetype)initWithOnReclaim:(void (^)(MCReclaimLevel level))onReclaim {
    if (!(self = [super init])) return nil;
    _debounceSeconds = 5.0;
    _onReclaim = [onReclaim copy];

    __weak typeof(self) weakSelf = self;
    _debounceTimer = [[MCCoalescedTimer alloc] initWithQueue:dispatch_get_main_queue()
                                                      leeway:0.25
                                                     handler:^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s->_invalidated) return;
        if (![s _windowIsVisible]) {
            [s triggerReclaim:MCReclaimLevelSoft];
        }
    }];

    _pressureSource = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_MEMORYPRESSURE,
        0,
        DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL,
        dispatch_get_main_queue());
    dispatch_source_set_event_handler(_pressureSource, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s->_invalidated || !s->_pressureSource) return;
        unsigned long flags = dispatch_source_get_data(s->_pressureSource);
        if (flags & DISPATCH_MEMORYPRESSURE_CRITICAL) {
            [s triggerReclaim:MCReclaimLevelCritical];
        } else if (flags & DISPATCH_MEMORYPRESSURE_WARN) {
            [s triggerReclaim:MCReclaimLevelSoft];
        }
    });
    dispatch_resume(_pressureSource);

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self
           selector:@selector(_appDidHide:)
               name:NSApplicationDidHideNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(_appDidUnhide:)
               name:NSApplicationDidUnhideNotification
             object:nil];

    return self;
}

- (instancetype)init {
    return [self initWithOnReclaim:nil];
}

- (void)dealloc {
    [self invalidate];
}

- (BOOL)isReclaimed {
    return _reclaimed;
}

- (BOOL)_windowIsVisible {
    NSWindow *win = _window;
    if (!win) return NO;
    if (NSApp && NSApp.hidden) return NO;
    if (win.miniaturized || !win.visible) return NO;
    return (win.occlusionState & NSWindowOcclusionStateVisible) != 0;
}

- (void)_detachWindowObserversOnly {
    NSWindow *oldWin = _window;
    if (!oldWin) return;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc removeObserver:self name:NSWindowDidChangeOcclusionStateNotification object:oldWin];
    [nc removeObserver:self name:NSWindowDidMiniaturizeNotification object:oldWin];
    [nc removeObserver:self name:NSWindowDidDeminiaturizeNotification object:oldWin];
    _window = nil;
}

- (void)attachWindow:(NSWindow *)window {
    if (_invalidated) return;
    [self _detachWindowObserversOnly];
    if (!window) return;

    _window = window;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self
           selector:@selector(_windowOcclusionDidChange:)
               name:NSWindowDidChangeOcclusionStateNotification
             object:window];
    [nc addObserver:self
           selector:@selector(_windowDidMiniaturize:)
               name:NSWindowDidMiniaturizeNotification
             object:window];
    [nc addObserver:self
           selector:@selector(_windowDidDeminiaturize:)
               name:NSWindowDidDeminiaturizeNotification
             object:window];
}

- (void)detachWindow {
    [self _detachWindowObserversOnly];
}

- (void)_scheduleSoftReclaim {
    if (_invalidated) return;
    NSTimeInterval delay = _debounceSeconds > 0.0 ? _debounceSeconds : 0.0;
    [_debounceTimer scheduleIfIdleAfter:delay];
}

- (void)_handleWindowRestored {
    if (_invalidated) return;
    [_debounceTimer cancel];
    if (_reclaimed) {
        _reclaimed = NO;
        void (^restore)(void) = _onRestore;
        if (restore) {
            restore();
        }
        NSWindow *win = _window;
        if (win.contentView) {
            MCMarkNeedsDisplayRecursively(win.contentView);
        }
    }
}

- (void)_appDidHide:(NSNotification *)note {
    [self _scheduleSoftReclaim];
}

- (void)_appDidUnhide:(NSNotification *)note {
    if ([self _windowIsVisible] || !_window) {
        [self _handleWindowRestored];
    }
}

- (void)_windowOcclusionDidChange:(NSNotification *)note {
    NSWindow *win = _window;
    if (!win) return;
    if ((win.occlusionState & NSWindowOcclusionStateVisible) == 0) {
        [self _scheduleSoftReclaim];
    } else if (!win.miniaturized && !(NSApp && NSApp.hidden)) {
        [self _handleWindowRestored];
    }
}

- (void)_windowDidMiniaturize:(NSNotification *)note {
    [self _scheduleSoftReclaim];
}

- (void)_windowDidDeminiaturize:(NSNotification *)note {
    [self _handleWindowRestored];
}

- (void)triggerReclaim:(MCReclaimLevel)level {
    if (_invalidated) return;
    [_debounceTimer cancel];

    NSWindow *win = _window;
    if (win && ![self _windowIsVisible]) {
        MCClearLayerContentsRecursively(win.contentView);
        _reclaimed = YES;
    }

    void (^callback)(MCReclaimLevel) = _onReclaim;
    if (callback) {
        callback(level);
    }

    if (level == MCReclaimLevelCritical) {
        dispatch_async(MCUtilityQueue(), ^{
            MCRelieveMallocPressureNow();
        });
    } else {
        MCRelieveMallocPressureAfterCommit();
    }
}

- (void)invalidate {
    if (_invalidated) return;
    _invalidated = YES;

    [NSNotificationCenter.defaultCenter removeObserver:self];
    _window = nil;
    _onReclaim = nil;
    _onRestore = nil;

    [_debounceTimer invalidate];
    _debounceTimer = nil;

    if (_pressureSource) {
        dispatch_source_cancel(_pressureSource);
        _pressureSource = nil;
    }
}

@end
