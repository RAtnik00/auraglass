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

@interface LGPreviewBackdrop : UIView
@end

@implementation LGPreviewBackdrop
+ (Class)layerClass {
    return CAGradientLayer.class;
}
@end

@interface LGQuickActionPreviewButton : UIButton
@property (nonatomic) BOOL showsGlass;
@end

@implementation LGQuickActionPreviewButton

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    BOOL glass = self.showsGlass;
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    [UIView animateWithDuration:reduceMotion ? 0 : 0.15
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.superview.transform = glass && highlighted && !reduceMotion
            ? CGAffineTransformMakeScale(0.92, 0.92) : CGAffineTransformIdentity;
        self.backgroundColor = [UIColor.whiteColor colorWithAlphaComponent:
            highlighted ? (glass ? 0.30 : 0.15) : 0.0];
    } completion:nil];
}

@end

@interface LGPreviewController : PSViewController
@property (nonatomic) LGPreviewKind kind;
@property (nonatomic) double level;
@property (nonatomic) double tint;
@property (nonatomic, strong) NSMutableArray<UIVisualEffectView *> *surfaces;
@property (nonatomic, strong) NSMutableArray<UIView *> *tints;
@property (nonatomic, strong) UIStackView *page;
@property (nonatomic, weak) UIView *previewBackdrop;
@property (nonatomic) UIUserInterfaceStyle previewStyle;
@property (nonatomic) BOOL previewTransparency;
@property (nonatomic) BOOL previewContrast;
@property (nonatomic) BOOL showsLivePreview;
@property (nonatomic) BOOL showsLibraryHome;
@property (nonatomic, weak) UIButton *referenceButton;
@property (nonatomic, weak) UIStackView *liveSample;
@property (nonatomic, weak) UIButton *previewToggle;
@property (nonatomic, weak) UIButton *libraryReferenceToggle;
@property (nonatomic, strong) NSArray<UIButton *> *modeButtons;
@property (nonatomic, weak) UISwitch *clockSwitch;
@property (nonatomic, weak) UISwitch *quickActionsSwitch;
@property (nonatomic, weak) UISwitch *alertsSwitch;
@property (nonatomic, weak) UISwitch *navigationSwitch;
@property (nonatomic, weak) UIScrollView *navigationPreviewScroll;
@property (nonatomic, weak) UIVisualEffectView *previewNavigationBar;
@property (nonatomic, weak) UIVisualEffectView *previewToolbar;
@property (nonatomic, strong) NSArray<UILabel *> *navigationCards;
@property (nonatomic, weak) UIView *alertPreview;
@property (nonatomic, weak) UILabel *alertTitle;
@property (nonatomic, weak) UIButton *reopenAlertButton;
@property (nonatomic, strong) NSArray<LGQuickActionPreviewButton *> *quickActionButtons;
@property (nonatomic, weak) UISwitch *librarySearchSwitch;
@property (nonatomic, weak) UISwitch *libraryCategoriesSwitch;
@property (nonatomic, weak) UIView *librarySearchSurface;
@property (nonatomic, weak) UISlider *levelSlider;
@property (nonatomic, weak) UISlider *tintSlider;
@end

@implementation LGPreviewController

- (instancetype)initWithKind:(LGPreviewKind)kind {
    self = [super init];
    if (self) {
        _kind = kind;
        _surfaces = [NSMutableArray array];
        _tints = [NSMutableArray array];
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

- (UIView *)surfaceWithText:(NSString *)text height:(CGFloat)height style:(UIFontTextStyle)style {
    UIView *surface = [UIView new];
    surface.layer.cornerRadius = 22;
    surface.layer.cornerCurve = kCACornerCurveContinuous;
    surface.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:0.55].CGColor;
    surface.layer.borderWidth = 1;
    surface.clipsToBounds = YES;

    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:
        [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial]];
    UIView *tint = [UIView new];
    for (UIView *layer in @[blur, tint]) {
        layer.frame = surface.bounds;
        layer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [surface addSubview:layer];
    }
    [self.surfaces addObject:blur];
    [self.tints addObject:tint];

    UILabel *label = [self label:text style:style];
    label.textAlignment = NSTextAlignmentCenter;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [surface addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:surface.topAnchor constant:8],
        [label.bottomAnchor constraintEqualToAnchor:surface.bottomAnchor constant:-8],
        [label.leadingAnchor constraintEqualToAnchor:surface.leadingAnchor constant:8],
        [label.trailingAnchor constraintEqualToAnchor:surface.trailingAnchor constant:-8],
        [surface.heightAnchor constraintGreaterThanOrEqualToConstant:height],
    ]];
    return surface;
}

