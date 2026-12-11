#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <notify.h>
#import <SpringBoardServices/SBSRelaunchAction.h>
#import <FrontBoardServices/FBSSystemService.h>
#import "../GlassPreferences.h"
#import "../LGGlassView.h"
#import "../LGMaterialPresets.h"
#import "../LGSettingsReset.h"
#import "../LiveRenderer/Backdrop.h"

static NSString *LGL10n(NSString *key) {
    if (!key.length) return key;
    static NSBundle *translations;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *bundle = [NSBundle bundleWithIdentifier:@"io.github.ratnik00.auraglass.preferences"];
        if (!bundle) bundle = [NSBundle bundleForClass:NSClassFromString(@"LGSettingsController")];
        NSString *language = [NSBundle preferredLocalizationsFromArray:@[@"en", @"uk", @"be", @"pl", @"ru"]
                                                      forPreferences:NSLocale.preferredLanguages].firstObject ?: @"en";
        NSString *path = [bundle pathForResource:language ofType:@"lproj"];
        if (path) translations = [NSBundle bundleWithPath:path];
    });
    return [translations localizedStringForKey:key value:key table:nil] ?: key;
}

static UILabel *LGSettingsLabel(NSString *text, UIFontTextStyle style, UIColor *color) {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.numberOfLines = 0;
    return label;
}

// Signature verified against the iOS private UIKit header; format 2 is the
// default Home Screen icon. Keep a fallback when this optional API is absent.
@interface UIImage (LGSystemApplicationIcon)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)identifier format:(NSUInteger)format scale:(CGFloat)scale;
@end

static UIImage *LGPreviewApplicationImage(NSString *symbol) {
    static NSDictionary<NSString *, NSString *> *identifiers;
    static NSCache<NSString *, UIImage *> *images;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        identifiers = @{@"phone.fill": @"com.apple.mobilephone", @"safari.fill": @"com.apple.mobilesafari",
            @"message.fill": @"com.apple.MobileSMS", @"music.note": @"com.apple.Music",
            @"waveform": @"com.apple.VoiceMemos", @"ruler.fill": @"com.apple.measure",
            @"magnifyingglass": @"com.apple.Magnifier", @"plus.forwardslash.minus": @"com.apple.calculator",
            @"note.text": @"com.apple.mobilenotes"};
        images = [NSCache new];
    });
    NSString *identifier = identifiers[symbol];
    if (!identifier) return nil;
    UIImage *image = [images objectForKey:identifier];
    if (image) return image;
    if (![UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) return nil;
    @try {
        image = [UIImage _applicationIconImageForBundleIdentifier:identifier format:2 scale:UIScreen.mainScreen.scale];
    } @catch (__unused NSException *exception) { return nil; }
    if (image) [images setObject:image forKey:identifier];
    return image;
}

static UIView *LGPreviewIcon(NSString *symbol, UIColor *color) {
    UIView *icon = [UIView new];
    UIImage *applicationImage = LGPreviewApplicationImage(symbol);
    icon.backgroundColor = applicationImage ? UIColor.clearColor : color;
    icon.clipsToBounds = YES;
    // Application icon images already carry their native icon mask.
    icon.layer.cornerRadius = applicationImage ? 0 : 8;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *glyph = [[UIImageView alloc] initWithImage:applicationImage ?: [UIImage systemImageNamed:symbol]];
    glyph.tintColor = UIColor.whiteColor;
    glyph.contentMode = UIViewContentModeScaleAspectFit;
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    [icon addSubview:glyph];
    CGFloat glyphScale = applicationImage ? 1.0 : 0.57;
    [NSLayoutConstraint activateConstraints:@[
        [glyph.centerXAnchor constraintEqualToAnchor:icon.centerXAnchor],
        [glyph.centerYAnchor constraintEqualToAnchor:icon.centerYAnchor],
        [glyph.widthAnchor constraintEqualToAnchor:icon.widthAnchor multiplier:glyphScale],
        [glyph.heightAnchor constraintEqualToAnchor:icon.heightAnchor multiplier:glyphScale],
        [icon.widthAnchor constraintEqualToAnchor:icon.heightAnchor],
    ]];
    return icon;
}

