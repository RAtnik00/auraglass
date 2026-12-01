#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSViewController.h>
#import <Preferences/PSSpecifier.h>
#import <notify.h>
#import <objc/runtime.h>
#import "../GlassPreferences.h"

typedef NS_ENUM(NSInteger, LGPreviewKind) {
    LGPreviewMaterial,
    LGPreviewClock,
    LGPreviewLibrary,
    LGPreviewButtons,
    LGPreviewAlerts,
    LGPreviewNavigation,
};

static NSArray<NSString *> *LGReferenceNames(void) {
    return @[@"material-dark", @"clock", @"library", @"buttons", @"alerts", @"navigation"];
}

static UIColor *LGSettingsBackground(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? UIColor.blackColor : UIColor.systemGroupedBackgroundColor;
    }];
}

static CFStringRef LGNavigationGlassKey(void) {
    return CFSTR("NavigationGlassEnabled");
}

static void LGUpdateNavigationAppearance(UIViewController *controller, BOOL enabled) {
    static char originalAppearancesKey;
    UINavigationItem *item = controller.navigationItem;
    NSArray<NSString *> *keys = @[@"standardAppearance", @"scrollEdgeAppearance",
                                 @"compactAppearance", @"compactScrollEdgeAppearance"];
    NSDictionary *originals = objc_getAssociatedObject(item, &originalAppearancesKey);
    if (!enabled || UIAccessibilityIsReduceTransparencyEnabled()) {
        for (NSString *key in originals) {
            id original = originals[key];
            [item setValue:original == NSNull.null ? nil : original forKey:key];
        }
        objc_setAssociatedObject(item, &originalAppearancesKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (originals) {
        return;
    }

    NSMutableDictionary *saved = [NSMutableDictionary dictionary];
    UINavigationBar *bar = controller.navigationController.navigationBar;
    for (NSString *key in keys) {
        UINavigationBarAppearance *original = [item valueForKey:key];
        saved[key] = original ?: NSNull.null;
        UINavigationBarAppearance *appearance = [original ?: [bar valueForKey:key] ?: bar.standardAppearance copy];
        if (!appearance) {
            appearance = [UINavigationBarAppearance new];
        }
        appearance.backgroundColor = UIColor.clearColor;
        appearance.backgroundImage = nil;
        appearance.backgroundEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial];
        [item setValue:appearance forKey:key];
    }
    objc_setAssociatedObject(item, &originalAppearancesKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@interface LGPreviewController : PSViewController
@property (nonatomic) LGPreviewKind kind;
@property (nonatomic, strong) UIStackView *page;
@property (nonatomic) BOOL showsLibraryHome;
@property (nonatomic, weak) UIImageView *previewImage;
@property (nonatomic, weak) UIButton *libraryReferenceToggle;
@property (nonatomic, strong) NSArray<UIButton *> *modeButtons;
@property (nonatomic, weak) UISwitch *clockSwitch;
@property (nonatomic, weak) UISwitch *quickActionsSwitch;
@property (nonatomic, weak) UISwitch *alertsSwitch;
@property (nonatomic, weak) UISwitch *navigationSwitch;
@property (nonatomic, weak) UISwitch *librarySearchSwitch;
@property (nonatomic, weak) UISwitch *libraryCategoriesSwitch;
@property (nonatomic, weak) UISlider *levelSlider;
@property (nonatomic, weak) UISlider *tintSlider;
@end

@implementation LGPreviewController

- (instancetype)initWithKind:(LGPreviewKind)kind {
    self = [super init];
    if (self) {
        _kind = kind;
    }
    return self;
}

- (UILabel *)label:(NSString *)text style:(UIFontTextStyle)style {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    return label;
}

- (void)addPreview {
    UIImageView *image = [UIImageView new];
    image.contentMode = UIViewContentModeScaleAspectFill;
    image.clipsToBounds = YES;
    image.layer.cornerRadius = 30;
    image.layer.cornerCurve = kCACornerCurveContinuous;
    image.isAccessibilityElement = YES;
    image.accessibilityLabel = [@"Предпросмотр: " stringByAppendingString:self.title];
    self.previewImage = image;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[image]];
    row.axis = UILayoutConstraintAxisVertical;
    row.alignment = UIStackViewAlignmentCenter;
    [self.page addArrangedSubview:row];
    BOOL portrait = self.kind == LGPreviewClock || self.kind == LGPreviewLibrary;
    CGFloat aspect = portrait ? 1420.0 / 653.0 : (self.kind == LGPreviewAlerts ? 872.0 / 1092.0 :
        (self.kind == LGPreviewButtons ? 722.0 / 1092.0 : 1.0));
    [NSLayoutConstraint activateConstraints:@[
        [image.widthAnchor constraintEqualToAnchor:row.widthAnchor multiplier:portrait ? 0.60 : 1.0],
        [image.heightAnchor constraintEqualToAnchor:image.widthAnchor multiplier:aspect],
    ]];
}

- (UISlider *)addSliderWithTitle:(NSString *)title {
    [self.page addArrangedSubview:[self label:title style:UIFontTextStyleHeadline]];
    UISlider *slider = [UISlider new];
    slider.maximumValue = 100;
    slider.accessibilityLabel = title;
    [slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self action:@selector(commitSlider:)
     forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self.page addArrangedSubview:slider];
    return slider;
}

- (UISwitch *)addSwitchWithTitle:(NSString *)title accessibilityLabel:(NSString *)accessibilityLabel action:(SEL)action {
    UILabel *label = [self label:title style:UIFontTextStyleBody];
    label.isAccessibilityElement = NO;
    UISwitch *toggle = [UISwitch new];
    toggle.accessibilityLabel = accessibilityLabel;
    [toggle setContentCompressionResistancePriority:UILayoutPriorityRequired
                                            forAxis:UILayoutConstraintAxisHorizontal];
    [toggle addTarget:self action:action forControlEvents:UIControlEventValueChanged];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, toggle]];
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12;
    row.layoutMargins = UIEdgeInsetsMake(10, 18, 10, 18);
    row.layoutMarginsRelativeArrangement = YES;
    row.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    row.layer.cornerRadius = 24;
    row.layer.cornerCurve = kCACornerCurveContinuous;
    [self.page addArrangedSubview:row];
    return toggle;
}

