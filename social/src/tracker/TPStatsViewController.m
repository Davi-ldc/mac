#import "TPStatsViewController.h"

#import "TPUsageStore.h"

static NSString *TPFormatDuration(int64_t totalSeconds) {
    if (totalSeconds < 60) {
        return [NSString stringWithFormat:@"%llds", (long long)totalSeconds];
    }
    int64_t mins = totalSeconds / 60;
    if (mins < 60) {
        return [NSString stringWithFormat:@"%lld min", (long long)mins];
    }
    int64_t hrs = mins / 60;
    int64_t remMins = mins % 60;
    return [NSString stringWithFormat:@"%lldh %02lldm", (long long)hrs, (long long)remMins];
}

static NSString *TPFormatCompactMinutes(int64_t totalSeconds) {
    if (totalSeconds <= 0) {
        return @"";
    }
    if (totalSeconds < 60) {
        return @"<1m";
    }
    int64_t mins = totalSeconds / 60;
    if (mins >= 60) {
        int64_t hrs = mins / 60;
        int64_t rem = mins % 60;
        return rem > 0
            ? [NSString stringWithFormat:@"%lldh%02lld", (long long)hrs, (long long)rem]
            : [NSString stringWithFormat:@"%lldh", (long long)hrs];
    }
    return [NSString stringWithFormat:@"%lldm", (long long)mins];
}

@implementation TPStatsViewController {
    TPUsageStore *_usageStore;
    NSString *_selfUsername;
    NSString * _Nullable (^_onUsernameChange)(NSString * _Nullable);

    UILabel *_heroLabel;
    UILabel *_metaLabel;
    UIView *_chartHost;
    UIButton *_usernameButton;
}

- (instancetype)initWithUsageStore:(nullable TPUsageStore *)usageStore
                      selfUsername:(nullable NSString *)selfUsername
                  onUsernameChange:(NSString * _Nullable (^)(NSString * _Nullable username))onUsernameChange {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) {
        return nil;
    }
    _usageStore = usageStore;
    _selfUsername = [selfUsername copy];
    _onUsernameChange = [onUsernameChange copy];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    UILabel *kicker = [[UILabel alloc] init];
    kicker.text = @"TEMPO HOJE";
    kicker.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    kicker.textColor = UIColor.secondaryLabelColor;

    _heroLabel = [[UILabel alloc] init];
    _heroLabel.font = [UIFont monospacedDigitSystemFontOfSize:40 weight:UIFontWeightBold];
    _heroLabel.textColor = UIColor.labelColor;

    _metaLabel = [[UILabel alloc] init];
    _metaLabel.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightRegular];
    _metaLabel.textColor = UIColor.secondaryLabelColor;

    _chartHost = [[UIView alloc] init];
    _chartHost.translatesAutoresizingMaskIntoConstraints = NO;

    _usernameButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _usernameButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    _usernameButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [_usernameButton setTitleColor:UIColor.secondaryLabelColor forState:UIControlStateNormal];
    [_usernameButton addTarget:self action:@selector(editUsernameTapped) forControlEvents:UIControlEventTouchUpInside];
    [self refreshUsernameButtonTitle];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.alwaysBounceVertical = NO;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UIStackView *root = [[UIStackView alloc] initWithArrangedSubviews:@[
        kicker, _heroLabel, _metaLabel, _chartHost, _usernameButton
    ]];
    root.axis = UILayoutConstraintAxisVertical;
    root.spacing = 6;
    [root setCustomSpacing:20 afterView:_metaLabel];
    [root setCustomSpacing:18 afterView:_chartHost];
    root.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:root];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],

        [root.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [root.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:20],
        [root.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-20],
        [root.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20],
        [_chartHost.heightAnchor constraintEqualToConstant:132],
    ]];

    [self reloadStats];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(reloadStats)
                                               name:UIApplicationDidBecomeActiveNotification
                                             object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadStats];
}

- (void)reloadStats {
    for (UIView *sub in _chartHost.subviews) {
        [sub removeFromSuperview];
    }

    if (!_usageStore) {
        _heroLabel.text = @"—";
        _metaLabel.text = @"Histórico indisponível";
        return;
    }

    int64_t todayTotal = [_usageStore todayTotalSeconds];
    int64_t todayPaused = [_usageStore todayPausedSeconds];
    NSInteger sessions = [_usageStore todaySessionCount];
    NSArray<TPDayUsage *> *days = [_usageStore recentDays:7];

    _heroLabel.text = TPFormatDuration(todayTotal);
    NSString *sessLabel = (sessions == 1) ? @"sessão" : @"sessões";
    _metaLabel.text = [NSString stringWithFormat:@"%ld %@ · %@ em pausa",
                       (long)sessions, sessLabel, TPFormatDuration(todayPaused)];

    UIView *chart = [self buildSevenDayChart:days];
    chart.translatesAutoresizingMaskIntoConstraints = NO;
    [_chartHost addSubview:chart];
    [NSLayoutConstraint activateConstraints:@[
        [chart.topAnchor constraintEqualToAnchor:_chartHost.topAnchor],
        [chart.leadingAnchor constraintEqualToAnchor:_chartHost.leadingAnchor],
        [chart.trailingAnchor constraintEqualToAnchor:_chartHost.trailingAnchor],
        [chart.bottomAnchor constraintEqualToAnchor:_chartHost.bottomAnchor],
    ]];
}