static UIView *LGPreviewIconRowWithSpacing(NSArray<NSString *> *symbols, NSArray<UIColor *> *colors, CGFloat size, CGFloat spacing) {
    UIView *holder = [UIView new];
    NSMutableArray *icons = [NSMutableArray array];
    for (NSUInteger i = 0; i < symbols.count; ++i) [icons addObject:LGPreviewIcon(symbols[i], colors[i])];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:icons];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = spacing;
    row.distribution = UIStackViewDistributionFillEqually;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [holder addSubview:row];
    NSLayoutConstraint *preferredSize = [row.heightAnchor constraintEqualToConstant:size];
    preferredSize.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [row.topAnchor constraintGreaterThanOrEqualToAnchor:holder.topAnchor],
        [row.bottomAnchor constraintLessThanOrEqualToAnchor:holder.bottomAnchor],
        [row.centerYAnchor constraintEqualToAnchor:holder.centerYAnchor],
        [row.centerXAnchor constraintEqualToAnchor:holder.centerXAnchor],
        [row.leadingAnchor constraintGreaterThanOrEqualToAnchor:holder.leadingAnchor],
        [row.trailingAnchor constraintLessThanOrEqualToAnchor:holder.trailingAnchor],
        [row.heightAnchor constraintGreaterThanOrEqualToConstant:20],
        [row.heightAnchor constraintLessThanOrEqualToConstant:size], preferredSize,
    ]];
    return holder;
}

static UIView *LGPreviewIconRow(NSArray<NSString *> *symbols, NSArray<UIColor *> *colors, CGFloat size) {
    return LGPreviewIconRowWithSpacing(symbols, colors, size, 10);
}

// Decorative samples share the production glass view; glyphs and text remain
// above both materials while their backgrounds crossfade independently.
@interface LGSettingsPreview : UIView
@property (nonatomic, strong) CAGradientLayer *gradient;
@property (nonatomic, strong) UIView *stage;
@property (nonatomic, strong) LGGlassView *glass;
@property (nonatomic, strong) UIVisualEffectView *nativeCard;
@property (nonatomic, strong) UIView *sampleContent;
@property (nonatomic, strong) UILabel *caption;
@property (nonatomic, copy) NSArray<NSLayoutConstraint *> *sampleConstraints;
@property (nonatomic) CGFloat sampleRadius;
@property (nonatomic) int rendererToken;
@property (nonatomic) BOOL comparingStock;
@property (nonatomic) LGMaterialSection materialSection;
- (void)refresh;
- (void)endComparison;
@end