- (UISwitch *)addGlassSwitchWithTitle:(NSString *)title accessibilityLabel:(NSString *)accessibilityLabel {
    return [self addSwitchWithTitle:title accessibilityLabel:accessibilityLabel action:@selector(glassSwitchChanged:)];
}

- (void)addPreviewControls {
    NSArray<NSString *> *titles = @[@"Оформление", @"Понижение прозрачности", @"Увеличение контраста"];
    NSArray<NSString *> *symbols = @[@"circle.lefthalf.filled", @"square.on.square", @"circle.righthalf.filled"];
    UIStackView *row = [UIStackView new];
    row.spacing = 4;
    row.distribution = UIStackViewDistributionFillEqually;
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    for (NSUInteger index = 0; index < titles.count; index++) {
        UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
        configuration.image = [UIImage systemImageNamed:symbols[index]];
        configuration.imagePlacement = NSDirectionalRectEdgeTop;
        configuration.imagePadding = 8;
        configuration.titleAlignment = UIButtonConfigurationTitleAlignmentCenter;
        configuration.title = titles[index];
        configuration.titleLineBreakMode = NSLineBreakByTruncatingTail;
        configuration.contentInsets = NSDirectionalEdgeInsetsMake(8, 2, 8, 2);
        UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
        button.tag = index;
        button.accessibilityLabel = titles[index];
        button.userInteractionEnabled = NO;
        button.accessibilityTraits = UIAccessibilityTraitStaticText;
        [row addArrangedSubview:button];
        [buttons addObject:button];
    }
    self.modeButtons = buttons;
    [self.page addArrangedSubview:row];

    if (self.kind == LGPreviewLibrary) {
        UIButton *alternate = [UIButton buttonWithType:UIButtonTypeSystem];
        [alternate addTarget:self action:@selector(toggleLibraryReference) forControlEvents:UIControlEventTouchUpInside];
        [self.page addArrangedSubview:alternate];
        self.libraryReferenceToggle = alternate;
    }
}

