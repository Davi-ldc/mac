#import "TPRootViewController.h"

#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#import <time.h>

#import "filter/TPFilterScripts.h"
#import "filter/TPNavigationPolicy.h"
#import "pause/TPPauseController.h"
#import "pause/TPPauseOverlayViewController.h"
#import "tracker/TPStatsViewController.h"
#import "tracker/TPUsageStore.h"

static NSString *const kTPSelfUsernameDefaultsKey = @"tempo.selfUsername";
static NSString *const kTPSelfUsernameManualKey = @"tempo.selfUsernameManual";
static NSString *const kTPMessageHandlerName = @"tempo";
static NSString *const kTPContentRuleListID = @"tempo.ig.blocker.v2";

// Breaks the strong retain cycle WKUserContentController creates on script message handlers.
@interface TPWeakScriptMessageHandler : NSObject <WKScriptMessageHandler>
@property (nonatomic, weak) id<WKScriptMessageHandler> target;
@end

@implementation TPWeakScriptMessageHandler

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
    [self.target userContentController:userContentController didReceiveScriptMessage:message];
}

@end

// WebKit exposes no public API to hide WKContentView's Safari form toolbar (^ / v / checkmark).
// Replacing -inputAccessoryView once on WKContentView survives process swaps and never touches native fields.
static UIView * _Nullable TPNilInputAccessoryView(id self, SEL _cmd) {
    return nil;
}

static void TPDisableWebViewInputAccessory(WKWebView *webView) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class contentViewClass = nil;
        for (UIView *subview in webView.scrollView.subviews) {
            Class cls = [subview class];
            if ([NSStringFromClass(cls) hasPrefix:@"WKContent"]) {
                contentViewClass = cls;
                break;
            }
        }
        if (!contentViewClass) {
            contentViewClass = NSClassFromString(@"WKContentView");
        }
        if (!contentViewClass) {
            return;
        }
        Method m = class_getInstanceMethod(contentViewClass, @selector(inputAccessoryView));
        if (m) {
            class_replaceMethod(contentViewClass,
                                @selector(inputAccessoryView),
                                (IMP)TPNilInputAccessoryView,
                                method_getTypeEncoding(m));
        }
    });
}

static NSString *TPFormatPillTime(int64_t totalSeconds) {
    int64_t mins = totalSeconds / 60;
    if (mins < 60) {
        return [NSString stringWithFormat:@"%lldm", (long long)mins];
    }
    int64_t hrs = mins / 60;
    int64_t rem = mins % 60;
    return [NSString stringWithFormat:@"%lldh%02lld", (long long)hrs, (long long)rem];
}

@interface TPRootViewController () <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, TPPauseControllerDelegate>
@end

@implementation TPRootViewController {
    TPUsageStore *_usageStore;
    TPPauseController *_pauseController;
    TPNavigationPolicy *_policy;

    WKWebView *_webView;
    WKUserContentController *_contentController;
    WKContentRuleList *_contentRuleList;

    UIButton *_backButton;
    UIButton *_usageButton;
    UIButton *_pauseButton;

    dispatch_source_t _uiTimer;
    BOOL _sceneActive;
    BOOL _kvoAttached;
    BOOL _initialLoadStarted;
    BOOL _lastSyncedPaused;
    BOOL _selfUsernameManual;
    BOOL _needsReloadOnActive;
    uint64_t _lastProcessRecoveryNsec;

    NSString *_lastUsageTitle;
    NSString *_lastPauseTitle;
    BOOL _lastPauseStyledActive;
}

- (void)dealloc {
    [self stopUITimer];
    [_contentController removeScriptMessageHandlerForName:kTPMessageHandlerName];
    if (_kvoAttached) {
        [_webView removeObserver:self forKeyPath:@"canGoBack"];
        _kvoAttached = NO;
    }
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    _usageStore = [[TPUsageStore alloc] initWithPath:[TPUsageStore defaultDatabasePath]];
    _pauseController = [[TPPauseController alloc] init];
    _pauseController.delegate = self;

    _policy = [[TPNavigationPolicy alloc] init];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    _policy.selfUsername = [defaults stringForKey:kTPSelfUsernameDefaultsKey];
    _selfUsernameManual = [defaults boolForKey:kTPSelfUsernameManualKey] && _policy.selfUsername.length > 0;

    [self setupTopBarAndWebView];
    [self refreshBarControls];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(didReceiveMemoryWarningNotification)
                                               name:UIApplicationDidReceiveMemoryWarningNotification
                                             object:nil];

    // Attach cached or compiled WebKit Content Blocker rules before starting the initial load.
    [self loadContentRuleListAndStart];
}

