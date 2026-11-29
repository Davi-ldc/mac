// Memory (--memory: ObjC UI + real wa-core child footprint) and latency (--bench) benchmarks.
#ifndef MC_RELEASE

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#import "data/db.h"
#import "data/model.h"
#import "data/store.h"
#import "data/sync.h"
#import "mc_image.h"
#import "mc_mem.h"
#import "mc_test.h"
#import "media/audio_ptt.h"
#import "mock_sync.h"
#import "ui/shell.h"
#import "ui/text.h"

#pragma mark - Helpers

static int WACompareDoubles(const void *a, const void *b) {
    double da = *(const double *)a;
    double db = *(const double *)b;
    return (da > db) - (da < db);
}

static double WAMedianDouble(double *values, size_t count) {
    if (count == 0) return 0.0;
    qsort(values, count, sizeof(double), WACompareDoubles);
    if (count % 2 == 1) return values[count / 2];
    return 0.5 * (values[count / 2 - 1] + values[count / 2]);
}

static void WASeedSyntheticDatabase(NSURL *dbURL, NSUInteger chatCount, NSUInteger totalMessages) {
    @autoreleasepool {
        WADatabase *db = [WADatabase databaseAtURL:dbURL];
        if (!db) return;

        NSMutableArray<WAChat *> *chats = [NSMutableArray arrayWithCapacity:chatCount];
        const int64_t baseTs = 1760000000000LL;
        for (NSUInteger i = 0; i < chatCount; i++) {
            BOOL isGroup = (i % 7 == 0);
            NSString *jid = isGroup
                ? [NSString stringWithFormat:@"1203630%06lu@g.us", (unsigned long)i]
                : [NSString stringWithFormat:@"1555%07lu@s.whatsapp.net", (unsigned long)i];
            NSString *name = [NSString stringWithFormat:@"%@ %03lu", isGroup ? @"Team" : @"Contact", (unsigned long)i];
            BOOL pinned = (i < 3);
            BOOL muted = (i % 9 == 0);
            BOOL archived = (i >= chatCount - 20);
            NSInteger unread = (!archived && i % 5 == 0) ? (NSInteger)(1 + (i % 4)) : 0;
            int64_t ts = baseTs + (int64_t)(chatCount - i) * 60000LL;
            [chats addObject:WATestMakeChat(jid, name, isGroup, ts, unread, pinned, muted, archived, nil)];
        }
        [db upsertChats:chats];

        static NSString *const kWords[] = {
            @"quarterly", @"roadmap", @"café", @"São Paulo", @"invoice",
            @"architecture", @"deployment", @"espresso", @"performance", @"native"
        };
        const NSUInteger wordCount = sizeof(kWords) / sizeof(kWords[0]);

        NSMutableArray<WAMessage *> *batch = [NSMutableArray arrayWithCapacity:1000];
        for (NSUInteger m = 0; m < totalMessages; m++) {
            // Concentrate 200 messages in chat 0 (active chat) and distribute the rest across all chats.
            NSUInteger chatIdx = (m < 200) ? 0 : (m % chatCount);
            NSString *chatJID = chats[chatIdx].jid;
            NSString *keyword = kWords[m % wordCount];
            NSString *body = (m == 4242)
                ? @"Special quantum_benchmark_needle for FTS5 latency verification in São Paulo"
                : [NSString stringWithFormat:@"Synthetic message #%lu discussing %@ update with details.",
                   (unsigned long)m, keyword];
            [batch addObject:WATestMakeMessage([NSString stringWithFormat:@"bm-%06lu", (unsigned long)m],
                                               chatJID,
                                               (m % 2 == 0),
                                               baseTs + (int64_t)m * 1000LL,
                                               body,
                                               WAMessageStatusRead)];
            if (batch.count >= 1000) {
                [db upsertMessages:batch isHistorySync:YES];
                [batch removeAllObjects];
            }
        }
        if (batch.count > 0) {
            [db upsertMessages:batch isHistorySync:YES];
        }

        [db setKV:chats[0].jid forKey:@"last_active_chat_jid"];
        [db checkpointTruncate];
        [db close];
    }
}

