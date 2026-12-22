#import "TPPauseOverlayViewController.h"

#import <math.h>

#import "TPPauseController.h"

typedef struct {
    CGFloat xFrac;
    CGFloat yFrac;
    CGFloat angleDeg;
} TPPromptSlot;

static const TPPromptSlot kPromptSlots[] = {
    { 0.24, 0.08, -3.5 },
    { 0.76, 0.10,  3.0 },
    { 0.50, 0.16, -2.0 },
    { 0.22, 0.22,  3.5 },
    { 0.78, 0.23, -3.0 },
    { 0.25, 0.76,  2.5 },
    { 0.75, 0.77, -3.0 },
    { 0.50, 0.83,  1.5 },
    { 0.23, 0.89, -4.0 },
    { 0.77, 0.90,  3.5 },
    { 0.50, 0.04,  1.0 },
    { 0.50, 0.95, -2.0 },
    { 0.18, 0.14,  4.0 },
    { 0.82, 0.16, -4.0 },
    { 0.50, 0.71,  1.0 },
};

static NSArray<NSString *> *TPPromptTexts(void) {
    static NSArray<NSString *> *texts;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        texts = @[
            @"Tem certeza?",
            @"Tem certeza mesmo?",
            @"Tem certeza??",
            @"Vale a pena?",
            @"Tem certeza?",
            @"Você precisa mesmo?",
            @"Tem certeza???",
            @"Certeza absoluta?",
            @"Isso ajuda seu dia?",
            @"Tem certeza?!",
            @"Pensa mais um pouco...",
            @"Tem certeza mesmo??",
            @"Mesmo???",
            @"Última chance...",
            @"Tem certeza???",
        ];
    });
    return texts;
}

static CGRect TPRotatedBoundingRect(CGPoint center, CGSize size, CGFloat angleDeg) {
    CGFloat rad = fabs(angleDeg) * (CGFloat)(M_PI / 180.0);
    CGFloat c = cos(rad);
    CGFloat s = sin(rad);
    CGFloat rotW = size.width * c + size.height * s;
    CGFloat rotH = size.width * s + size.height * c;
    return CGRectMake(center.x - rotW * 0.5, center.y - rotH * 0.5, rotW, rotH);
}

@implementation TPPauseOverlayViewController {
    TPPauseController *_pauseController;
    void (^_completion)(BOOL);
    BOOL _finished;

    UIView *_ringHost;
    UIButton *_cancelButton;
    UILabel *_countdownLabel;
    CAShapeLayer *_progressLayer;
    UIView *_promptsLayer;
    NSMutableArray<NSValue *> *_placedRects;
    dispatch_source_t _timer;
    UIImpactFeedbackGenerator *_haptic;
    NSUInteger _shownPrompts;
}

- (instancetype)initWithPauseController:(TPPauseController *)pauseController
                             completion:(void (^)(BOOL pausedActivated))completion {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) {
        return nil;
    }
    _pauseController = pauseController;
    _completion = [completion copy];
    _placedRects = [NSMutableArray arrayWithCapacity:15];
    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    return self;
}

