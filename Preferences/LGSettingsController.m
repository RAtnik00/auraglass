#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <notify.h>
#import "../GlassPreferences.h"
#import "../LGGlassView.h"

static UILabel *LGSettingsLabel(NSString *text, UIFontTextStyle style, UIColor *color) {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.numberOfLines = 0;
    return label;
}

// The sample is separate from the settings controls so text and switches retain
// their native contrast, sizing, VoiceOver behavior and interaction.
@interface LGSettingsPreview : UIView
@property (nonatomic, strong) CAGradientLayer *gradient;
@property (nonatomic, strong) UIView *stage;
@property (nonatomic, strong) LGGlassView *glass;
@property (nonatomic, strong) UIVisualEffectView *nativeCard;
- (void)refresh;
@end

@implementation LGSettingsPreview
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    self.stage = [UIView new];
    self.stage.translatesAutoresizingMaskIntoConstraints = NO;
    self.stage.layer.cornerRadius = 28.0;
    self.stage.layer.cornerCurve = kCACornerCurveContinuous;
    self.stage.clipsToBounds = YES;
    [self addSubview:self.stage];

    self.gradient = [CAGradientLayer layer];
    self.gradient.startPoint = CGPointMake(0.0, 0.1);
    self.gradient.endPoint = CGPointMake(1.0, 0.9);
    [self.stage.layer addSublayer:self.gradient];

    self.nativeCard = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    self.nativeCard.translatesAutoresizingMaskIntoConstraints = NO;
    self.nativeCard.layer.cornerRadius = 22;
    self.nativeCard.layer.cornerCurve = kCACornerCurveContinuous;
    self.nativeCard.clipsToBounds = YES;
    [self.stage addSubview:self.nativeCard];
    self.glass = [[LGGlassView alloc] initWithFrame:CGRectZero];
    self.glass.translatesAutoresizingMaskIntoConstraints = NO;
    self.glass.suppressWallpaperRevealAnimation = YES;
    self.glass.suppressAdaptiveTintAnimation = YES;
    self.glass.layer.shadowOpacity = 0;
    [self.stage addSubview:self.glass];

    UILabel *heading = LGSettingsLabel(@"Ваше стекло", UIFontTextStyleHeadline, UIColor.labelColor);
    UILabel *body = LGSettingsLabel(@"Свет, глубина и мягкая кромка.", UIFontTextStyleSubheadline, UIColor.secondaryLabelColor);
    UIStackView *sampleText = [[UIStackView alloc] initWithArrangedSubviews:@[heading, body]];
    sampleText.axis = UILayoutConstraintAxisVertical;
    sampleText.spacing = 6;
    sampleText.translatesAutoresizingMaskIntoConstraints = NO;
    [self.stage addSubview:sampleText];
    UILabel *caption = LGSettingsLabel(@"Настройте материал и выберите элементы интерфейса.", UIFontTextStyleFootnote, UIColor.secondaryLabelColor);
    caption.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:caption];
    [NSLayoutConstraint activateConstraints:@[
        [self.nativeCard.leadingAnchor constraintEqualToAnchor:self.glass.leadingAnchor],
        [self.nativeCard.trailingAnchor constraintEqualToAnchor:self.glass.trailingAnchor],
        [self.nativeCard.topAnchor constraintEqualToAnchor:self.glass.topAnchor],
        [self.nativeCard.bottomAnchor constraintEqualToAnchor:self.glass.bottomAnchor],
        [self.stage.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
        [self.stage.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:20],
        [self.stage.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-20],
        [self.stage.heightAnchor constraintGreaterThanOrEqualToConstant:160],
        [self.glass.leadingAnchor constraintEqualToAnchor:self.stage.leadingAnchor constant:22],
        [self.glass.trailingAnchor constraintEqualToAnchor:self.stage.trailingAnchor constant:-22],
        [self.glass.topAnchor constraintEqualToAnchor:self.stage.topAnchor constant:24],
        [self.glass.bottomAnchor constraintEqualToAnchor:self.stage.bottomAnchor constant:-24],
        [sampleText.leadingAnchor constraintEqualToAnchor:self.glass.leadingAnchor constant:18],
        [sampleText.trailingAnchor constraintEqualToAnchor:self.glass.trailingAnchor constant:-18],
        [sampleText.topAnchor constraintEqualToAnchor:self.glass.topAnchor constant:20],
        [sampleText.bottomAnchor constraintEqualToAnchor:self.glass.bottomAnchor constant:-20],
        [caption.topAnchor constraintEqualToAnchor:self.stage.bottomAnchor constant:12],
        [caption.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:24],
        [caption.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-24],
        [caption.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-8],
    ]];
    [self refresh];
    return self;
}
- (void)refresh {
    BOOL reduced = UIAccessibilityIsReduceTransparencyEnabled();
    CGFloat level = LGReadGlassPreference(CFSTR("GlassLevel"));
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.gradient.colors = dark ? @[
        (__bridge id)[UIColor colorWithRed:0.10 green:0.28 blue:0.40 alpha:1].CGColor,
        (__bridge id)[UIColor colorWithRed:0.22 green:0.36 blue:0.35 alpha:1].CGColor,
        (__bridge id)[UIColor colorWithRed:0.35 green:0.30 blue:0.43 alpha:1].CGColor,
    ] : @[
        (__bridge id)[UIColor colorWithRed:0.59 green:0.80 blue:0.95 alpha:1].CGColor,
        (__bridge id)[UIColor colorWithRed:0.76 green:0.89 blue:0.80 alpha:1].CGColor,
        (__bridge id)[UIColor colorWithRed:0.85 green:0.79 blue:0.93 alpha:1].CGColor,
    ];
    self.glass.hidden = reduced || level == 0;
    self.glass.alpha = level;
    self.nativeCard.alpha = reduced ? 1.0 : 1.0 - level;
    self.nativeCard.backgroundColor = reduced ? UIColor.secondarySystemGroupedBackgroundColor : UIColor.clearColor;
    [self.glass updateCornerRadius:22];
    [self.glass updateRimIntensity:0.76];
    [self.glass updateBackdropLuma:dark ? 0.25 : 0.75 tintStrength:LGReadGlassPreference(CFSTR("GlassTint"))];
    self.stage.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    self.gradient.hidden = reduced;
    [CATransaction commit];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.gradient.frame = self.stage.bounds;
    [CATransaction commit];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self refresh];
}
@end

