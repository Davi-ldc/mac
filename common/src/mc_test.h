// Lightweight headless self-test harness with constructor auto-registration and RAM reporting.
#ifndef MC_RELEASE

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (*MCTestFunc)(void);

typedef NS_ENUM(int, MCTestKind) {
    MCTestKindFast = 0,
    MCTestKindSlow = 1,
};

typedef struct {
    void (* _Nullable beforeAll)(void);
    void (* _Nullable beforeEach)(void);
    void (* _Nullable afterEach)(void);
    void (* _Nullable afterAll)(void);
} MCTestHooks;

void MCRegisterTest(const char *name, MCTestFunc fn, MCTestKind kind);
void MCFailTest(const char *file, int line, NSString *message);

/// Runs registered tests matching `args` (substring filters; pass "--slow" to include slow tests).
/// Returns 0 when all matched tests pass, 1 on any failure or when zero tests matched.
int MCRunSelfTests(NSString * _Nullable rootDir,
                   NSArray<NSString *> * _Nullable args,
                   const MCTestHooks * _Nullable hooks);

NSString * _Nullable MCTestRootDirectory(void);
NSURL *MCTestMakeTempDir(NSString *prefix);
void MCTestRemoveTempDir(NSURL * _Nullable dirURL);
void MCTestPumpRunLoop(NSTimeInterval seconds);
BOOL MCTestWaitUntil(NSTimeInterval timeoutSeconds, BOOL (^predicate)(void));
double MCTestMonotonicMs(void);
void MCTestPrintFootprint(const char *label);
NSEvent *MCTestMakeKeyEvent(NSString *chars,
                            NSString * _Nullable charsIgnoringModifiers,
                            NSEventModifierFlags modifiers,
                            unsigned short keyCode);
BOOL MCTestWriteSampleJPEG(NSString *path, int width, int height, uint8_t r, uint8_t g, uint8_t b);

#define MC_TEST(TestName) \
    static void MCTestImpl_##TestName(void); \
    __attribute__((constructor)) static void MCRegister_##TestName(void) { \
        MCRegisterTest(#TestName, MCTestImpl_##TestName, MCTestKindFast); \
    } \
    static void MCTestImpl_##TestName(void)

#define MC_SLOW_TEST(TestName) \
    static void MCTestImpl_##TestName(void); \
    __attribute__((constructor)) static void MCRegister_##TestName(void) { \
        MCRegisterTest(#TestName, MCTestImpl_##TestName, MCTestKindSlow); \
    } \
    static void MCTestImpl_##TestName(void)

#define MCExpect(cond, ...) do { \
    if (!(cond)) { \
        MCFailTest(__FILE__, __LINE__, [NSString stringWithFormat:__VA_ARGS__]); \
    } \
} while (0)

#define MCExpectEqualInt(actual, expected) do { \
    long long _mc_act = (long long)(actual); \
    long long _mc_exp = (long long)(expected); \
    if (_mc_act != _mc_exp) { \
        MCFailTest(__FILE__, __LINE__, \
                   [NSString stringWithFormat:@"Expected %lld == %lld (%s == %s)", \
                    _mc_act, _mc_exp, #actual, #expected]); \
    } \
} while (0)

#define MCExpectEqualStr(actual, expected) do { \
    NSString *_mc_act = (actual); \
    NSString *_mc_exp = (expected); \
    BOOL _mc_same = (_mc_act == _mc_exp) || (_mc_act && _mc_exp && [_mc_act isEqualToString:_mc_exp]); \
    if (!_mc_same) { \
        MCFailTest(__FILE__, __LINE__, \
                   [NSString stringWithFormat:@"Expected \"%@\" == \"%@\" (%s == %s)", \
                    _mc_act ?: @"(nil)", _mc_exp ?: @"(nil)", #actual, #expected]); \
    } \
} while (0)

NS_ASSUME_NONNULL_END

#endif