- (void)dealloc {
    [self stopTimer];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.04 green:0.04 blue:0.05 alpha:0.97];

    _promptsLayer = [[UIView alloc] initWithFrame:self.view.bounds];
    _promptsLayer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _promptsLayer.userInteractionEnabled = NO;
    [self.view addSubview:_promptsLayer];

    _ringHost = [[UIView alloc] init];
    _ringHost.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_ringHost];

    const CGFloat ringSize = 136.0;
    UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:CGPointMake(ringSize / 2.0, ringSize / 2.0)
                                                          radius:(ringSize / 2.0) - 5.0
                                                      startAngle:-M_PI_2
                                                        endAngle:M_PI * 1.5
                                                       clockwise:YES];
    CAShapeLayer *track = [CAShapeLayer layer];
    track.path = circle.CGPath;
    track.fillColor = UIColor.clearColor.CGColor;
    track.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    track.lineWidth = 4.0;
    [_ringHost.layer addSublayer:track];

    _progressLayer = [CAShapeLayer layer];
    _progressLayer.path = circle.CGPath;
    _progressLayer.fillColor = UIColor.clearColor.CGColor;
    _progressLayer.strokeColor = [UIColor colorWithRed:1.0 green:0.72 blue:0.22 alpha:1.0].CGColor;
    _progressLayer.lineWidth = 4.0;
    _progressLayer.lineCap = kCALineCapRound;
    _progressLayer.strokeEnd = 1.0;
    [_ringHost.layer addSublayer:_progressLayer];

    _countdownLabel = [[UILabel alloc] init];
    _countdownLabel.font = [UIFont monospacedDigitSystemFontOfSize:48 weight:UIFontWeightBold];
    _countdownLabel.textColor = UIColor.whiteColor;
    _countdownLabel.textAlignment = NSTextAlignmentCenter;
    _countdownLabel.text = [NSString stringWithFormat:@"%ld", (long)kTPPauseFrictionSeconds];
    _countdownLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_ringHost addSubview:_countdownLabel];

    UILabel *subtitle = [[UILabel alloc] init];
    subtitle.text = @"Pausando filtros por 5 min...";
    subtitle.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    subtitle.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
    subtitle.textAlignment = NSTextAlignmentCenter;
    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:subtitle];

    _cancelButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_cancelButton setTitle:@"Voltar ao foco" forState:UIControlStateNormal];
    [_cancelButton setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
    _cancelButton.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    _cancelButton.backgroundColor = UIColor.whiteColor;
    _cancelButton.layer.cornerRadius = 24;
    _cancelButton.layer.cornerCurve = kCACornerCurveContinuous;
    _cancelButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_cancelButton addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_cancelButton];

    [NSLayoutConstraint activateConstraints:@[
        [_ringHost.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_ringHost.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:-36],
        [_ringHost.widthAnchor constraintEqualToConstant:ringSize],
        [_ringHost.heightAnchor constraintEqualToConstant:ringSize],

        [_countdownLabel.centerXAnchor constraintEqualToAnchor:_ringHost.centerXAnchor],
        [_countdownLabel.centerYAnchor constraintEqualToAnchor:_ringHost.centerYAnchor],

        [subtitle.topAnchor constraintEqualToAnchor:_ringHost.bottomAnchor constant:16],
        [subtitle.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],

        [_cancelButton.topAnchor constraintEqualToAnchor:subtitle.bottomAnchor constant:22],
        [_cancelButton.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [_cancelButton.widthAnchor constraintEqualToConstant:210],
        [_cancelButton.heightAnchor constraintEqualToConstant:48],
    ]];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(appWillResignActive)
                                               name:UIApplicationWillResignActiveNotification
                                             object:nil];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_finished || _timer != nil) {
        return;
    }
    _haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [_haptic prepare];
    [_pauseController startCountdown];
    [self spawnNextPrompt];
    [self startTimer];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopTimer];
}

- (void)startTimer {
    [self stopTimer];
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                              (uint64_t)(1 * NSEC_PER_SEC),
                              (uint64_t)(50 * NSEC_PER_MSEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        [weakSelf handleTick];
    });
    _timer = timer;
    dispatch_resume(timer);
}

- (void)stopTimer {
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
}

- (void)handleTick {
    if (_finished) {
        return;
    }
    if ([_pauseController advanceCountdown]) {
        [self finishWithPauseActivated:YES];
        return;
    }
    NSInteger rem = [_pauseController remainingCountdownSeconds];
    _countdownLabel.text = [NSString stringWithFormat:@"%ld", (long)rem];
    _progressLayer.strokeEnd = (CGFloat)rem / (CGFloat)kTPPauseFrictionSeconds;
    [self spawnNextPrompt];
}

- (BOOL)rectFitsWithoutOverlap:(CGRect)candidate
                        usable:(CGRect)usable
                 protectedZone:(CGRect)protectedZone {
    if (!CGRectContainsRect(usable, candidate)) {
        return NO;
    }
    if (CGRectIntersectsRect(candidate, protectedZone)) {
        return NO;
    }
    CGRect padded = CGRectInset(candidate, -3.0, -3.0);
    for (NSValue *val in _placedRects) {
        if (CGRectIntersectsRect(padded, val.CGRectValue)) {
            return NO;
        }
    }
    return YES;
}

