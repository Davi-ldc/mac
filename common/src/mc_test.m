// Headless self-test runner, assertion failure propagation, run-loop helpers, and fixture writers.
#ifndef MC_RELEASE

#import "mc_test.h"
#import "mc_mem.h"

#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    const char *name;
    MCTestFunc fn;
    MCTestKind kind;
} MCTestEntry;

static MCTestEntry *gTests = NULL;
static size_t gTestCount = 0;
static size_t gTestCap = 0;
static NSString *gRootDirectory = nil;
static NSString * const kMCTestFailureException = @"MCTestFailureException";
static uint64_t gTempDirSeq = 0;

void MCRegisterTest(const char *name, MCTestFunc fn, MCTestKind kind) {
    if (!name || !fn) return;
    if (gTestCount == gTestCap) {
        size_t nextCap = gTestCap ? gTestCap * 2u : 32u;
        MCTestEntry *grown = (MCTestEntry *)realloc(gTests, nextCap * sizeof(MCTestEntry));
        if (!grown) return;
        gTests = grown;
        gTestCap = nextCap;
    }
    gTests[gTestCount++] = (MCTestEntry){ name, fn, kind };
}

void MCFailTest(const char *file, int line, NSString *message) {
    NSString *base = file ? [[NSString stringWithUTF8String:file] lastPathComponent] : @"<unknown>";
    NSString *reason = [NSString stringWithFormat:@"%@:%d: %@", base, line, message ?: @"assertion failed"];
    @throw [NSException exceptionWithName:kMCTestFailureException reason:reason userInfo:nil];
}

double MCTestMonotonicMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

void MCTestPrintFootprint(const char *label) {
    printf("[mem] %s: %.1f MB\n", label ? label : "footprint", MCPhysicalFootprintMB());
    fflush(stdout);
}

NSString *MCTestRootDirectory(void) {
    return gRootDirectory;
}

NSURL *MCTestMakeTempDir(NSString *prefix) {
    gTempDirSeq++;
    NSString *folderName = [NSString stringWithFormat:@"mc-test-%@-%d-%llu",
                            prefix.length ? prefix : @"tmp", getpid(), (unsigned long long)gTempDirSeq];
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:folderName]
                            isDirectory:YES];
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    [NSFileManager.defaultManager createDirectoryAtURL:url
                           withIntermediateDirectories:YES
                                            attributes:nil
                                                 error:nil];
    return url;
}

void MCTestRemoveTempDir(NSURL *dirURL) {
    if (!dirURL) return;
    [NSFileManager.defaultManager removeItemAtURL:dirURL error:nil];
}

void MCTestPumpRunLoop(NSTimeInterval seconds) {
    if (seconds <= 0.0) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.0, true);
        return;
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false);
}

BOOL MCTestWaitUntil(NSTimeInterval timeoutSeconds, BOOL (^predicate)(void)) {
    if (!predicate) return NO;
    if (predicate()) return YES;
    double deadlineMs = MCTestMonotonicMs() + MAX(0.0, timeoutSeconds) * 1000.0;
    while (MCTestMonotonicMs() < deadlineMs) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
        if (predicate()) return YES;
    }
    return predicate();
}

NSEvent *MCTestMakeKeyEvent(NSString *chars,
                            NSString *charsIgnoringModifiers,
                            NSEventModifierFlags modifiers,
                            unsigned short keyCode) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown
                            location:NSZeroPoint
                       modifierFlags:modifiers
                           timestamp:0.0
                        windowNumber:0
                             context:nil
                          characters:chars ?: @""
         charactersIgnoringModifiers:charsIgnoringModifiers ?: (chars ?: @"")
                           isARepeat:NO
                             keyCode:keyCode];
}

BOOL MCTestWriteSampleJPEG(NSString *path, int width, int height, uint8_t r, uint8_t g, uint8_t b) {
    if (!path.length || width <= 0 || height <= 0) return NO;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)width, (size_t)height, 8, (size_t)width * 4u,
                                             cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NO;

    CGContextSetRGBFillColor(ctx, (CGFloat)r / 255.0, (CGFloat)g / 255.0, (CGFloat)b / 255.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0.0, 0.0, (CGFloat)width, (CGFloat)height));
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!img) return NO;

    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                 CFSTR("public.jpeg"),
                                                                 1,
                                                                 NULL);
    if (!dest) {
        CGImageRelease(img);
        return NO;
    }
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(img);
    return ok;
}