- (UIView *)buildSevenDayChart:(NSArray<TPDayUsage *> *)days {
    int64_t maxSec = 60;
    for (TPDayUsage *d in days) {
        if (d.totalSeconds > maxSec) {
            maxSec = d.totalSeconds;
        }
    }

    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.distribution = UIStackViewDistributionFillEqually;
    row.alignment = UIStackViewAlignmentBottom;
    row.spacing = 6;

    const CGFloat maxBarHeight = 84.0;
    for (TPDayUsage *d in days) {
        UIView *col = [[UIView alloc] init];

        UILabel *valLabel = [[UILabel alloc] init];
        valLabel.text = TPFormatCompactMinutes(d.totalSeconds);
        valLabel.font = [UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightMedium];
        valLabel.textColor = d.isToday ? UIColor.labelColor : UIColor.tertiaryLabelColor;
        valLabel.textAlignment = NSTextAlignmentCenter;
        valLabel.adjustsFontSizeToFitWidth = YES;
        valLabel.minimumScaleFactor = 0.75;
        valLabel.translatesAutoresizingMaskIntoConstraints = NO;

        CGFloat ratio = (CGFloat)d.totalSeconds / (CGFloat)maxSec;
        CGFloat barHeight = d.totalSeconds > 0 ? MAX(6.0, ratio * maxBarHeight) : 3.0;

        UIView *bar = [[UIView alloc] init];
        bar.backgroundColor = d.isToday ? UIColor.labelColor : UIColor.tertiarySystemFillColor;
        bar.layer.cornerRadius = 5;
        bar.layer.cornerCurve = kCACornerCurveContinuous;
        bar.translatesAutoresizingMaskIntoConstraints = NO;

        UILabel *dayLabel = [[UILabel alloc] init];
        dayLabel.text = d.shortWeekday;
        dayLabel.font = [UIFont systemFontOfSize:11 weight:d.isToday ? UIFontWeightBold : UIFontWeightRegular];
        dayLabel.textColor = d.isToday ? UIColor.labelColor : UIColor.secondaryLabelColor;
        dayLabel.textAlignment = NSTextAlignmentCenter;
        dayLabel.translatesAutoresizingMaskIntoConstraints = NO;

        [col addSubview:valLabel];
        [col addSubview:bar];
        [col addSubview:dayLabel];

        [NSLayoutConstraint activateConstraints:@[
            [dayLabel.bottomAnchor constraintEqualToAnchor:col.bottomAnchor],
            [dayLabel.centerXAnchor constraintEqualToAnchor:col.centerXAnchor],

            [bar.bottomAnchor constraintEqualToAnchor:dayLabel.topAnchor constant:-6],
            [bar.centerXAnchor constraintEqualToAnchor:col.centerXAnchor],
            [bar.widthAnchor constraintEqualToConstant:22],
            [bar.heightAnchor constraintEqualToConstant:barHeight],

            [valLabel.bottomAnchor constraintEqualToAnchor:bar.topAnchor constant:-4],
            [valLabel.leadingAnchor constraintEqualToAnchor:col.leadingAnchor],
            [valLabel.trailingAnchor constraintEqualToAnchor:col.trailingAnchor],
            [valLabel.topAnchor constraintGreaterThanOrEqualToAnchor:col.topAnchor],
        ]];
        [row addArrangedSubview:col];
    }

    return row;
}

- (void)refreshUsernameButtonTitle {
    NSString *title = _selfUsername.length > 0
        ? [NSString stringWithFormat:@"Seu story liberado: @%@  (editar)", _selfUsername]
        : @"Seu @ do Instagram (para liberar seu story)";
    [_usernameButton setTitle:title forState:UIControlStateNormal];
}

- (void)editUsernameTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Seu @ no Instagram"
                                                                   message:@"Usado para manter apenas o seu story visível."
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"usuario";
        tf.text = self->_selfUsername;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancelar" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Salvar" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        __strong UIAlertController *strongAlert = weakAlert;
        if (!strongSelf || !strongAlert) {
            return;
        }
        NSString *raw = strongAlert.textFields.firstObject.text ?: @"";
        if (strongSelf->_onUsernameChange) {
            strongSelf->_selfUsername = strongSelf->_onUsernameChange(raw);
        }
        [strongSelf refreshUsernameButtonTitle];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