- (void)spawnNextPrompt {
    NSArray<NSString *> *texts = TPPromptTexts();
    const NSUInteger slotCount = sizeof(kPromptSlots) / sizeof(kPromptSlots[0]);
    if (_shownPrompts >= slotCount || _shownPrompts >= texts.count) {
        return;
    }
    TPPromptSlot slot = kPromptSlots[_shownPrompts];
    NSString *text = texts[_shownPrompts];
    _shownPrompts += 1;

    [self.view layoutIfNeeded];
    CGRect usable = UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets);
    usable = CGRectInset(usable, 8.0, 6.0);
    if (CGRectIsEmpty(usable)) {
        usable = self.view.bounds;
    }
    CGRect protectedZone = CGRectInset(CGRectUnion(_ringHost.frame, _cancelButton.frame), -14.0, -14.0);

    UILabel *pill = [[UILabel alloc] init];
    pill.text = [NSString stringWithFormat:@"  %@  ", text];
    pill.font = [UIFont systemFontOfSize:(_shownPrompts % 3 == 0 ? 14 : 13) weight:UIFontWeightSemibold];
    pill.textColor = [UIColor colorWithRed:1.0 green:0.86 blue:0.55 alpha:0.95];
    pill.backgroundColor = [UIColor colorWithRed:1.0 green:0.72 blue:0.22 alpha:0.14];
    pill.layer.borderColor = [UIColor colorWithRed:1.0 green:0.72 blue:0.22 alpha:0.35].CGColor;
    pill.layer.borderWidth = 1.0;
    pill.layer.cornerRadius = 13;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.clipsToBounds = YES;
    [pill sizeToFit];

    CGRect f = pill.bounds;
    f.size.height += 8.0;
    f.size.width = MIN(f.size.width + 4.0, usable.size.width - 16.0);
    pill.bounds = f;

    // Try preferred slot, then gently nudge within top/bottom zones to guarantee zero overlaps on compact screens.
    static const CGFloat kDxOffsets[] = { 0, -24, 24, -48, 48, -72, 72 };
    static const CGFloat kDyOffsets[] = { 0, -18, 18, -36, 36 };
    CGFloat baseX = CGRectGetMinX(usable) + usable.size.width * slot.xFrac;
    CGFloat baseY = CGRectGetMinY(usable) + usable.size.height * slot.yFrac;

    BOOL placed = NO;
    CGPoint chosenCenter = CGPointZero;
    CGFloat chosenAngle = slot.angleDeg;
    CGRect chosenRect = CGRectZero;

    for (size_t a = 0; a < 2 && !placed; a++) {
        CGFloat angle = (a == 0) ? slot.angleDeg : 0.0;
        for (size_t yi = 0; yi < sizeof(kDyOffsets) / sizeof(kDyOffsets[0]) && !placed; yi++) {
            for (size_t xi = 0; xi < sizeof(kDxOffsets) / sizeof(kDxOffsets[0]) && !placed; xi++) {
                CGPoint pt = CGPointMake(baseX + kDxOffsets[xi], baseY + kDyOffsets[yi]);
                CGRect rect = TPRotatedBoundingRect(pt, f.size, angle);
                if (rect.origin.x < CGRectGetMinX(usable)) {
                    pt.x += CGRectGetMinX(usable) - rect.origin.x;
                } else if (CGRectGetMaxX(rect) > CGRectGetMaxX(usable)) {
                    pt.x -= CGRectGetMaxX(rect) - CGRectGetMaxX(usable);
                }
                if (rect.origin.y < CGRectGetMinY(usable)) {
                    pt.y += CGRectGetMinY(usable) - rect.origin.y;
                } else if (CGRectGetMaxY(rect) > CGRectGetMaxY(usable)) {
                    pt.y -= CGRectGetMaxY(rect) - CGRectGetMaxY(usable);
                }
                rect = TPRotatedBoundingRect(pt, f.size, angle);
                if ([self rectFitsWithoutOverlap:rect usable:usable protectedZone:protectedZone]) {
                    chosenCenter = pt;
                    chosenAngle = angle;
                    chosenRect = rect;
                    placed = YES;
                }
            }
        }
    }

    [_haptic impactOccurred];
    [_haptic prepare];

    if (!placed) {
        return;
    }

    [_placedRects addObject:[NSValue valueWithCGRect:chosenRect]];
    pill.center = chosenCenter;

    CGAffineTransform targetTransform = CGAffineTransformMakeRotation(chosenAngle * (CGFloat)(M_PI / 180.0));
    pill.alpha = 0.0;
    pill.transform = CGAffineTransformScale(targetTransform, 0.72, 0.72);
    [_promptsLayer addSubview:pill];

    [UIView animateWithDuration:0.26
                          delay:0
         usingSpringWithDamping:0.72
          initialSpringVelocity:0.4
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
                         pill.alpha = 1.0;
                         pill.transform = targetTransform;
                     }
                     completion:nil];
}

- (void)cancelTapped {
    [_pauseController cancelCountdown];
    [self finishWithPauseActivated:NO];
}

- (void)appWillResignActive {
    [_pauseController handleAppDidResignActive];
    [self finishWithPauseActivated:NO];
}

- (void)finishWithPauseActivated:(BOOL)activated {
    if (_finished) {
        return;
    }
    _finished = YES;
    [self stopTimer];
    _haptic = nil;
    void (^cb)(BOOL) = _completion;
    _completion = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) {
            cb(activated);
        }
    }];
}

@end
