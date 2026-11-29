// Entry point supporting --selftest/--memory/--bench in non-release builds and 3-stage local-first GUI boot.
#import <AppKit/AppKit.h>

#include <signal.h>

#import "app/app.h"
#import "data/db.h"

#ifndef MC_RELEASE
extern int WARunSelfTests(NSString * _Nullable rootDir, NSArray<NSString *> *filters);
extern int WARunMemoryBenchmark(void);
extern int WARunPerfBenchmarks(void);
#endif

int main(int argc, const char *argv[]) {
    signal(SIGPIPE, SIG_IGN);
    @autoreleasepool {
#ifndef MC_RELEASE
        if (argc >= 2) {
            NSString *mode = [NSString stringWithUTF8String:argv[1]];
            if ([mode isEqualToString:@"--selftest"]) {
                NSString *rootDir = (argc >= 3) ? [NSString stringWithUTF8String:argv[2]] : nil;
                NSMutableArray<NSString *> *filters = [NSMutableArray new];
                for (int i = 3; i < argc; i++) {
                    NSString *f = [NSString stringWithUTF8String:argv[i]];
                    if (f.length) [filters addObject:f];
                }
                return WARunSelfTests(rootDir, filters);
            }
            if ([mode isEqualToString:@"--memory"]) {
                return WARunMemoryBenchmark();
            }
            if ([mode isEqualToString:@"--bench"]) {
                return WARunPerfBenchmarks();
            }
        }
#endif

        // T0 (Pre-AppKit): begin opening SQLite WAL + loading top 50 chats & KV before AppKit initializes.
        WABootPreload *preload = [WABootPreload startAsyncPreloadWithDatabaseURL:WADatabase.defaultDatabaseURL];

        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];

        WAAppDelegate *delegate = [[WAAppDelegate alloc] initWithBootPreload:preload];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