static int MCCompareTestEntries(const void *a, const void *b) {
    const MCTestEntry *ta = (const MCTestEntry *)a;
    const MCTestEntry *tb = (const MCTestEntry *)b;
    return strcmp(ta->name, tb->name);
}

static BOOL MCTestMatchesFilters(const char *name, NSArray<NSString *> *filters) {
    if (!filters.count) return YES;
    NSString *nsName = [NSString stringWithUTF8String:name];
    for (NSString *f in filters) {
        if (!f.length) continue;
        if ([nsName rangeOfString:f options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

int MCRunSelfTests(NSString *rootDir,
                   NSArray<NSString *> *args,
                   const MCTestHooks *hooks) {
    @autoreleasepool {
        gRootDirectory = [rootDir copy];

        BOOL includeSlow = NO;
        NSMutableArray<NSString *> *filters = [NSMutableArray array];
        for (NSString *arg in args) {
            if ([arg isEqualToString:@"--slow"]) {
                includeSlow = YES;
            } else if (arg.length && ![arg hasPrefix:@"--"]) {
                [filters addObject:arg];
            }
        }

        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyProhibited];

        // One-time AppKit/WindowServer warmup so individual tests measure app work rather than cold dyld init.
        @autoreleasepool {
            NSWindow *warm = [[NSWindow alloc] initWithContentRect:NSMakeRect(0.0, 0.0, 64.0, 64.0)
                                                         styleMask:NSWindowStyleMaskTitled
                                                           backing:NSBackingStoreBuffered
                                                             defer:NO];
            warm.releasedWhenClosed = NO;
            [warm orderOut:nil];
        }

        if (gTestCount > 1) {
            qsort(gTests, gTestCount, sizeof(MCTestEntry), MCCompareTestEntries);
        }

        if (hooks && hooks->beforeAll) {
            hooks->beforeAll();
        }

        NSUInteger ran = 0;
        NSUInteger passed = 0;
        NSUInteger failed = 0;
        double peakMB = MCPhysicalFootprintMB();
        double suiteStart = MCTestMonotonicMs();

        for (size_t i = 0; i < gTestCount; i++) {
            MCTestEntry entry = gTests[i];
            if (entry.kind == MCTestKindSlow && !includeSlow && filters.count == 0) {
                continue;
            }
            if (!MCTestMatchesFilters(entry.name, filters)) {
                continue;
            }

            ran++;
            double t0 = MCTestMonotonicMs();
            BOOL ok = YES;
            NSString *errReason = nil;

            @autoreleasepool {
                @try {
                    if (hooks && hooks->beforeEach) {
                        hooks->beforeEach();
                    }
                    entry.fn();
                } @catch (NSException *ex) {
                    ok = NO;
                    errReason = ex.reason ?: ex.name;
                } @finally {
                    if (hooks && hooks->afterEach) {
                        hooks->afterEach();
                    }
                }
            }

            double elapsed = MCTestMonotonicMs() - t0;
            double ramMB = MCPhysicalFootprintMB();
            if (ramMB > peakMB) peakMB = ramMB;

            if (ok) {
                passed++;
                printf("[PASS] %s (%.2f ms, %.1f MB)\n", entry.name, elapsed, ramMB);
            } else {
                failed++;
                printf("[FAIL] %s (%.2f ms, %.1f MB): %s\n",
                       entry.name, elapsed, ramMB, errReason.UTF8String);
            }
            fflush(stdout);
        }

        if (hooks && hooks->afterAll) {
            hooks->afterAll();
        }

        double totalMs = MCTestMonotonicMs() - suiteStart;
        printf("\n[selftest] %lu/%lu passed, %lu failed in %.2f ms (peak_ram=%.1f MB)\n",
               (unsigned long)passed, (unsigned long)ran, (unsigned long)failed, totalMs, peakMB);
        fflush(stdout);
        return (failed == 0 && ran > 0) ? 0 : 1;
    }
}

#else
extern int mc_test_release_build_stub(void);
#endif