static NSString * _Nullable WALocateCoreHelperPath(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *bundled = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/wa-core"];
    if ([fm isExecutableFileAtPath:bundled]) return bundled;

    NSString *execDir = NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent;
    NSString *sibling = [[execDir stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Helpers/wa-core"];
    if ([fm isExecutableFileAtPath:sibling]) return sibling;

    NSString *devLocal = @"build/wa-core";
    if ([fm isExecutableFileAtPath:devLocal]) return devLocal;
    return nil;
}

static void WADrainAndRelieveMalloc(void) {
    [CATransaction flush];
    MCTestPumpRunLoop(0.05);
    dispatch_sync(MCUtilityQueue(), ^{});
    MCRelieveMallocPressureNow();
}

@interface WABenchCoalesceObserver : NSObject <WAChangeObserver>
@property (nonatomic) NSUInteger count;
@end

@implementation WABenchCoalesceObserver
- (void)storeChanged:(WAChange *)change {
    (void)change;
    _count++;
}
@end

#pragma mark - --memory Benchmark

int WARunMemoryBenchmark(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyProhibited];

        // Part 1: Seed 500 chats / 10,000 messages in an isolated autoreleasepool, then release seed memory.
        NSURL *dir = MCTestMakeTempDir(@"memory-bench");
        NSURL *dbURL = [dir URLByAppendingPathComponent:@"bench.sqlite"];
        WASeedSyntheticDatabase(dbURL, 500, 10000);
        WADrainAndRelieveMalloc();

        double baselineMB = MCPhysicalFootprintMB();

        double tBootStart = MCTestMonotonicMs();
        WADatabase *db = [WADatabase databaseAtURL:dbURL];
        WAStore *store = [[WAStore alloc] initWithDatabase:db];
        double sqliteLoadMs = MCTestMonotonicMs() - tBootStart;

        WAMockProtocolClient *mock = [[WAMockProtocolClient alloc] initWithStore:store];
        // Pass nil audioPlayer matching production lazy audio launch.
        WAShell *shell = [[WAShell alloc] initWithStore:store protocolClient:mock audioPlayer:nil];
        [shell ensureWindow];
        [shell.window setFrame:NSMakeRect(0.0, 0.0, 1120.0, 740.0) display:NO];
        [shell.window.contentView layoutSubtreeIfNeeded];
        [shell.window.contentView displayIfNeeded];
        [CATransaction flush];
        double firstFrameMs = MCTestMonotonicMs() - tBootStart;

        MCTestPumpRunLoop(0.05);
        double openRamMB = MCPhysicalFootprintMB();

        // Release all views/window and measure closed idle ObjC footprint.
        [shell closeWindowReleasingViews];
        WADrainAndRelieveMalloc();
        double closedRamMB = MCPhysicalFootprintMB();

        shell = nil;
        mock = nil;
        store = nil;
        [db close];
        db = nil;
        MCTestRemoveTempDir(dir);

        // Part 2: Real wa-core child process footprint measurement (open & post-trim).
        NSString *helperPath = WALocateCoreHelperPath();
        BOOL measuredCore = NO;
        double coreOpenMB = 0.0;
        double coreTrimmedMB = 0.0;

        if (helperPath.length) {
            NSURL *coreDir = MCTestMakeTempDir(@"memory-core");
            @autoreleasepool {
                WAStore *coreStore = [[WAStore alloc] initWithDatabase:nil];
                WASyncBridge *bridge = [[WASyncBridge alloc] initWithStore:coreStore];
                bridge.helperPath = helperPath;
                [bridge startWithDataDirectory:coreDir.path];

                BOOL started = MCTestWaitUntil(2.5, ^BOOL {
                    if (bridge.corePID <= 0 || !bridge.isRunning) return NO;
                    NSString *devDB = [coreDir.path stringByAppendingPathComponent:@"wa-device.sqlite"];
                    return [NSFileManager.defaultManager fileExistsAtPath:devDB] ||
                           coreStore.connectionState == WAConnectionQR ||
                           coreStore.connectionState == WAConnectionDisconnected;
                });

                if (started && bridge.corePID > 0) {
                    // Brief settle so Go runtime + sqlstore + whatsmeow finish start initialization.
                    MCTestPumpRunLoop(0.45);
                    pid_t pid = bridge.corePID;
                    if (pid > 0) {
                        coreOpenMB = MCChildFootprintMB(pid);
                        [bridge trimMemory];
                        MCTestPumpRunLoop(0.40);
                        coreTrimmedMB = MCChildFootprintMB(pid);
                        measuredCore = (coreOpenMB > 0.0);
                    }
                }
                [bridge stopAndWaitWithTimeout:2.0];
            }
            MCTestRemoveTempDir(coreDir);
        }

        double combinedOpenMB = openRamMB + coreOpenMB;
        double combinedClosedMB = closedRamMB + coreTrimmedMB;

        printf("\n=== WhatsApp Native Memory Benchmark (500 chats / 10,000 msgs) ===\n");
        printf("[objc] baseline=%.1f MB  sqlite_load=%.2f ms  first_frame=%.2f ms (<100 ms)\n",
               baselineMB, sqliteLoadMs, firstFrameMs);
        printf("[objc] open_ram=%.1f MB (<45 MB)  closed_ram=%.1f MB (<22 MB)\n",
               openRamMB, closedRamMB);
        if (measuredCore) {
            printf("[core] wa-core_open=%.1f MB  wa-core_trimmed=%.1f MB  (helper=%s)\n",
                   coreOpenMB, coreTrimmedMB, helperPath.UTF8String);
            printf("[total] combined_open=%.1f MB  combined_closed=%.1f MB\n",
                   combinedOpenMB, combinedClosedMB);
        } else {
            printf("[core] wa-core not available or failed to report footprint (helper=%s)\n",
                   helperPath ? helperPath.UTF8String : "(not found)");
        }
        fflush(stdout);

        BOOL ok = (firstFrameMs < 100.0) &&
                  (openRamMB < 45.0) &&
                  (closedRamMB < 22.0) &&
                  (!helperPath.length || measuredCore);
        printf("[memory] %s\n", ok ? "PASS" : "FAIL");
        fflush(stdout);
        return ok ? 0 : 1;
    }
}