- (void)setupTopBarAndWebView {
    UIView *topBar = [[UIView alloc] init];
    topBar.backgroundColor = UIColor.systemBackgroundColor;
    topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:topBar];

    UIView *hairline = [[UIView alloc] init];
    hairline.backgroundColor = UIColor.separatorColor;
    hairline.translatesAutoresizingMaskIntoConstraints = NO;
    [topBar addSubview:hairline];

    _backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_backButton setImage:[UIImage systemImageNamed:@"chevron.left"] forState:UIControlStateNormal];
    _backButton.tintColor = UIColor.labelColor;
    _backButton.hidden = YES;
    _backButton.accessibilityLabel = @"Voltar";
    _backButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_backButton addTarget:self action:@selector(backTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *searchButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [searchButton setImage:[UIImage systemImageNamed:@"magnifyingglass"] forState:UIControlStateNormal];
    searchButton.tintColor = UIColor.labelColor;
    searchButton.accessibilityLabel = @"Pesquisar";
    searchButton.translatesAutoresizingMaskIntoConstraints = NO;
    [searchButton addTarget:self action:@selector(searchTapped) forControlEvents:UIControlEventTouchUpInside];

    _usageButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _usageButton.tintColor = UIColor.labelColor;
    _usageButton.backgroundColor = UIColor.secondarySystemFillColor;
    _usageButton.layer.cornerRadius = 13;
    _usageButton.layer.cornerCurve = kCACornerCurveContinuous;
    UIButtonConfiguration *usageCfg = [UIButtonConfiguration plainButtonConfiguration];
    usageCfg.image = [UIImage systemImageNamed:@"clock"
                             withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIFontWeightSemibold]];
    usageCfg.imagePadding = 5;
    usageCfg.contentInsets = NSDirectionalEdgeInsetsMake(4, 10, 4, 10);
    usageCfg.baseForegroundColor = UIColor.labelColor;
    usageCfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *inAttrs) {
        NSMutableDictionary *out = [inAttrs mutableCopy];
        out[NSFontAttributeName] = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
        return out;
    };
    _usageButton.configuration = usageCfg;
    _usageButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_usageButton addTarget:self action:@selector(usageTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *leftStack = [[UIStackView alloc] initWithArrangedSubviews:@[_backButton, searchButton, _usageButton]];
    leftStack.axis = UILayoutConstraintAxisHorizontal;
    leftStack.alignment = UIStackViewAlignmentCenter;
    leftStack.spacing = 8;
    leftStack.translatesAutoresizingMaskIntoConstraints = NO;
    [topBar addSubview:leftStack];

    _pauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _pauseButton.layer.cornerRadius = 13;
    _pauseButton.layer.cornerCurve = kCACornerCurveContinuous;
    _pauseButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_pauseButton addTarget:self action:@selector(pauseTapped) forControlEvents:UIControlEventTouchUpInside];
    [topBar addSubview:_pauseButton];

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    cfg.websiteDataStore = WKWebsiteDataStore.defaultDataStore;
    cfg.allowsInlineMediaPlayback = YES;
    // Block silent autoplay so hidden feeds/reels never spin up video decoders on battery.
    cfg.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;

    _contentController = [[WKUserContentController alloc] init];
    [self installUserScripts];

    TPWeakScriptMessageHandler *weakHandler = [[TPWeakScriptMessageHandler alloc] init];
    weakHandler.target = self;
    [_contentController addScriptMessageHandler:weakHandler name:kTPMessageHandlerName];
    cfg.userContentController = _contentController;

    _webView = [[WKWebView alloc] initWithFrame:CGRectZero configuration:cfg];
    TPDisableWebViewInputAccessory(_webView);
    _webView.navigationDelegate = self;
    _webView.UIDelegate = self;
    _webView.allowsBackForwardNavigationGestures = YES;
    _webView.backgroundColor = UIColor.systemBackgroundColor;
    _webView.scrollView.backgroundColor = UIColor.systemBackgroundColor;
    _webView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_webView];

    [_webView addObserver:self forKeyPath:@"canGoBack" options:NSKeyValueObservingOptionNew context:nil];
    _kvoAttached = YES;

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    CGFloat onePx = 1.0 / UIScreen.mainScreen.scale;
    [NSLayoutConstraint activateConstraints:@[
        [topBar.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [topBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [topBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [topBar.heightAnchor constraintEqualToConstant:40],

        [leftStack.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor constant:12],
        [leftStack.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [_backButton.widthAnchor constraintEqualToConstant:28],
        [_backButton.heightAnchor constraintEqualToConstant:28],
        [searchButton.widthAnchor constraintEqualToConstant:28],
        [searchButton.heightAnchor constraintEqualToConstant:28],

        [_pauseButton.trailingAnchor constraintEqualToAnchor:topBar.trailingAnchor constant:-12],
        [_pauseButton.centerYAnchor constraintEqualToAnchor:topBar.centerYAnchor],
        [_pauseButton.heightAnchor constraintEqualToConstant:26],

        [hairline.leadingAnchor constraintEqualToAnchor:topBar.leadingAnchor],
        [hairline.trailingAnchor constraintEqualToAnchor:topBar.trailingAnchor],
        [hairline.bottomAnchor constraintEqualToAnchor:topBar.bottomAnchor],
        [hairline.heightAnchor constraintEqualToConstant:onePx],

        [_webView.topAnchor constraintEqualToAnchor:topBar.bottomAnchor],
        [_webView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_webView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_webView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (void)installUserScripts {
    if (!_contentController) {
        return;
    }
    // Keep documentStart script seeded with live native state so full document loads never
    // prematurely redirect during an active 5-minute pause or an authorized DM Reel.
    [_contentController removeAllUserScripts];
    NSString *scriptSrc = [TPFilterScripts documentStartScriptWithPaused:_policy.isPaused
                                                            selfUsername:_policy.selfUsername
                                                           allowedReelID:_policy.allowedReelID
                                                       allowedStoryOwner:_policy.allowedStoryOwner
                                                  allowProfileHighlights:_policy.allowProfileHighlights
                                                              originPath:_policy.originPath];
    WKUserScript *userScript = [[WKUserScript alloc] initWithSource:scriptSrc
                                                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                   forMainFrameOnly:YES];
    [_contentController addUserScript:userScript];
}

- (void)startInitialNavigationIfNeeded {
    if (_initialLoadStarted) {
        return;
    }
    _initialLoadStarted = YES;
    [_webView loadRequest:[NSURLRequest requestWithURL:[TPNavigationPolicy initialURL]]];
}

- (void)loadContentRuleListAndStart {
    __weak typeof(self) weakSelf = self;
    WKContentRuleListStore *store = WKContentRuleListStore.defaultStore;
    [store lookUpContentRuleListForIdentifier:kTPContentRuleListID
                            completionHandler:^(WKContentRuleList * _Nullable list, NSError * _Nullable lookupError) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (list != nil && lookupError == nil) {
            strongSelf->_contentRuleList = list;
            [strongSelf syncContentRuleList];
            [strongSelf startInitialNavigationIfNeeded];
            return;
        }
        [store compileContentRuleListForIdentifier:kTPContentRuleListID
                            encodedContentRuleList:[TPFilterScripts contentRuleListJSON]
                                 completionHandler:^(WKContentRuleList * _Nullable compiled, NSError * _Nullable compileError) {
            __strong typeof(weakSelf) innerSelf = weakSelf;
            if (!innerSelf) {
                return;
            }
            if (compiled != nil && compileError == nil) {
                innerSelf->_contentRuleList = compiled;
                [innerSelf syncContentRuleList];
            }
            [innerSelf startInitialNavigationIfNeeded];
        }];
    }];
}

- (void)syncContentRuleList {
    if (!_contentRuleList || !_contentController) {
        return;
    }
    if (_pauseController.isPaused) {
        [_contentController removeContentRuleList:_contentRuleList];
    } else {
        [_contentController addContentRuleList:_contentRuleList];
    }
}

- (void)syncWebFilterStateWithReloadOnPause:(BOOL)reloadOnPause {
    BOOL paused = _pauseController.isPaused;
    _policy.paused = paused;
    [self syncContentRuleList];
    [self installUserScripts];

    if (paused && reloadOnPause && [TPNavigationPolicy isInstagramHost:_webView.URL.host]) {
        NSString *p = (_webView.URL.path ?: @"/").lowercaseString;
        if ([p isEqualToString:@"/"] || [p isEqualToString:@"/explore"] || [p isEqualToString:@"/explore/"]) {
            [_webView reload];
            return;
        }
    }

    NSString *js = [TPFilterScripts stateUpdateScriptWithPaused:_policy.isPaused
                                                   selfUsername:_policy.selfUsername
                                                  allowedReelID:_policy.allowedReelID
                                              allowedStoryOwner:_policy.allowedStoryOwner
                                         allowProfileHighlights:_policy.allowProfileHighlights
                                                     originPath:_policy.originPath];
    __weak typeof(self) weakSelf = self;
    [_webView evaluateJavaScript:js completionHandler:^(id _Nullable result, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        BOOL acked = (error == nil && [result isKindOfClass:[NSNumber class]] && [(NSNumber *)result boolValue]);
        if (!acked && !strongSelf->_policy.isPaused &&
            [TPNavigationPolicy isInstagramHost:strongSelf->_webView.URL.host] &&
            ![TPNavigationPolicy isAuthPath:strongSelf->_webView.URL.path ?: @"/"]) {
            [strongSelf->_webView reload];
        }
    }];
}

#pragma mark - Scene Lifecycle

- (void)handleSceneDidBecomeActive {
    _sceneActive = YES;
    // checkPauseExpiration notifies pauseControllerDidChangeState: if it expired.
    [_pauseController checkPauseExpiration];
    [_usageStore beginSessionPaused:_pauseController.isPaused];
    [self refreshBarControls];
    [self scheduleUITimer];

    if (_needsReloadOnActive) {
        _needsReloadOnActive = NO;
        [_webView reload];
    }
}

- (void)handleSceneWillResignActive {
    _sceneActive = NO;
    [self stopUITimer];
    [_pauseController handleAppDidResignActive];
    [_usageStore endSession];
}

- (void)handleSceneDidEnterBackground {
    // Active segment is already flushed on resign-active; avoid unconditional WAL checkpoint overhead.
}

- (void)didReceiveMemoryWarningNotification {
    [_usageStore checkpoint];
}

#pragma mark - UI Timer (1/min focused, 1Hz only during 5-min pause, 0 in background)

- (void)stopUITimer {
    if (_uiTimer) {
        dispatch_source_cancel(_uiTimer);
        _uiTimer = nil;
    }
}

- (void)scheduleUITimer {
    [self stopUITimer];
    if (!_sceneActive) {
        return;
    }
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (_pauseController.isPaused) {
        dispatch_source_set_timer(timer,
                                  dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                                  (uint64_t)(1 * NSEC_PER_SEC),
                                  (uint64_t)(100 * NSEC_PER_MSEC));
    } else {
        // Align to next whole minute so focused mode wakes the CPU at most once per minute.
        int64_t todaySec = _usageStore ? [_usageStore todayTotalSeconds] : 0;
        int64_t secsToNextMin = 60 - (todaySec % 60);
        if (secsToNextMin <= 0) {
            secsToNextMin = 60;
        }
        dispatch_source_set_timer(timer,
                                  dispatch_time(DISPATCH_TIME_NOW, secsToNextMin * (int64_t)NSEC_PER_SEC),
                                  (uint64_t)(60 * NSEC_PER_SEC),
                                  (uint64_t)(2 * NSEC_PER_SEC));
    }
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        [weakSelf handleUITimerTick];
    });
    _uiTimer = timer;
    dispatch_resume(timer);
}

- (void)handleUITimerTick {
    if (_pauseController.isPaused) {
        [_pauseController checkPauseExpiration];
    } else {
        // Persist once per minute on the existing wakeup so an abrupt kill never drops a long session.
        [_usageStore flushActiveSegment];
    }
    [self refreshBarControls];
}

- (void)refreshBarControls {
    NSString *usageTitle = _usageStore ? TPFormatPillTime([_usageStore todayTotalSeconds]) : @"—";
    if (![usageTitle isEqualToString:_lastUsageTitle]) {
        _lastUsageTitle = [usageTitle copy];
        UIButtonConfiguration *usageCfg = _usageButton.configuration;
        usageCfg.title = usageTitle;
        _usageButton.configuration = usageCfg;
    }

    BOOL paused = _pauseController.isPaused;
    NSString *pauseTitle;
    if (paused) {
        NSInteger rem = [_pauseController remainingPauseSeconds];
        pauseTitle = [NSString stringWithFormat:@"Pausa %ld:%02ld · Retomar",
                      (long)(rem / 60), (long)(rem % 60)];
    } else {
        pauseTitle = @"Pausar";
    }
    if (![pauseTitle isEqualToString:_lastPauseTitle] || paused != _lastPauseStyledActive) {
        _lastPauseTitle = [pauseTitle copy];
        _lastPauseStyledActive = paused;
        UIButtonConfiguration *pauseCfg = [UIButtonConfiguration plainButtonConfiguration];
        pauseCfg.contentInsets = NSDirectionalEdgeInsetsMake(4, 10, 4, 10);
        pauseCfg.title = pauseTitle;
        pauseCfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *inAttrs) {
            NSMutableDictionary *out = [inAttrs mutableCopy];
            out[NSFontAttributeName] = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
            return out;
        };
        if (paused) {
            pauseCfg.baseForegroundColor = UIColor.blackColor;
            _pauseButton.backgroundColor = [UIColor colorWithRed:1.0 green:0.75 blue:0.25 alpha:1.0];
        } else {
            pauseCfg.baseForegroundColor = UIColor.secondaryLabelColor;
            _pauseButton.backgroundColor = UIColor.secondarySystemFillColor;
        }
        _pauseButton.configuration = pauseCfg;
    }
}

#pragma mark - Actions

- (void)backTapped {
    if (_webView.canGoBack) {
        [_webView goBack];
    }
}

- (void)searchTapped {
    [_policy resetTransientAllowances];
    [self installUserScripts];
    [_webView loadRequest:[NSURLRequest requestWithURL:[TPNavigationPolicy initialURL]]];
}

- (void)usageTapped {
    __weak typeof(self) weakSelf = self;
    TPStatsViewController *stats = [[TPStatsViewController alloc] initWithUsageStore:_usageStore
                                                                        selfUsername:_policy.selfUsername
                                                                    onUsernameChange:^NSString * _Nullable(NSString * _Nullable username) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return nil;
        }
        return [strongSelf updateSelfUsername:username manual:YES];
    }];
    if (stats.sheetPresentationController) {
        stats.sheetPresentationController.detents = @[
            UISheetPresentationControllerDetent.mediumDetent,
            UISheetPresentationControllerDetent.largeDetent,
        ];
        stats.sheetPresentationController.prefersGrabberVisible = YES;
    }
    [self presentViewController:stats animated:YES completion:nil];
}

- (void)pauseTapped {
    if (_pauseController.isPaused) {
        [_pauseController resumeFocusNow];
        return;
    }
    if (self.presentedViewController != nil) {
        return;
    }
    TPPauseOverlayViewController *overlay = [[TPPauseOverlayViewController alloc] initWithPauseController:_pauseController
                                                                                               completion:^(__unused BOOL pausedActivated) {
        // State transition and timer update are owned by pauseControllerDidChangeState:.
    }];
    [self presentViewController:overlay animated:YES completion:nil];
}

- (nullable NSString *)updateSelfUsername:(nullable NSString *)username manual:(BOOL)manual {
    _policy.selfUsername = username;
    NSString *normalized = _policy.selfUsername;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (normalized.length > 0) {
        [defaults setObject:normalized forKey:kTPSelfUsernameDefaultsKey];
        if (manual) {
            _selfUsernameManual = YES;
            [defaults setBool:YES forKey:kTPSelfUsernameManualKey];
        }
    } else if (manual) {
        _selfUsernameManual = NO;
        [defaults removeObjectForKey:kTPSelfUsernameDefaultsKey];
        [defaults setBool:NO forKey:kTPSelfUsernameManualKey];
    }
    [self syncWebFilterStateWithReloadOnPause:NO];
    return normalized;
}

#pragma mark - TPPauseControllerDelegate

- (void)pauseControllerDidChangeState:(TPPauseController *)controller {
    BOOL paused = controller.isPaused;
    if (paused == _lastSyncedPaused) {
        return;
    }
    _lastSyncedPaused = paused;
    [_usageStore setPaused:paused];
    [self syncWebFilterStateWithReloadOnPause:paused];
    [self refreshBarControls];
    [self scheduleUITimer];
}

#pragma mark - WKScriptMessageHandler

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if (!message.frameInfo.isMainFrame ||
        ![TPNavigationPolicy isInstagramHost:message.frameInfo.securityOrigin.host] ||
        ![message.body isKindOfClass:[NSDictionary class]]) {
        return;
    }
    NSDictionary *dict = (NSDictionary *)message.body;
    id rawType = dict[@"type"];
    if (![rawType isKindOfClass:[NSString class]]) {
        return;
    }
    NSString *type = (NSString *)rawType;
    if ([type isEqualToString:@"selfUser"]) {
        id rawUser = dict[@"username"];
        if (!_selfUsernameManual && [rawUser isKindOfClass:[NSString class]]) {
            NSString *candidate = [TPNavigationPolicy normalizedUsername:(NSString *)rawUser];
            if (candidate.length > 0 && ![candidate isEqualToString:_policy.selfUsername]) {
                [self updateSelfUsername:candidate manual:NO];
            }
        }
    } else if ([type isEqualToString:@"route"]) {
        id rawPath = dict[@"path"];
        if ([rawPath isKindOfClass:[NSString class]]) {
            TPNavDecision decision = [_policy noteSPARoutePath:(NSString *)rawPath];
            [self installUserScripts];
            if (decision == TPNavDecisionRedirectToSearch &&
                ![_webView.URL.path.lowercaseString hasPrefix:@"/explore"]) {
                [_webView loadRequest:[NSURLRequest requestWithURL:[TPNavigationPolicy initialURL]]];
            } else if (decision == TPNavDecisionReturnToOrigin) {
                [_webView loadRequest:[NSURLRequest requestWithURL:[_policy originReturnURL]]];
            }
        }
    }
}