@implementation LGSettingsPreview
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.rendererToken = -1;
    self.userInteractionEnabled = YES;
    self.stage = [UIView new];
    self.stage.translatesAutoresizingMaskIntoConstraints = NO;
    self.stage.layer.cornerRadius = 28;
    self.stage.layer.cornerCurve = kCACornerCurveContinuous;
    self.stage.clipsToBounds = YES;
    self.stage.isAccessibilityElement = YES;
    self.stage.accessibilityHint = LGL10n(@"Удерживайте для сравнения. Также доступно действие сравнения в меню VoiceOver.");
    UILongPressGestureRecognizer *compare = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(compareHeld:)];
    compare.minimumPressDuration = 0.18;
    compare.allowableMovement = 10;
    [self.stage addGestureRecognizer:compare];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applicationWillResignActive:)
        name:UIApplicationWillResignActiveNotification object:nil];
    [self addSubview:self.stage];
    self.gradient = [CAGradientLayer layer];
    self.gradient.startPoint = CGPointMake(0.0, 0.1);
    self.gradient.endPoint = CGPointMake(1.0, 0.9);
    [self.stage.layer addSublayer:self.gradient];
    self.nativeCard = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    self.nativeCard.translatesAutoresizingMaskIntoConstraints = NO;
    self.nativeCard.clipsToBounds = YES;
    self.nativeCard.layer.cornerCurve = kCACornerCurveContinuous;
    [self.stage addSubview:self.nativeCard];
    self.glass = [[LGGlassView alloc] initWithFrame:CGRectZero];
    self.glass.translatesAutoresizingMaskIntoConstraints = NO;
    self.glass.suppressWallpaperRevealAnimation = YES;
    self.glass.suppressAdaptiveTintAnimation = YES;
    self.glass.layer.shadowOpacity = 0;
    [self.stage addSubview:self.glass];
    self.caption = LGSettingsLabel(@"", UIFontTextStyleFootnote, UIColor.secondaryLabelColor);
    self.caption.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:self.caption];
    [NSLayoutConstraint activateConstraints:@[
        [self.nativeCard.leadingAnchor constraintEqualToAnchor:self.glass.leadingAnchor],
        [self.nativeCard.trailingAnchor constraintEqualToAnchor:self.glass.trailingAnchor],
        [self.nativeCard.topAnchor constraintEqualToAnchor:self.glass.topAnchor],
        [self.nativeCard.bottomAnchor constraintEqualToAnchor:self.glass.bottomAnchor],
        [self.stage.topAnchor constraintEqualToAnchor:self.topAnchor constant:12],
        [self.stage.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:20],
        [self.stage.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-20],
        [self.stage.heightAnchor constraintGreaterThanOrEqualToConstant:176],
        [self.glass.centerYAnchor constraintEqualToAnchor:self.stage.centerYAnchor],
        [self.glass.topAnchor constraintGreaterThanOrEqualToAnchor:self.stage.topAnchor constant:22],
        [self.glass.bottomAnchor constraintLessThanOrEqualToAnchor:self.stage.bottomAnchor constant:-22],
        [self.caption.topAnchor constraintEqualToAnchor:self.stage.bottomAnchor constant:12],
        [self.caption.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:24],
        [self.caption.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-24],
        [self.caption.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-8],
    ]];
    [self configureSample];
    [self refresh];
    __weak LGSettingsPreview *weakSelf = self;
    int token = -1;
    if (notify_register_dispatch(LGRendererStatusNotification, &token, dispatch_get_main_queue(), ^(int current) {
        [weakSelf readRendererStatus:current];
    }) == NOTIFY_STATUS_OK) {
        self.rendererToken = token;
        [self readRendererStatus:token];
    }
    return self;
}
- (void)setMaterialSection:(LGMaterialSection)section {
    if (_materialSection == section && self.sampleContent) return;
    _materialSection = section;
    [self configureSample];
    [self refresh];
    [self setNeedsLayout];
}
- (void)configureSample {
    [NSLayoutConstraint deactivateConstraints:self.sampleConstraints ?: @[]];
    [self.sampleContent removeFromSuperview];
    UIStackView *content = [UIStackView new];
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 10;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    self.sampleContent = content;
    content.userInteractionEnabled = NO;
    [self.stage addSubview:content];
    self.sampleRadius = 22;
    CGFloat minimumHeight = 112;
    BOOL compact = NO;
    CGFloat preferredWidth = 180;
    CGFloat horizontalPadding = 14;
    CGFloat verticalPadding = 16;
    NSString *name = LGL10n(@"материала");
    switch (self.materialSection) {
        case LGMaterialSectionDock: {
            name = @"Dock";
            // Recorded native Dock: 355 x 94pt, 30.5pt radius, 60pt icons.
            // Scale the whole geometry together for the small preview canvas.
            CGFloat scale = 0.60;
            compact = YES;
            preferredWidth = 355 * scale;
            minimumHeight = 94 * scale;
            self.sampleRadius = 30.5 * scale;
            horizontalPadding = 17 * scale;
            verticalPadding = 17 * scale;
            [content addArrangedSubview:LGPreviewIconRowWithSpacing(@[@"phone.fill", @"safari.fill", @"message.fill", @"music.note"],
                @[UIColor.systemGreenColor, UIColor.systemBlueColor, UIColor.systemGreenColor, UIColor.systemPinkColor], 60 * scale, 27 * scale)];
            break;
        }
        case LGMaterialSectionFolders:
            name = LGL10n(@"папки");
            compact = YES;
            preferredWidth = 132;
            self.sampleRadius = 18;
            minimumHeight = 124;
            horizontalPadding = 10;
            verticalPadding = 12;
            [content addArrangedSubview:LGPreviewIconRow(@[@"waveform", @"safari.fill", @"ruler.fill"],
                @[UIColor.systemRedColor, UIColor.systemBlueColor, UIColor.systemOrangeColor], 30)];
            [content addArrangedSubview:LGPreviewIconRow(@[@"magnifyingglass", @"plus.forwardslash.minus", @"note.text"],
                @[UIColor.systemGrayColor, UIColor.systemOrangeColor, UIColor.systemYellowColor], 30)];
            break;
        case LGMaterialSectionNotifications: {
            name = LGL10n(@"уведомления");
            minimumHeight = 66;
            verticalPadding = 10;
            UIView *icon = LGPreviewIcon(@"message.fill", UIColor.systemGreenColor);
            [icon.heightAnchor constraintEqualToConstant:28].active = YES;
            UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[
                LGSettingsLabel(LGL10n(@"Сообщения"), UIFontTextStyleSubheadline, UIColor.labelColor),
                LGSettingsLabel(LGL10n(@"Так будет выглядеть уведомление."), UIFontTextStyleFootnote, UIColor.secondaryLabelColor)]];
            text.axis = UILayoutConstraintAxisVertical;
            text.spacing = 4;
            UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, text]];
            row.alignment = UIStackViewAlignmentCenter;
            row.spacing = 12;
            [content addArrangedSubview:row];
            break;
        }
        case LGMaterialSectionControlCenter:
            name = LGL10n(@"Пункта управления");
            compact = YES;
            preferredWidth = 132;
            minimumHeight = 108;
            self.sampleRadius = 20;
            horizontalPadding = 12;
            verticalPadding = 12;
            [content addArrangedSubview:LGPreviewIconRow(@[@"airplane", @"wifi"], @[UIColor.systemOrangeColor, UIColor.systemBlueColor], 30)];
            [content addArrangedSubview:LGPreviewIconRow(@[@"moon.fill", @"flashlight.on.fill"], @[UIColor.systemIndigoColor, UIColor.systemGrayColor], 30)];
            break;
        case LGMaterialSectionAlerts: {
            name = LGL10n(@"системных диалогов");
            minimumHeight = 120;
            self.sampleRadius = 20;
            horizontalPadding = 0;
            verticalPadding = 0;
            content.spacing = 0;

            UILabel *title = LGSettingsLabel(LGL10n(@"Подтверждение"), UIFontTextStyleHeadline, UIColor.labelColor);
            UILabel *message = LGSettingsLabel(LGL10n(@"Продолжить выполнение действия?"), UIFontTextStyleSubheadline, UIColor.labelColor);
            title.textAlignment = NSTextAlignmentCenter;
            message.textAlignment = NSTextAlignmentCenter;
            UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[title, message]];
            body.axis = UILayoutConstraintAxisVertical;
            body.spacing = 5;
            body.layoutMarginsRelativeArrangement = YES;
            body.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(15, 16, 15, 16);
            [content addArrangedSubview:body];

            UIView *rule = [UIView new];
            rule.backgroundColor = UIColor.separatorColor;
            [rule.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale].active = YES;
            [content addArrangedSubview:rule];

            UILabel *decline = LGSettingsLabel(LGL10n(@"Отмена"), UIFontTextStyleBody, UIColor.labelColor);
            UILabel *accept = LGSettingsLabel(LGL10n(@"Продолжить"), UIFontTextStyleHeadline, UIColor.labelColor);
            decline.textAlignment = NSTextAlignmentCenter;
            accept.textAlignment = NSTextAlignmentCenter;
            UIView *divider = [UIView new];
            divider.backgroundColor = UIColor.separatorColor;
            [divider.widthAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale].active = YES;
            UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[decline, divider, accept]];
            [decline.widthAnchor constraintEqualToAnchor:accept.widthAnchor].active = YES;
            [actions.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
            [content addArrangedSubview:actions];
            break;
        }
        case LGMaterialSectionSearch: {
            name = LGL10n(@"поиска");
            minimumHeight = 48;
            verticalPadding = 8;
            self.sampleRadius = 16;
            UITextField *field = [UITextField new];
            field.placeholder = LGL10n(@"Поиск");
            field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            field.adjustsFontForContentSizeCategory = YES;
            field.borderStyle = UITextBorderStyleNone;
            field.backgroundColor = UIColor.clearColor;
            UIImageView *search = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"]];
            search.frame = CGRectMake(0, 0, 30, 24);
            search.contentMode = UIViewContentModeLeft;
            search.tintColor = UIColor.secondaryLabelColor;
            field.leftView = search;
            field.leftViewMode = UITextFieldViewModeAlways;
            UIImageView *microphone = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"mic.fill"]];
            microphone.frame = CGRectMake(0, 0, 20, 24);
            microphone.contentMode = UIViewContentModeCenter;
            microphone.tintColor = UIColor.secondaryLabelColor;
            field.rightView = microphone;
            field.rightViewMode = UITextFieldViewModeAlways;
            [field.heightAnchor constraintGreaterThanOrEqualToConstant:30].active = YES;
            [content addArrangedSubview:field];
            break;
        }
        default:
            [content addArrangedSubview:LGSettingsLabel(LGL10n(@"Ваше стекло"), UIFontTextStyleHeadline, UIColor.labelColor)];
            [content addArrangedSubview:LGSettingsLabel(LGL10n(@"Свет, глубина и мягкая кромка."), UIFontTextStyleSubheadline, UIColor.secondaryLabelColor)];
            break;
    }
    self.stage.accessibilityLabel = [NSString stringWithFormat:LGL10n(@"Образец: %@"), name];
    self.caption.text = self.materialSection == LGMaterialSectionGlobal
        ? LGL10n(@"Настройте материал и выберите элементы интерфейса.")
        : LGL10n(@"Ползунки меняют материал образца и выбранного раздела.");
    NSMutableArray *constraints = [@[
        [content.leadingAnchor constraintEqualToAnchor:self.glass.leadingAnchor constant:horizontalPadding],
        [content.trailingAnchor constraintEqualToAnchor:self.glass.trailingAnchor constant:-horizontalPadding],
        [content.topAnchor constraintEqualToAnchor:self.glass.topAnchor constant:verticalPadding],
        [content.bottomAnchor constraintEqualToAnchor:self.glass.bottomAnchor constant:-verticalPadding],
        [self.glass.heightAnchor constraintGreaterThanOrEqualToConstant:minimumHeight],
    ] mutableCopy];
    if (compact) {
        NSLayoutConstraint *width = [self.glass.widthAnchor constraintEqualToConstant:preferredWidth];
        width.priority = UILayoutPriorityDefaultHigh;
        [constraints addObjectsFromArray:@[width,
            [self.glass.centerXAnchor constraintEqualToAnchor:self.stage.centerXAnchor],
            [self.glass.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.stage.leadingAnchor constant:22],
            [self.glass.trailingAnchor constraintLessThanOrEqualToAnchor:self.stage.trailingAnchor constant:-22]]];
    } else {
        [constraints addObjectsFromArray:@[
            [self.glass.leadingAnchor constraintEqualToAnchor:self.stage.leadingAnchor constant:22],
            [self.glass.trailingAnchor constraintEqualToAnchor:self.stage.trailingAnchor constant:-22]]];
    }
    self.sampleConstraints = constraints;
    [NSLayoutConstraint activateConstraints:constraints];
    self.nativeCard.layer.cornerRadius = self.sampleRadius;
}
- (void)refresh {
    BOOL reduced = UIAccessibilityIsReduceTransparencyEnabled();
    LGSectionMaterialSettings settings = LGReadSectionMaterial(self.materialSection);
    CGFloat level = self.comparingStock ? 0.0 : settings.level;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.gradient.colors = @[
        (__bridge id)[UIColor colorWithRed:0.59 green:0.80 blue:0.95 alpha:1].CGColor,
        (__bridge id)[UIColor colorWithRed:0.76 green:0.89 blue:0.80 alpha:1].CGColor,
        (__bridge id)[UIColor colorWithRed:0.85 green:0.79 blue:0.93 alpha:1].CGColor,
    ];
    if (self.materialSection == LGMaterialSectionAlerts &&
        self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark) {
        self.gradient.colors = @[
            (__bridge id)[UIColor colorWithRed:0.11 green:0.20 blue:0.33 alpha:1].CGColor,
            (__bridge id)[UIColor colorWithRed:0.18 green:0.29 blue:0.28 alpha:1].CGColor,
            (__bridge id)[UIColor colorWithRed:0.28 green:0.23 blue:0.36 alpha:1].CGColor,
        ];
    }
    self.glass.keepsLightGlass = !settings.darken;
    self.glass.hidden = reduced || level == 0;
    self.glass.alpha = level;
    self.nativeCard.alpha = reduced ? 1.0 : 1.0 - level;
    self.nativeCard.backgroundColor = reduced ? UIColor.secondarySystemGroupedBackgroundColor : UIColor.clearColor;
    [self.glass updateCornerRadius:self.sampleRadius];
    [self.glass updateRimIntensity:0.76];
    [self.glass updateBackdropLuma:0.75 tintStrength:self.comparingStock ? 0.0 : settings.tint];
    self.stage.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    self.gradient.hidden = reduced;
    self.caption.text = self.comparingStock
        ? LGL10n(@"Стоковый материал. Отпустите, чтобы вернуть свой.")
        : LGL10n(@"Удерживайте образец, чтобы увидеть стоковый материал.");
    self.stage.accessibilityValue = self.comparingStock ? LGL10n(@"Стоковый материал")
        : [NSString stringWithFormat:LGL10n(@"Материал %.0f процентов, тонировка %.0f процентов"), level * 100, settings.tint * 100];
    self.stage.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc]
        initWithName:self.comparingStock ? LGL10n(@"Вернуть мой материал") : LGL10n(@"Показать стоковый материал")
        target:self selector:@selector(toggleAccessibleComparison:)]];
    [CATransaction commit];
    [self setNeedsLayout];
}
- (void)compareHeld:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.comparingStock = YES;
        [self refresh];
    } else if (gesture.state == UIGestureRecognizerStateEnded ||
               gesture.state == UIGestureRecognizerStateCancelled || gesture.state == UIGestureRecognizerStateFailed) {
        [self endComparison];
    }
}
- (BOOL)toggleAccessibleComparison:(UIAccessibilityCustomAction *)action {
    self.comparingStock = !self.comparingStock;
    [self refresh];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
        self.comparingStock ? LGL10n(@"Стоковый материал") : LGL10n(@"Ваш материал"));
    return YES;
}
- (void)endComparison {
    if (!self.comparingStock) return;
    self.comparingStock = NO;
    [self refresh];
}
- (void)applicationWillResignActive:(NSNotification *)notification { [self endComparison]; }
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) [self endComparison];
}
- (void)readRendererStatus:(int)token {
    uint64_t version = 0;
    if (notify_get_state(token, &version) != NOTIFY_STATUS_OK) version = 0;
    LGLiveRendererVersion = LGValidRendererVersion(version);
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.gradient.frame = self.stage.bounds;
    [self.glass layoutIfNeeded];
    CALayer *anchor = self.glass.opticalOverlayAnchor;
    CALayer *host = anchor.superlayer;
    // Keep the lens ready during a temporary comparison; releasing should
    // not recreate the renderer or expose an unprepared frame.
    if (self.window && (!self.glass.hidden || self.comparingStock)) {
        enum LGHostIdentifier recipe = self.materialSection == LGMaterialSectionDock ? LGHostIdentifierDock : LGHostIdentifierOpenFolder;
        BOOL live = LGUpdateLiveBackdrop(host, anchor, self.traitCollection, recipe,
            self.sampleRadius, kCACornerCurveContinuous, 1.0);
        [self.glass setLiveRefractionActive:live];
    } else LGRemoveLiveBackdrop(host);
    [CATransaction commit];
}
- (void)dealloc {
    if (self.rendererToken >= 0) notify_cancel(self.rendererToken);
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self refresh];
}
@end