- (LGQuickActionPreviewButton *)addQuickActionWithSymbol:(NSString *)symbol
                                                    label:(NSString *)label
                                                      row:(UIStackView *)row {
    UIView *surface = [self surfaceWithText:@"" height:64 style:UIFontTextStyleBody];
    surface.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.75];
    surface.layer.cornerRadius = 32;
    [row addArrangedSubview:surface];

    LGQuickActionPreviewButton *button = [LGQuickActionPreviewButton new];
    button.accessibilityLabel = label;
    button.accessibilityHint = @"Предпросмотр нажатия";
    [button setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    button.tintColor = UIColor.whiteColor;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [surface addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [surface.widthAnchor constraintEqualToConstant:64],
        [button.topAnchor constraintEqualToAnchor:surface.topAnchor],
        [button.bottomAnchor constraintEqualToAnchor:surface.bottomAnchor],
        [button.leadingAnchor constraintEqualToAnchor:surface.leadingAnchor],
        [button.trailingAnchor constraintEqualToAnchor:surface.trailingAnchor],
    ]];
    return button;
}

- (void)addQuickActionsPreviewToStack:(UIStackView *)sample {
    UIStackView *controls = [UIStackView new];
    controls.spacing = 24;
    UIStackView *wrapper = [[UIStackView alloc] initWithArrangedSubviews:@[controls]];
    wrapper.axis = UILayoutConstraintAxisVertical;
    wrapper.alignment = UIStackViewAlignmentCenter;
    wrapper.layoutMargins = UIEdgeInsetsMake(24, 0, 24, 0);
    wrapper.layoutMarginsRelativeArrangement = YES;
    [sample addArrangedSubview:wrapper];
    self.quickActionButtons = @[
        [self addQuickActionWithSymbol:@"flashlight.on.fill" label:@"Фонарик" row:controls],
        [self addQuickActionWithSymbol:@"camera.fill" label:@"Камера" row:controls],
    ];
}

- (UIButton *)alertPreviewButtonWithTitle:(NSString *)title action:(SEL)action prominent:(BOOL)prominent {
    UIButtonConfiguration *configuration = prominent ? UIButtonConfiguration.filledButtonConfiguration
        : UIButtonConfiguration.tintedButtonConfiguration;
    configuration.title = title;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    NSLayoutConstraint *minimumHeight = [button.heightAnchor constraintGreaterThanOrEqualToConstant:44];
    minimumHeight.priority = UILayoutPriorityRequired - 1;
    minimumHeight.active = YES;
    return button;
}

- (void)addAlertPreviewToStack:(UIStackView *)sample {
    UIView *dialog = [self surfaceWithText:@"" height:0 style:UIFontTextStyleBody];
    self.alertPreview = dialog;
    UILabel *title = [self label:@"Удалить фото?" style:UIFontTextStyleHeadline];
    title.accessibilityTraits |= UIAccessibilityTraitHeader;
    self.alertTitle = title;
    UILabel *message = [self label:@"Фото будет удалено со всех устройств." style:UIFontTextStyleSubheadline];

    UIButton *cancel = [self alertPreviewButtonWithTitle:@"Отменить" action:@selector(closeAlertPreview) prominent:NO];
    UIButton *save = [self alertPreviewButtonWithTitle:@"Удалить" action:@selector(closeAlertPreview) prominent:YES];
    UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[cancel, save]];
    actions.spacing = 8;
    actions.distribution = UIStackViewDistributionFillEqually;
    if (UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)) {
        actions.axis = UILayoutConstraintAxisVertical;
    }

    UIStackView *contents = [[UIStackView alloc] initWithArrangedSubviews:@[title, message, actions]];
    contents.axis = UILayoutConstraintAxisVertical;
    contents.spacing = 12;
    contents.translatesAutoresizingMaskIntoConstraints = NO;
    [dialog addSubview:contents];
    NSLayoutConstraint *bottom = [contents.bottomAnchor constraintEqualToAnchor:dialog.bottomAnchor constant:-16];
    // A hidden arranged subview collapses to zero height.
    bottom.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [contents.topAnchor constraintEqualToAnchor:dialog.topAnchor constant:16],
        bottom,
        [contents.leadingAnchor constraintEqualToAnchor:dialog.leadingAnchor constant:16],
        [contents.trailingAnchor constraintEqualToAnchor:dialog.trailingAnchor constant:-16],
    ]];

    UIButton *reopen = [self alertPreviewButtonWithTitle:@"Показать снова" action:@selector(reopenAlertPreview) prominent:YES];
    [sample addArrangedSubview:dialog];
    [sample addArrangedSubview:reopen];
    reopen.hidden = YES;
    self.reopenAlertButton = reopen;
}