- (void)toggleLibraryReference {
    self.showsLibraryHome = !self.showsLibraryHome;
    [self updatePreview];
}

- (void)updateReferencePreview {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    NSString *name = LGReferenceNames()[self.kind];
    if (self.kind == LGPreviewMaterial && !dark) {
        name = @"material-light";
    } else if (self.kind == LGPreviewLibrary && self.showsLibraryHome) {
        name = @"library-home";
    }
    if (![self.previewImage.accessibilityIdentifier isEqualToString:name]) {
        NSBundle *bundle = [NSBundle bundleForClass:self.class];
        NSString *path = [bundle pathForResource:name ofType:@"jpg" inDirectory:@"Reference"];
        self.previewImage.image = path ? [UIImage imageWithContentsOfFile:path] : nil;
        self.previewImage.accessibilityIdentifier = name;
    }
    [self.libraryReferenceToggle setTitle:self.showsLibraryHome ? @"Показать библиотеку" : @"Показать экран «Домой»"
                                 forState:UIControlStateNormal];
    NSArray<NSString *> *values = @[dark ? @"тёмное" : @"светлое",
        UIAccessibilityIsReduceTransparencyEnabled() ? @"вкл." : @"выкл.", UIAccessibilityDarkerSystemColorsEnabled() ? @"вкл." : @"выкл."];
    for (NSUInteger index = 0; index < self.modeButtons.count; index++) {
        UIButton *button = self.modeButtons[index];
        UIButtonConfiguration *configuration = button.configuration;
        BOOL selected = index == 0 ? dark : index == 1 ? UIAccessibilityIsReduceTransparencyEnabled() : UIAccessibilityDarkerSystemColorsEnabled();
        NSArray<NSString *> *icons = @[@"circle.lefthalf.filled", @"square.on.square", @"circle.righthalf.filled"];
        UIImage *symbol = [[UIImage systemImageNamed:icons[index]] imageWithConfiguration:
            [UIImageSymbolConfiguration configurationWithPointSize:25 weight:UIImageSymbolWeightSemibold]];
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(56, 56)];
        configuration.image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            UIColor *fill = selected ? UIColor.systemBlueColor : UIColor.secondarySystemGroupedBackgroundColor;
            [fill setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 56, 56)] fill];
            UIImage *icon = [symbol imageWithTintColor:selected ? UIColor.whiteColor : UIColor.labelColor
                                        renderingMode:UIImageRenderingModeAlwaysOriginal];
            [icon drawAtPoint:CGPointMake((56 - icon.size.width) / 2, (56 - icon.size.height) / 2)];
        }];
        configuration.subtitle = values[index];
        button.configuration = configuration;
        button.accessibilityValue = values[index];
    }
}

- (void)addSettingsCaption:(NSString *)text {
    UILabel *caption = [self label:text style:UIFontTextStyleFootnote];
    caption.textColor = UIColor.secondaryLabelColor;
    [self.page addArrangedSubview:caption];
}

- (void)addApplicationsRow {
    UIButtonConfiguration *configuration = UIButtonConfiguration.grayButtonConfiguration;
    configuration.title = @"Приложения";
    configuration.image = [UIImage systemImageNamed:@"chevron.right"];
    configuration.imagePlacement = NSDirectionalRectEdgeTrailing;
    configuration.imagePadding = 12;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(12, 18, 12, 18);
    UIButton *row = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    row.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;
    [row addTarget:self action:@selector(showApplicationsScope) forControlEvents:UIControlEventTouchUpInside];
    [self.page addArrangedSubview:row];
    [self addSettingsCaption:@"Здесь можно посмотреть, где действует эффект."];
}