@interface AuraGlassAboutController : UITableViewController
@end

@implementation AuraGlassAboutController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LGL10n(@"Об Aura Glass");
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 2 : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? LGL10n(@"Стеклянное оформление для rootless iOS 15–18.")
        : LGL10n(@"Поддержка добровольная. Все функции Aura Glass доступны бесплатно.");
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    if (indexPath.section == 1) {
        cell.textLabel.text = LGL10n(@"Поддержать разработчика");
        cell.textLabel.textColor = UIColor.systemBlueColor;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
        cell.textLabel.text = indexPath.row == 0 ? LGL10n(@"Разработчик") : LGL10n(@"Версия");
        cell.detailTextLabel.text = indexPath.row == 0 ? @"RAtnik00" : @"0.1.1~beta2";
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) [self openDeveloperSupport];
}
- (void)openDeveloperSupport {
    NSString *address = [[NSBundle bundleForClass:self.class] objectForInfoDictionaryKey:@"AuraGlassSupportURL"];
    NSURL *url = address.length ? [NSURL URLWithString:address] : nil;
    if ([url.scheme.lowercaseString isEqualToString:@"https"] && url.host.length) {
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LGL10n(@"Поддержка разработчика")
        message:LGL10n(@"Ссылка появится в следующей сборке.") preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

@interface LGSettingsController : PSListController
@property (nonatomic, strong) LGSettingsPreview *materialPreview;
@property (nonatomic, weak) UITableView *settingsTable;
@property (nonatomic) BOOL preferenceSaveScheduled;
@end

@interface LGMaterialPresetsController : LGSettingsController
@end

@interface LGSectionSettingsController : LGSettingsController
@property (nonatomic) LGMaterialSection materialSection;
@end

@implementation LGSettingsController
- (NSMutableArray *)localizedSpecifiersFromPlist:(NSString *)name {
    NSMutableArray *specifiers = [self loadSpecifiersFromPlistName:name target:self];
    for (PSSpecifier *specifier in specifiers) {
        specifier.name = LGL10n(specifier.name);
        NSString *footer = [specifier propertyForKey:@"footerText"];
        if (footer.length) [specifier setProperty:LGL10n(footer) forKey:@"footerText"];
    }
    return specifiers;
}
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
    if (!_specifiers) _specifiers = [self localizedSpecifiersFromPlist:@"Root"];
    return _specifiers;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Aura Glass";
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
- (void)viewWillDisappear:(BOOL)animated {
    [self.materialPreview endComparison];
    [super viewWillDisappear:animated];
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
- (void)openAuraGlassAbout {
    [self.navigationController pushViewController:[[AuraGlassAboutController alloc]
        initWithStyle:UITableViewStyleInsetGrouped] animated:YES];
}

- (void)confirmSpringBoardRestart {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LGL10n(@"Перезапустить SpringBoard?")
        message:LGL10n(@"Экран на несколько секунд погаснет, затем появится экран блокировки.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LGL10n(@"Отмена") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LGL10n(@"Перезапустить") style:UIAlertActionStyleDestructive
        handler:^(__unused UIAlertAction *action) {
            CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
            SBSRelaunchAction *restart = [SBSRelaunchAction actionWithReason:@"RestartRenderServer"
                options:SBSRelaunchActionOptionsFadeToBlackTransition targetURL:nil];
            [[FBSSystemService sharedService] sendActions:[NSSet setWithObject:restart] withResult:^(NSError *error) {
                if (!error) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    UIAlertController *failure = [UIAlertController alertControllerWithTitle:LGL10n(@"Перезапуск не выполнен")
                        message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
                    [failure addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                    [self presentViewController:failure animated:YES completion:nil];
                });
            }];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmResetAppearance {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LGL10n(@"Сбросить оформление?")
        message:LGL10n(@"Материал вернётся к 100%, тонировка — к 35%. Эффекты будут включены, а все разделы снова станут использовать общие параметры.")
        preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction *cancel = [UIAlertAction actionWithTitle:LGL10n(@"Отмена") style:UIAlertActionStyleCancel handler:nil];
    [alert addAction:cancel];
    alert.preferredAction = cancel;
    __weak LGSettingsController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LGL10n(@"Сбросить") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        LGSettingsController *controller = weakSelf;
        if (!controller) return;
        if (LGResetGlassSettings()) {
            notify_post(LGGlassPreferencesChanged);
            [controller.materialPreview refresh];
            [controller reloadSpecifiers];
            UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, LGL10n(@"Оформление сброшено"));
        } else {
            UIAlertController *error = [UIAlertController alertControllerWithTitle:LGL10n(@"Не удалось сохранить")
                message:LGL10n(@"Настройки оформления сохранены в прежнем виде. Попробуйте ещё раз.")
                preferredStyle:UIAlertControllerStyleAlert];
            [error addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [controller presentViewController:error animated:YES completion:nil];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)openSection:(LGMaterialSection)section {
    LGSectionSettingsController *controller = [LGSectionSettingsController new];
    controller.materialSection = section;
    [self pushController:controller];
}
- (void)openDockSection { [self openSection:LGMaterialSectionDock]; }
- (void)openFoldersSection { [self openSection:LGMaterialSectionFolders]; }
- (void)openNotificationsSection { [self openSection:LGMaterialSectionNotifications]; }
- (void)openControlCenterSection { [self openSection:LGMaterialSectionControlCenter]; }
- (void)openAlertsSection { [self openSection:LGMaterialSectionAlerts]; }
- (void)openSearchSection { [self openSection:LGMaterialSectionSearch]; }
- (void)openPresets {
    [self pushController:[LGMaterialPresetsController new]];
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if ([key isEqualToString:@"GlassLevel"] || [key isEqualToString:@"GlassTint"])
        return @(LGReadGlassPreference((__bridge CFStringRef)key) * 100.0);
    BOOL enabled = LGReadGlassEnabled((__bridge CFStringRef)key);
    return @([key isEqualToString:@"DarkenGlass"] ? !enabled : enabled);
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (![key isKindOfClass:NSString.class] || !key.length || ![value isKindOfClass:NSNumber.class]) return;
    if ([key isEqualToString:@"GlassLevel"] || [key isEqualToString:@"GlassTint"])
        value = @(LGNormalizeGlassPreference((__bridge CFStringRef)key, [value doubleValue]) * 100.0);
    else if ([key isEqualToString:@"DarkenGlass"]) value = @(![value boolValue]);
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, LGGlassPreferencesDomain());
    [self.materialPreview refresh];
    [self schedulePreferenceSave];
}
- (void)schedulePreferenceSave {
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


@implementation LGMaterialPresetsController
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers = [self localizedSpecifiersFromPlist:@"Presets"];
    return _specifiers;
}
- (void)viewDidLoad {
    _specifiers = [self localizedSpecifiersFromPlist:@"Presets"];
    [super viewDidLoad];
    self.title = LGL10n(@"Готовые стили");
}
- (int)selectedPreset {
    return LGMaterialPresetIndex(LGReadGlassPreference(CFSTR("GlassLevel")) * 100.0,
                                 LGReadGlassPreference(CFSTR("GlassTint")) * 100.0);
}
- (void)refreshPresetStatus {
    int selected = [self selectedPreset];
    NSString *status = selected < 0
        ? LGL10n(@"Сейчас используется своё сочетание. Выбор стиля изменит материал и тонировку; остальные переключатели сохранятся.")
        : LGL10n(@"Стиль применён. Его можно изменить ползунками в основном меню.");
    [[self specifierForID:@"presetStatus"] setProperty:status forKey:@"footerText"];
    [self.materialPreview refresh];
    [self reloadSpecifiers];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshPresetStatus];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [super tableView:tableView cellForRowAtIndexPath:indexPath];
    NSNumber *index = [[self specifierAtIndexPath:indexPath] propertyForKey:@"presetIndex"];
    BOOL selected = index && index.intValue == [self selectedPreset];
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityTraits = selected ? (cell.accessibilityTraits | UIAccessibilityTraitSelected)
        : (cell.accessibilityTraits & ~UIAccessibilityTraitSelected);
    return cell;
}
- (void)applyPreset:(unsigned)index {
    if (index >= LGMaterialPresetCount) return;
    LGMaterialPreset preset = LGMaterialPresets[index];
    // Publish the pair together, so SpringBoard never renders half a preset.
    CFPreferencesSetAppValue(CFSTR("GlassLevel"), (__bridge CFNumberRef)@(preset.glassPercent), LGGlassPreferencesDomain());
    CFPreferencesSetAppValue(CFSTR("GlassTint"), (__bridge CFNumberRef)@(preset.tintPercent), LGGlassPreferencesDomain());
    if (CFPreferencesAppSynchronize(LGGlassPreferencesDomain())) notify_post(LGGlassPreferencesChanged);
    [self refreshPresetStatus];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, LGL10n(@"Стиль применён"));
}
- (void)applyClear { [self applyPreset:0]; }
- (void)applySoft { [self applyPreset:1]; }
- (void)applyDense { [self applyPreset:2]; }
@end


@implementation LGSectionSettingsController
- (NSMutableArray *)specifiers {
    if (!_specifiers) _specifiers = [self localizedSpecifiersFromPlist:@"Section"];
    BOOL custom = LGSectionUsesCustomMaterial(self.materialSection);
    for (PSSpecifier *specifier in _specifiers) {
        NSString *key = [specifier propertyForKey:@"key"];
        if ([key isEqualToString:@"GlassLevel"] || [key isEqualToString:@"GlassTint"])
            [specifier setProperty:@(custom) forKey:@"enabled"];
    }
    return _specifiers;
}
- (void)viewDidLoad {
    _specifiers = [self localizedSpecifiersFromPlist:@"Section"];
    [super viewDidLoad];
    self.title = @[@"Aura Glass", @"Dock", LGL10n(@"Папки"), LGL10n(@"Уведомления"), LGL10n(@"Пункт управления"), LGL10n(@"Поиск"), LGL10n(@"Системные диалоги")][self.materialSection];
    self.materialPreview.materialSection = self.materialSection;
    [self.materialPreview refresh];
}
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    BOOL custom = LGSectionUsesCustomMaterial(self.materialSection);
    if ([key isEqualToString:@"UseCustom"]) return @(custom);
    if ([key isEqualToString:@"DarkenGlass"]) return @(!LGReadGlassEnabled(LGSectionPreferenceKey(self.materialSection, CFSTR("DarkenGlass"))));
    LGMaterialSection section = custom ? self.materialSection : LGMaterialSectionGlobal;
    return @(LGReadSectionSlider(section, (__bridge CFStringRef)key) * 100.0);
}
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    if (self.materialSection <= LGMaterialSectionGlobal || self.materialSection >= LGMaterialSectionCount) return;
    NSString *key = [specifier propertyForKey:@"key"];
    if (![key isKindOfClass:NSString.class] || !key.length || ![value isKindOfClass:NSNumber.class]) return;
    if (![key isEqualToString:@"UseCustom"] && ![key isEqualToString:@"GlassLevel"] && ![key isEqualToString:@"GlassTint"] && ![key isEqualToString:@"DarkenGlass"]) return;
    BOOL toggle = [key isEqualToString:@"UseCustom"];
    if (toggle && [value boolValue]) {
        for (NSString *slider in @[@"GlassLevel", @"GlassTint"]) {
            CFStringRef storedKey = LGSectionPreferenceKey(self.materialSection, (__bridge CFStringRef)slider);
            CFPropertyListRef existing = CFPreferencesCopyAppValue(storedKey, LGGlassPreferencesDomain());
            if (existing) CFRelease(existing);
            else {
                NSNumber *initial = @(LGReadGlassPreference((__bridge CFStringRef)slider) * 100.0);
                CFPreferencesSetAppValue(storedKey, (__bridge CFNumberRef)initial, LGGlassPreferencesDomain());
            }
        }
    }
    if ([key isEqualToString:@"DarkenGlass"]) value = @(![value boolValue]);
    else if (!toggle) value = @(LGNormalizeGlassPreference((__bridge CFStringRef)key, [value doubleValue]) * 100.0);
    CFPreferencesSetAppValue(LGSectionPreferenceKey(self.materialSection, (__bridge CFStringRef)key),
                            (__bridge CFPropertyListRef)value, LGGlassPreferencesDomain());
    [self.materialPreview refresh];
    [self schedulePreferenceSave];
    if (toggle) [self reloadSpecifiers];
}
@end