@interface LGSettingsController : PSListController
@property (nonatomic, strong) LGSettingsPreview *materialPreview;
@property (nonatomic, weak) UITableView *settingsTable;
@property (nonatomic) BOOL preferenceSaveScheduled;
@end

@implementation LGSettingsController
- (UITableViewStyle)tableViewStyle { return UITableViewStyleInsetGrouped; }
- (UITableView *)resolveSettingsTable {
    if (self.settingsTable) return self.settingsTable;
    // PSListController's tableView getter is not present on iOS 16.7.5.
    // Locate the loaded UIKit table without relying on private accessors.
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:self.view];
    while (pending.count) {
        UIView *view = pending.lastObject;
        [pending removeLastObject];
        if ([view isKindOfClass:UITableView.class]) {
            self.settingsTable = (UITableView *)view;
            return self.settingsTable;
        }
        [pending addObjectsFromArray:view.subviews];
    }
    return nil;
}
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    return _specifiers;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Liquid Glass";
    self.materialPreview = [[LGSettingsPreview alloc] initWithFrame:CGRectMake(0, 0, [self resolveSettingsTable].bounds.size.width, 220)];
    [self resolveSettingsTable].tableHeaderView = self.materialPreview;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(accessibilityChanged:)
        name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
    [self.materialPreview refresh];
    [self reloadSpecifiers];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UITableView *table = [self resolveSettingsTable];
    if (!table) return;
    if (table.tableHeaderView != self.materialPreview) table.tableHeaderView = self.materialPreview;
    CGFloat width = table.bounds.size.width;
    if (width <= 0) return;
    CGSize size = [self.materialPreview systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
        withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGRect frame = CGRectMake(0, 0, width, ceil(size.height));
    if (!CGRectEqualToRect(self.materialPreview.frame, frame)) {
        self.materialPreview.frame = frame;
        [self resolveSettingsTable].tableHeaderView = self.materialPreview;
    }
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if ([key isEqualToString:@"GlassLevel"] || [key isEqualToString:@"GlassTint"])
        return @(LGReadGlassPreference((__bridge CFStringRef)key) * 100.0);
    return @(LGReadGlassEnabled((__bridge CFStringRef)key));
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length || ![value isKindOfClass:NSNumber.class]) return;
    if ([key isEqualToString:@"GlassLevel"] || [key isEqualToString:@"GlassTint"])
        value = @(LGNormalizeGlassPreference((__bridge CFStringRef)key, [value doubleValue]) * 100.0);
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, LGGlassPreferencesDomain());
    [self.materialPreview refresh];
    // Coalesce continuous slider events so SpringBoard and disk writes do not
    // run once per touch event, while keeping the on-screen sample immediate.
    if (!self.preferenceSaveScheduled) {
        self.preferenceSaveScheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 30), dispatch_get_main_queue(), ^{
            self.preferenceSaveScheduled = NO;
            if (CFPreferencesAppSynchronize(LGGlassPreferencesDomain())) notify_post(LGGlassPreferencesChanged);
        });
    }
}
- (void)accessibilityChanged:(NSNotification *)notification {
    [self.materialPreview refresh];
    [self.view setNeedsLayout];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
@end