#pragma mark - WKNavigationDelegate

- (void)webView:(WKWebView *)webView
decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    // Only filter main-frame navigations and _blank popups; allow subframes (e.g. auth/captcha) untouched.
    if (navigationAction.targetFrame != nil && !navigationAction.targetFrame.isMainFrame) {
        decisionHandler(WKNavigationActionPolicyAllow);
        return;
    }

    NSURL *url = navigationAction.request.URL;
    if (!url) {
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }

    TPNavDecision decision = [_policy evaluateURL:url fromURL:webView.URL];
    switch (decision) {
        case TPNavDecisionAllow:
            [self installUserScripts];
            decisionHandler(WKNavigationActionPolicyAllow);
            break;
        case TPNavDecisionAllowLockedReel:
            [self installUserScripts];
            decisionHandler(WKNavigationActionPolicyAllow);
            break;
        case TPNavDecisionRedirectToSearch: {
            decisionHandler(WKNavigationActionPolicyCancel);
            NSURL *searchURL = [TPNavigationPolicy initialURL];
            if (![webView.URL.path.lowercaseString hasPrefix:@"/explore"]) {
                [self installUserScripts];
                [webView loadRequest:[NSURLRequest requestWithURL:searchURL]];
            }
            break;
        }
        case TPNavDecisionReturnToOrigin: {
            decisionHandler(WKNavigationActionPolicyCancel);
            [self installUserScripts];
            [webView loadRequest:[NSURLRequest requestWithURL:[_policy originReturnURL]]];
            break;
        }
        case TPNavDecisionCancel:
            decisionHandler(WKNavigationActionPolicyCancel);
            break;
        case TPNavDecisionOpenExternal:
            decisionHandler(WKNavigationActionPolicyCancel);
            if (navigationAction.navigationType == WKNavigationTypeLinkActivated) {
                [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
            }
            break;
    }
}

- (void)webView:(WKWebView *)webView didCommitNavigation:(WKNavigation *)navigation {
    if ([TPNavigationPolicy isInstagramHost:webView.URL.host]) {
        [self syncWebFilterStateWithReloadOnPause:NO];
    }
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (!_sceneActive) {
        _needsReloadOnActive = YES;
        return;
    }
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (_lastProcessRecoveryNsec == 0 || (now - _lastProcessRecoveryNsec) >= 10ULL * 1000000000ULL) {
        _lastProcessRecoveryNsec = now;
        [webView reload];
    }
}

#pragma mark - WKUIDelegate

- (nullable WKWebView *)webView:(WKWebView *)webView
 createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
            forNavigationAction:(WKNavigationAction *)navigationAction
                 windowFeatures:(WKWindowFeatures *)windowFeatures {
    // Keep target="_blank" links in the single WebView instead of spawning extra WebContent processes.
    if (navigationAction.targetFrame == nil && navigationAction.request.URL != nil) {
        [webView loadRequest:navigationAction.request];
    }
    return nil;
}

#pragma mark - KVO

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (object != _webView) {
        return;
    }
    if ([keyPath isEqualToString:@"canGoBack"]) {
        _backButton.hidden = !_webView.canGoBack;
    }
}

@end