- (void)closeAlertPreview {
    self.alertPreview.hidden = YES;
    self.reopenAlertButton.hidden = NO;
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.reopenAlertButton);
}

- (void)reopenAlertPreview {
    self.reopenAlertButton.hidden = YES;
    self.alertPreview.hidden = NO;
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.alertTitle);
}

- (void)filterNavigationPreview:(UISearchTextField *)search {
    for (UILabel *card in self.navigationCards) {
        card.superview.hidden = search.text.length && ![card.text localizedCaseInsensitiveContainsString:search.text];
    }
}

- (UIVisualEffectView *)navigationPreviewBarWithContent:(UIView *)content {
    UIVisualEffectView *bar = [UIVisualEffectView new];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    bar.layer.cornerRadius = 18;
    bar.layer.cornerCurve = kCACornerCurveContinuous;
    bar.clipsToBounds = YES;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [bar.contentView addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:bar.contentView.leadingAnchor constant:12],
        [content.trailingAnchor constraintEqualToAnchor:bar.contentView.trailingAnchor constant:-12],
        [content.topAnchor constraintEqualToAnchor:bar.contentView.topAnchor constant:8],
        [content.bottomAnchor constraintEqualToAnchor:bar.contentView.bottomAnchor constant:-8],
        [bar.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    return bar;
}

- (void)addNavigationPreviewToStack:(UIStackView *)sample {
    UIView *frame = [UIView new];
    [sample addArrangedSubview:frame];

    UIScrollView *previewScroll = [UIScrollView new];
    self.navigationPreviewScroll = previewScroll;
    previewScroll.translatesAutoresizingMaskIntoConstraints = NO;
    previewScroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    previewScroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [frame addSubview:previewScroll];

    UILabel *title = [self label:@"Маршруты" style:UIFontTextStyleHeadline];
    title.textAlignment = NSTextAlignmentCenter;
    title.accessibilityTraits |= UIAccessibilityTraitHeader;
    UISearchTextField *search = [UISearchTextField new];
    search.placeholder = @"Поиск";
    search.accessibilityLabel = @"Поиск по маршрутам в превью";
    [search addTarget:self action:@selector(filterNavigationPreview:) forControlEvents:UIControlEventEditingChanged];
    UIVisualEffectView *top = [self navigationPreviewBarWithContent:title];
    UIVisualEffectView *bottom = [self navigationPreviewBarWithContent:search];
    self.previewNavigationBar = top;
    self.previewToolbar = bottom;
    [frame addSubview:top];
    [frame addSubview:bottom];

    UIStackView *cards = [UIStackView new];
    cards.axis = UILayoutConstraintAxisVertical;
    cards.spacing = 10;
    cards.translatesAutoresizingMaskIntoConstraints = NO;
    [previewScroll addSubview:cards];
    NSArray *names = @[@"Северный берег", @"Сосновая тропа", @"Речной маршрут", @"Каменный мыс"];
    NSArray *colors = @[UIColor.systemTealColor, UIColor.systemGreenColor,
                        UIColor.systemIndigoColor, UIColor.systemOrangeColor];
    NSMutableArray *labels = [NSMutableArray array];
    for (NSUInteger index = 0; index < names.count; index++) {
        UILabel *label = [self label:names[index] style:UIFontTextStyleTitle2];
        label.textColor = UIColor.whiteColor;
        UIStackView *card = [[UIStackView alloc] initWithArrangedSubviews:@[label]];
        card.axis = UILayoutConstraintAxisVertical;
        card.layoutMargins = UIEdgeInsetsMake(20, 14, 20, 14);
        card.layoutMarginsRelativeArrangement = YES;
        card.backgroundColor = [colors[index] colorWithAlphaComponent:0.88];
        card.layer.cornerRadius = 16;
        card.layer.cornerCurve = kCACornerCurveContinuous;
        [cards addArrangedSubview:card];
        [labels addObject:label];
    }
    self.navigationCards = labels;

    UILayoutGuide *content = previewScroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [frame.heightAnchor constraintGreaterThanOrEqualToConstant:260],
        [previewScroll.topAnchor constraintEqualToAnchor:frame.topAnchor],
        [previewScroll.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor],
        [previewScroll.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor],
        [previewScroll.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor],
        [cards.topAnchor constraintEqualToAnchor:content.topAnchor],
        [cards.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [cards.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [cards.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [cards.widthAnchor constraintEqualToAnchor:previewScroll.frameLayoutGuide.widthAnchor],
        [top.topAnchor constraintEqualToAnchor:frame.topAnchor],
        [top.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor],
        [top.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor],
        [bottom.bottomAnchor constraintEqualToAnchor:frame.bottomAnchor],
        [bottom.leadingAnchor constraintEqualToAnchor:frame.leadingAnchor],
        [bottom.trailingAnchor constraintEqualToAnchor:frame.trailingAnchor],
        [bottom.topAnchor constraintGreaterThanOrEqualToAnchor:top.bottomAnchor constant:80],
    ]];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIScrollView *scroll = self.navigationPreviewScroll;
    if (scroll && self.previewNavigationBar && self.previewToolbar) {
        UIEdgeInsets insets = UIEdgeInsetsMake(CGRectGetHeight(self.previewNavigationBar.bounds) + 10, 0,
                                              CGRectGetHeight(self.previewToolbar.bounds) + 10, 0);
        if (!UIEdgeInsetsEqualToEdgeInsets(scroll.contentInset, insets)) {
            BOOL initialLayout = UIEdgeInsetsEqualToEdgeInsets(scroll.contentInset, UIEdgeInsetsZero);
            scroll.contentInset = insets;
            if (initialLayout) {
                scroll.contentOffset = CGPointMake(0, -insets.top);
            }
        }
    }
}

- (void)addPreview {
    LGPreviewBackdrop *background = [LGPreviewBackdrop new];
    self.previewBackdrop = background;
    background.layer.cornerRadius = 30;
    background.layer.cornerCurve = kCACornerCurveContinuous;
    background.clipsToBounds = YES;
    CAGradientLayer *gradient = (CAGradientLayer *)background.layer;
    gradient.colors = @[
        (id)[UIColor colorWithRed:0.10 green:0.27 blue:0.48 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.35 green:0.68 blue:0.67 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.89 green:0.65 blue:0.40 alpha:1].CGColor,
    ];
    gradient.startPoint = CGPointMake(0, 0);
    gradient.endPoint = CGPointMake(1, 1);
    UIStackView *previewRow = [[UIStackView alloc] initWithArrangedSubviews:@[background]];
    previewRow.axis = UILayoutConstraintAxisVertical;
    previewRow.alignment = UIStackViewAlignmentCenter;
    [self.page addArrangedSubview:previewRow];
    BOOL portrait = self.kind == LGPreviewClock || self.kind == LGPreviewLibrary;
    CGFloat aspect = portrait ? 1420.0 / 653.0 : (self.kind == LGPreviewAlerts ? 0.8 :
        (self.kind == LGPreviewButtons ? 722.0 / 1092.0 : 1.0));
    [background.widthAnchor constraintEqualToAnchor:previewRow.widthAnchor
                                         multiplier:portrait ? 0.60 : 1.0].active = YES;
    NSLayoutConstraint *aspectConstraint = [background.heightAnchor constraintEqualToAnchor:background.widthAnchor
                                                                                 multiplier:aspect];
    aspectConstraint.priority = UILayoutPriorityDefaultHigh;
    aspectConstraint.active = YES;

    UIStackView *sample = [UIStackView new];
    sample.axis = UILayoutConstraintAxisVertical;
    sample.spacing = 12;
    sample.translatesAutoresizingMaskIntoConstraints = NO;
    [background addSubview:sample];
    self.liveSample = sample;
    [NSLayoutConstraint activateConstraints:@[
        [sample.topAnchor constraintEqualToAnchor:background.topAnchor constant:28],
        [sample.bottomAnchor constraintEqualToAnchor:background.bottomAnchor constant:-28],
        [sample.leadingAnchor constraintEqualToAnchor:background.leadingAnchor constant:20],
        [sample.trailingAnchor constraintEqualToAnchor:background.trailingAnchor constant:-20],
    ]];

    if (self.kind == LGPreviewNavigation) {
        [self addNavigationPreviewToStack:sample];
    } else if (self.kind == LGPreviewAlerts) {
        [self addAlertPreviewToStack:sample];
    } else if (self.kind == LGPreviewButtons) {
        [self addQuickActionsPreviewToStack:sample];
    } else if (self.kind == LGPreviewClock) {
        [sample addArrangedSubview:[self surfaceWithText:@"9:41" height:124 style:UIFontTextStyleLargeTitle]];
    } else if (self.kind == LGPreviewLibrary) {
        UIView *search = [self surfaceWithText:@"Поиск приложений" height:48 style:UIFontTextStyleBody];
        [sample addArrangedSubview:search];
        self.librarySearchSurface = search;
        UIStackView *categories = [UIStackView new];
        categories.axis = UILayoutConstraintAxisVertical;
        categories.spacing = 10;
        for (NSString *name in @[@"Продуктивность", @"Развлечения"]) {
            [categories addArrangedSubview:[self surfaceWithText:name height:68 style:UIFontTextStyleHeadline]];
        }
        [sample addArrangedSubview:categories];
    } else {
        [sample addArrangedSubview:[self surfaceWithText:@"Образец материала" height:106 style:UIFontTextStyleTitle2]];
        [sample addArrangedSubview:[self surfaceWithText:@"Поиск" height:46 style:UIFontTextStyleBody]];
    }
    UIButton *reference = [UIButton new];
    reference.translatesAutoresizingMaskIntoConstraints = NO;
    reference.accessibilityLabel = [@"Образец: " stringByAppendingString:self.title];
    reference.accessibilityHint = @"Открывает живое превью";
    reference.imageView.contentMode = UIViewContentModeScaleToFill;
    [reference addTarget:self action:@selector(showLivePreview) forControlEvents:UIControlEventTouchUpInside];
    [background addSubview:reference];
    [NSLayoutConstraint activateConstraints:@[
        [reference.topAnchor constraintEqualToAnchor:background.topAnchor],
        [reference.bottomAnchor constraintEqualToAnchor:background.bottomAnchor],
        [reference.leadingAnchor constraintEqualToAnchor:background.leadingAnchor],
        [reference.trailingAnchor constraintEqualToAnchor:background.trailingAnchor],
    ]];
    self.referenceButton = reference;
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
        [button addTarget:self action:@selector(changePreviewMode:) forControlEvents:UIControlEventTouchUpInside];
        [row addArrangedSubview:button];
        [buttons addObject:button];
    }
    self.modeButtons = buttons;
    [self.page addArrangedSubview:row];

    UIButton *previewToggle = [UIButton buttonWithType:UIButtonTypeSystem];
    [previewToggle addTarget:self action:@selector(toggleReferencePreview) forControlEvents:UIControlEventTouchUpInside];
    [self.page addArrangedSubview:previewToggle];
    self.previewToggle = previewToggle;
    if (self.kind == LGPreviewLibrary) {
        UIButton *alternate = [UIButton buttonWithType:UIButtonTypeSystem];
        [alternate addTarget:self action:@selector(toggleLibraryReference) forControlEvents:UIControlEventTouchUpInside];
        [self.page addArrangedSubview:alternate];
        self.libraryReferenceToggle = alternate;
    }
}

- (void)showLivePreview {
    self.showsLivePreview = YES;
    [self updatePreview];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, self.liveSample);
}