- (void)showApplicationsScope {
    NSString *scope = @"Эффект применяется внутри SpringBoard. Настройки для отдельных приложений пока недоступны.";
    if (self.kind == LGPreviewNavigation) {
        scope = @"Эффект применяется внутри раздела LiquidGlass16. Настройки для отдельных приложений пока недоступны.";
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Приложения" message:scope
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Готово" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)goBack {
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)glassSwitchChanged:(UISwitch *)sender {
    CFStringRef key = LGClockGlassEnabledKey();
    if (sender == self.libraryCategoriesSwitch) {
        key = LGLibraryCategoriesKey();
    } else if (sender == self.librarySearchSwitch) {
        key = LGLibrarySearchKey();
    } else if (sender == self.quickActionsSwitch) {
        key = LGQuickActionsGlassKey();
    } else if (sender == self.alertsSwitch) {
        key = LGAlertsGlassKey();
    } else if (sender == self.navigationSwitch) {
        key = LGNavigationGlassKey();
    }
    CFStringRef domain = LGGlassPreferencesDomain();
    CFPreferencesSetAppValue(key, sender.on ? kCFBooleanTrue : kCFBooleanFalse, domain);
    if (CFPreferencesAppSynchronize(domain) && !CFEqual(key, LGNavigationGlassKey())) {
        notify_post(LGGlassPreferencesChanged);
    }
    [self updatePreview];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @[@"Liquid Glass", @"Часы", @"Библиотека", @"Кнопки", @"Алерты", @"Навбар и Тулбар"][self.kind];
    self.view.backgroundColor = LGSettingsBackground();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.navigationItem.leftItemsSupplementBackButton = NO;
    UIButton *back = [UIButton buttonWithType:UIButtonTypeSystem];
    [back setImage:[UIImage systemImageNamed:@"chevron.left"
                           withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:21 weight:UIImageSymbolWeightBold]]
          forState:UIControlStateNormal];
    back.tintColor = UIColor.labelColor;
    back.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    back.layer.cornerRadius = 20;
    back.accessibilityLabel = @"Назад";
    back.frame = CGRectMake(0, 0, 40, 40);
    [back addTarget:self action:@selector(goBack) forControlEvents:UIControlEventTouchUpInside];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:back];
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    self.page = [UIStackView new];
    self.page.translatesAutoresizingMaskIntoConstraints = NO;
    self.page.axis = UILayoutConstraintAxisVertical;
    self.page.spacing = 16;
    [scroll addSubview:self.page];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    UILayoutGuide *content = scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [self.page.topAnchor constraintEqualToAnchor:content.topAnchor constant:38],
        [self.page.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-20],
        [self.page.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:15],
        [self.page.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-15],
        [self.page.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-30],
    ]];

    [self addPreview];
    [self addPreviewControls];
    if (self.kind == LGPreviewClock) {
        self.clockSwitch = [self addGlassSwitchWithTitle:@"Включить" accessibilityLabel:@"Включить стеклянные часы"];
    } else if (self.kind == LGPreviewLibrary) {
        self.libraryCategoriesSwitch = [self addGlassSwitchWithTitle:@"Категории" accessibilityLabel:@"Стекло в категориях"];
        self.librarySearchSwitch = [self addGlassSwitchWithTitle:@"Поиск" accessibilityLabel:@"Стекло в строке поиска"];
    }
    if (self.kind == LGPreviewButtons) {
        self.quickActionsSwitch = [self addGlassSwitchWithTitle:@"Включить"
                                            accessibilityLabel:@"Стекло на кнопках экрана блокировки"];
    }
    if (self.kind == LGPreviewAlerts) {
        self.alertsSwitch = [self addGlassSwitchWithTitle:@"Включить"
                                      accessibilityLabel:@"Стекло в системных алертах"];
    }
    if (self.kind == LGPreviewNavigation) {
        self.navigationSwitch = [self addGlassSwitchWithTitle:@"Включить"
                                          accessibilityLabel:@"Стекло панелей навигации"];
    }
    if (self.kind == LGPreviewClock || self.kind == LGPreviewButtons ||
        self.kind == LGPreviewAlerts || self.kind == LGPreviewNavigation) {
        [self addSettingsCaption:[NSString stringWithFormat:@"Включает эффект Liquid Glass для раздела «%@».", self.title]];
    }
    if (self.kind == LGPreviewButtons || self.kind == LGPreviewAlerts || self.kind == LGPreviewNavigation) {
        [self addApplicationsRow];
    }
    if (self.kind == LGPreviewMaterial) {
        self.levelSlider = [self addSliderWithTitle:@"Уровень стекла"];
        self.tintSlider = [self addSliderWithTitle:@"Тонировка"];
        [self addSettingsCaption:@"Прозрачный материал пропускает больше фона. Тонировка делает стекло менее прозрачным и повышает контраст."];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reduceTransparencyChanged:)
        name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reduceTransparencyChanged:)
        name:UIAccessibilityDarkerSystemColorsStatusDidChangeNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
    self.navigationSwitch.on = LGReadGlassEnabled(LGNavigationGlassKey());
    self.alertsSwitch.on = LGReadGlassEnabled(LGAlertsGlassKey());
    self.quickActionsSwitch.on = LGReadGlassEnabled(LGQuickActionsGlassKey());
    self.clockSwitch.on = LGReadGlassEnabled(LGClockGlassEnabledKey());
    self.libraryCategoriesSwitch.on = LGReadGlassEnabled(LGLibraryCategoriesKey());
    self.librarySearchSwitch.on = LGReadGlassEnabled(LGLibrarySearchKey());
    self.levelSlider.value = LGReadGlassPreference(CFSTR("GlassLevel")) * 100;
    self.tintSlider.value = LGReadGlassPreference(CFSTR("GlassTint")) * 100;
    [self updatePreview];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)reduceTransparencyChanged:(NSNotification *)notification {
    [self updatePreview];
}