#pragma mark - --bench Latency Benchmarks

int WARunPerfBenchmarks(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyProhibited];

        NSURL *dir = MCTestMakeTempDir(@"perf-bench");
        NSURL *dbURL = [dir URLByAppendingPathComponent:@"perf.sqlite"];
        WASeedSyntheticDatabase(dbURL, 500, 10000);

        WADatabase *db = [WADatabase databaseAtURL:dbURL];
        WAStore *store = [[WAStore alloc] initWithDatabase:db];

        // 1. FTS5 10k-message search latency (median over 25 runs, budget < 5 ms)
        enum { kFTSRuns = 25, kFilterRuns = 50 };
        double ftsSamples[kFTSRuns];
        NSUInteger lastFTSCount = 0;
        NSArray<NSString *> *ftsQueries = @[ @"quantum_benchmark_needle", @"sao paulo", @"cafe", @"architecture", @"roadmap" ];
        for (NSUInteger i = 0; i < kFTSRuns; i++) {
            NSString *q = ftsQueries[i % ftsQueries.count];
            double t0 = MCTestMonotonicMs();
            NSArray<WASearchHit *> *hits = [store searchMessagesFTS:q limit:30];
            ftsSamples[i] = MCTestMonotonicMs() - t0;
            lastFTSCount = hits.count;
        }
        double ftsMedianMs = WAMedianDouble(ftsSamples, kFTSRuns);

        // 2. 500-chat filter latency (median over 50 runs, budget < 1 ms)
        double filterSamples[kFilterRuns];
        NSUInteger lastFilterCount = 0;
        NSArray<NSString *> *chatQueries = @[ @"Contact 04", @"Team 0", @"Contact 25", @"Team 14", @"Contact 00" ];
        for (NSUInteger i = 0; i < kFilterRuns; i++) {
            NSString *q = chatQueries[i % chatQueries.count];
            double t0 = MCTestMonotonicMs();
            NSArray<WAChat *> *found = [store filteredChatsForFilter:WAChatFilterAll query:q];
            filterSamples[i] = MCTestMonotonicMs() - t0;
            lastFilterCount = found.count;
        }
        double filterMedianMs = WAMedianDouble(filterSamples, kFilterRuns);

        // 3. CoreText cold & cached measurement throughput (500 messages)
        NSMutableArray<WAMessage *> *ctMsgs = [NSMutableArray arrayWithCapacity:500];
        for (NSUInteger i = 0; i < 500; i++) {
            NSString *txt = (i % 5 == 0)
                ? [NSString stringWithFormat:@"Multi-line benchmark message #%lu covering native CoreText line wrapping, paragraph height, and inline timestamp placement.", (unsigned long)i]
                : [NSString stringWithFormat:@"Short message #%lu", (unsigned long)i];
            [ctMsgs addObject:WATestMakeMessage([NSString stringWithFormat:@"ct-b-%lu", (unsigned long)i],
                                                @"15550000000@s.whatsapp.net",
                                                (i % 2 == 0),
                                                1760000000000LL + (int64_t)i * 1000LL,
                                                txt,
                                                WAMessageStatusRead)];
        }
        WATextMeasureEngine *engine = [WATextMeasureEngine sharedEngine];
        [engine invalidateCache];

        double tCold0 = MCTestMonotonicMs();
        for (WAMessage *m in ctMsgs) {
            (void)[engine measureMessage:m maxRowWidth:680.0 showDateHeader:NO showSenderName:NO];
        }
        double ctColdMs = MCTestMonotonicMs() - tCold0;

        double tWarm0 = MCTestMonotonicMs();
        for (WAMessage *m in ctMsgs) {
            (void)[engine measureMessage:m maxRowWidth:680.0 showDateHeader:NO showSenderName:NO];
        }
        double ctWarmMs = MCTestMonotonicMs() - tWarm0;

        // 4. 1,000 presence update coalescing
        WABenchCoalesceObserver *obs = [WABenchCoalesceObserver new];
        [store addObserver:obs];
        WAFlushStoreChanges();
        obs.count = 0;

        NSString *pJID = store.chats.firstObject.jid ?: @"15550000000@s.whatsapp.net";
        double tPres0 = MCTestMonotonicMs();
        for (NSUInteger i = 0; i < 1000; i++) {
            [store setPresence:(i % 2 == 0 ? @"typing..." : nil) forChatJID:pJID];
        }
        WAFlushStoreChanges();
        double presenceMs = MCTestMonotonicMs() - tPres0;
        [store removeObserver:obs];

        [engine invalidateCache];
        [db close];
        MCTestRemoveTempDir(dir);

        printf("\n=== WhatsApp Native Latency Benchmarks ===\n");
        printf("[bench] fts5_10k_median:     %.3f ms (<5.0 ms, hits=%lu)\n",
               ftsMedianMs, (unsigned long)lastFTSCount);
        printf("[bench] filter_500_median:   %.3f ms (<1.0 ms, hits=%lu)\n",
               filterMedianMs, (unsigned long)lastFilterCount);
        printf("[bench] coretext_500_cold:   %.3f ms (%.0f msgs/s)\n",
               ctColdMs, ctColdMs > 0.0 ? (500.0 * 1000.0 / ctColdMs) : 0.0);
        printf("[bench] coretext_500_cached: %.3f ms (%.0f msgs/s)\n",
               ctWarmMs, ctWarmMs > 0.0 ? (500.0 * 1000.0 / ctWarmMs) : 0.0);
        printf("[bench] presence_1000_coal:  %.3f ms (deliveries=%lu)\n",
               presenceMs, (unsigned long)obs.count);
        fflush(stdout);

        BOOL ok = (ftsMedianMs < 5.0) &&
                  (filterMedianMs < 1.0) &&
                  (obs.count == 1);
        printf("[bench] %s\n", ok ? "PASS" : "FAIL");
        fflush(stdout);
        return ok ? 0 : 1;
    }
}

#endif