- (void)toggleReferencePreview {
    self.showsLivePreview = !self.showsLivePreview;
    [self updatePreview];
}

- (void)toggleLibraryReference {
    self.showsLibraryHome = !self.showsLibraryHome;
    self.showsLivePreview = NO;
    [self updatePreview];
}

- (void)changePreviewMode:(UIButton *)sender {
    if (sender.tag == 0) {
        UIUserInterfaceStyle current = self.previewStyle ?: self.traitCollection.userInterfaceStyle;
        self.previewStyle = current == UIUserInterfaceStyleDark ? UIUserInterfaceStyleLight : UIUserInterfaceStyleDark;
    } else if (sender.tag == 1) {
        self.previewTransparency = !self.previewTransparency;
    } else {
        self.previewContrast = !self.previewContrast;
    }
    [self showLivePreview];
}

- (void)updateReferencePreview {
    BOOL dark = (self.previewStyle ?: self.traitCollection.userInterfaceStyle) == UIUserInterfaceStyleDark;
    NSString *name = LGReferenceNames()[self.kind];
    if (self.kind == LGPreviewMaterial && !dark) {
        name = @"material-light";
    } else if (self.kind == LGPreviewLibrary && self.showsLibraryHome) {
        name = @"library-home";
    }
    // Load the cropped preview from the preference bundle, not the Settings app.
    NSBundle *bundle = [NSBundle bundleForClass:self.class];
    if (![[self.referenceButton accessibilityIdentifier] isEqualToString:name]) {
        NSString *path = [bundle pathForResource:name ofType:@"jpg" inDirectory:@"Reference"];
        [self.referenceButton setBackgroundImage:path ? [UIImage imageWithContentsOfFile:path] : nil
                                        forState:UIControlStateNormal];
        self.referenceButton.accessibilityIdentifier = name;
    }
    BOOL showReference = !self.showsLivePreview && [self.referenceButton backgroundImageForState:UIControlStateNormal];
    self.referenceButton.hidden = !showReference;
    self.liveSample.hidden = showReference;
    [self.previewToggle setTitle:showReference ? @"Живое превью" : @"Образец из референса" forState:UIControlStateNormal];
    [self.libraryReferenceToggle setTitle:self.showsLibraryHome ? @"Показать библиотеку" : @"Показать экран «Домой»"
                                 forState:UIControlStateNormal];
    NSArray<NSString *> *values = @[dark ? @"тёмное" : @"светлое",
        self.previewTransparency ? @"вкл." : @"выкл.", self.previewContrast ? @"вкл." : @"выкл."];
    for (NSUInteger index = 0; index < self.modeButtons.count; index++) {
        UIButton *button = self.modeButtons[index];
        UIButtonConfiguration *configuration = button.configuration;
        BOOL selected = index == 0 ? dark : index == 1 ? self.previewTransparency : self.previewContrast;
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
    self.showsLivePreview = YES;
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
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
    self.level = LGReadGlassPreference(CFSTR("GlassLevel"));
    self.tint = LGReadGlassPreference(CFSTR("GlassTint"));
    self.navigationSwitch.on = LGReadGlassEnabled(LGNavigationGlassKey());
    self.alertsSwitch.on = LGReadGlassEnabled(LGAlertsGlassKey());
    self.quickActionsSwitch.on = LGReadGlassEnabled(LGQuickActionsGlassKey());
    self.clockSwitch.on = LGReadGlassEnabled(LGClockGlassEnabledKey());
    self.libraryCategoriesSwitch.on = LGReadGlassEnabled(LGLibraryCategoriesKey());
    self.librarySearchSwitch.on = LGReadGlassEnabled(LGLibrarySearchKey());
    self.levelSlider.value = self.level * 100;
    self.tintSlider.value = self.tint * 100;
    [self updatePreview];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)reduceTransparencyChanged:(NSNotification *)notification {
    [self updatePreview];
}

- (BOOL)isGlassEnabledForSurface:(UIView *)surface {
    if (self.kind == LGPreviewClock) {
        return self.clockSwitch.on;
    }
    if (self.kind == LGPreviewLibrary) {
        return surface == self.librarySearchSurface ? self.librarySearchSwitch.on : self.libraryCategoriesSwitch.on;
    }
    if (self.kind == LGPreviewAlerts) {
        return self.alertsSwitch.on;
    }
    return self.kind != LGPreviewButtons || self.quickActionsSwitch.on;
}

- (void)updatePreview {
    self.previewBackdrop.overrideUserInterfaceStyle = self.previewStyle;
    [self updateReferencePreview];
    BOOL opaque = self.previewTransparency || UIAccessibilityIsReduceTransparencyEnabled();
    BOOL contrast = self.previewContrast;
    BOOL navigationEnabled = self.navigationSwitch ? self.navigationSwitch.on
        : LGReadGlassEnabled(LGNavigationGlassKey());
    LGUpdateNavigationAppearance(self, navigationEnabled);

    UIColor *outline = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
        return [(dark ? UIColor.whiteColor : UIColor.blackColor)
            colorWithAlphaComponent:contrast ? 0.88 : 0.35];
    }];
    // CALayer stores resolved colors, so resolve against the sample's chosen style.
    UITraitCollection *traits = self.previewBackdrop.traitCollection;
    if (self.previewStyle != UIUserInterfaceStyleUnspecified) {
        traits = [UITraitCollection traitCollectionWithUserInterfaceStyle:
            self.previewBackdrop.overrideUserInterfaceStyle];
    }
    UIColor *borderColor = [outline resolvedColorWithTraitCollection:traits];

    if (self.previewNavigationBar && self.previewToolbar) {
        BOOL glass = navigationEnabled && !opaque;
        for (UIVisualEffectView *bar in @[self.previewNavigationBar, self.previewToolbar]) {
            bar.effect = glass ? [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial] : nil;
            bar.backgroundColor = glass ? UIColor.clearColor : UIColor.secondarySystemGroupedBackgroundColor;
            bar.layer.borderColor = borderColor.CGColor;
            bar.layer.borderWidth = contrast ? 2 : 0;
        }
    }
    self.alertPreview.backgroundColor = self.alertsSwitch.on ? UIColor.clearColor : UIColor.systemBackgroundColor;
    for (LGQuickActionPreviewButton *button in self.quickActionButtons) {
        button.showsGlass = self.quickActionsSwitch.on && !opaque && self.level > 0;
        button.superview.backgroundColor = button.showsGlass ? UIColor.clearColor
            : [UIColor colorWithWhite:0.12 alpha:1.0];
    }
    for (UIVisualEffectView *surface in self.surfaces) {
        surface.hidden = ![self isGlassEnabledForSurface:surface.superview] || opaque || self.level == 0;
        surface.effect = [UIBlurEffect effectWithStyle:self.level >= 0.5
            ? UIBlurEffectStyleSystemUltraThinMaterial : UIBlurEffectStyleSystemMaterial];
    }
    CGFloat opacity = opaque ? 1 : 1 - self.level * (0.86 - 0.62 * self.tint);
    if (contrast && !opaque) {
        opacity = MAX(opacity, 0.78);
    }
    for (UIView *tint in self.tints) {
        tint.hidden = ![self isGlassEnabledForSurface:tint.superview];
        tint.superview.layer.borderColor = borderColor.CGColor;
        tint.superview.layer.borderWidth = tint.hidden ? 0 : (contrast ? 2 : 1);
        tint.backgroundColor = [UIColor.systemBackgroundColor colorWithAlphaComponent:opacity];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (self.previewBackdrop &&
        [self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
        [self updatePreview];
    }
}

- (void)sliderChanged:(UISlider *)slider {
    self.showsLivePreview = YES;
    if (slider == self.levelSlider) {
        self.level = slider.value / 100.0;
    } else {
        self.tint = slider.value / 100.0;
    }
    [self updatePreview];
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
    self.tableView.backgroundColor = LGSettingsBackground();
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