- (void)updatePreview {
    [self updateReferencePreview];
    BOOL navigationEnabled = self.navigationSwitch ? self.navigationSwitch.on
        : LGReadGlassEnabled(LGNavigationGlassKey());
    LGUpdateNavigationAppearance(self, navigationEnabled);
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (self.previewImage &&
        [self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
        [self updatePreview];
    }
}

- (void)sliderChanged:(UISlider *)slider {
    if (!slider.tracking) {
        [self commitSlider:slider];
    }
}

- (void)commitSlider:(UISlider *)slider {
    CFStringRef key = slider == self.levelSlider ? CFSTR("GlassLevel") : CFSTR("GlassTint");
    double percent = round(LGNormalizeGlassPreference(key, slider.value) * 100.0);
    CFStringRef domain = LGGlassPreferencesDomain();
    CFPreferencesSetAppValue(key, (__bridge CFNumberRef)@(percent), domain);
    if (CFPreferencesAppSynchronize(domain)) {
        notify_post(LGGlassPreferencesChanged);
    }
}
@end

@interface LGSettingsController : PSListController
@end

@implementation LGSettingsController

- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)openMaterial { [self openPreview:LGPreviewMaterial]; }
- (void)openClock { [self openPreview:LGPreviewClock]; }
- (void)openLibrary { [self openPreview:LGPreviewLibrary]; }
- (void)openButtons { [self openPreview:LGPreviewButtons]; }
- (void)openAlerts { [self openPreview:LGPreviewAlerts]; }
- (void)openNavigation { [self openPreview:LGPreviewNavigation]; }

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LGUpdateNavigationAppearance(self, LGReadGlassEnabled(LGNavigationGlassKey()));
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = LGSettingsBackground();
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(navigationTransparencyChanged:)
        name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
}

- (void)navigationTransparencyChanged:(NSNotification *)notification {
    LGUpdateNavigationAppearance(self, LGReadGlassEnabled(LGNavigationGlassKey()));
}

- (void)openPreview:(LGPreviewKind)kind {
    [self pushController:[[LGPreviewController alloc] initWithKind:kind]];
}
@end
