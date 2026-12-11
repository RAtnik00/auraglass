#import "LGGlassView.h"
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static const CGFloat LGBaseBlurRadius = 16.0;
static const CGFloat LGBaseSaturation = 1.22;
static const CGFloat LGBaseBrightness = 0.04;
static const CGFloat LGBackdropCaptureScale = 0.5;
static const CGFloat LGRimWidth = 0.8;
static const CGFloat LGWallpaperCoreOpacity = 0.40;
static const CGFloat LGWallpaperCoreClearRim = 1.5;
static const CGFloat LGWallpaperCoreFeatherWidth = 12.0;
static const NSUInteger LGWallpaperCoreFeatherBands = 12;
static const NSTimeInterval LGWallpaperCoreFadeDuration = 0.14;
static const CGFloat LGRimBrightAlpha = 0.52;
static const CGFloat LGRimMiddleAlpha = 0.16;
static const CGFloat LGRimDimAlpha = 0.04;
static const CGPoint LGRimStart = {0.03, 0.0};
static const CGPoint LGRimEnd = {0.97, 1.0};
static const CGFloat LGTopGlowHeight = 8.0;
static const CGFloat LGTopGlowAlpha = 0.14;
static const CGFloat LGShadowOpacity = 0.20;
static const CGFloat LGShadowRadius = 8.0;
static const CGFloat LGShadowOffsetY = 3.0;
static const CGFloat LGTintNeutralLuma = 0.50;
static const CGFloat LGTintLightenLimit = 0.18;
static const CGFloat LGTintDarkenLimit = 0.15;
static const NSTimeInterval LGTintTransitionDuration = 0.20;
static const CGFloat LGPressScale = 1.035;
static const CGFloat LGPressGlowDiameter = 104.0;
static const CGFloat LGPressGlowAlpha = 0.23;
static const CGFloat LGPressSpringDamping = 0.72;
static const NSTimeInterval LGPressDuration = 0.19;
static const NSTimeInterval LGReleaseDuration = 0.34;

@protocol LGMaterialFilterFactory
+ (id)filterWithType:(NSString *)type;
@end

// Discover the input advertised by this filter before trying to configure it.
static id LGConfiguredFilter(Class<LGMaterialFilterFactory> factory, NSString *type,
                             NSString *parameter, CGFloat value) {
    id filter = [factory filterWithType:type];
    if (![filter respondsToSelector:@selector(inputKeys)]) {
        return nil;
    }
    NSArray *keys = [(CIFilter *)filter inputKeys];
    for (NSString *key in keys) {
        if ([key isEqualToString:parameter] ||
            [key isEqualToString:@"inputAmount"]) {
            [filter setValue:@(value) forKey:key];
            return filter;
        }
    }
    return nil;
}

@interface LGGlassView ()
@property (nonatomic, strong) UIView *glassContent;
@property (nonatomic, strong) CALayer *backdropLayer;
@property (nonatomic, strong) CALayer *adaptiveTint;
@property (nonatomic, strong) CALayer *appearanceTint;
@property (nonatomic, strong) CALayer *wallpaperCore;
@property (nonatomic, strong) CAGradientLayer *pressGlow;
@property (nonatomic) BOOL pressed;
@property (nonatomic, strong) CAGradientLayer *rim;
@property (nonatomic, strong) CALayer *rimMask;
@property (nonatomic, strong) CAGradientLayer *topGlow;
@property (nonatomic) CGFloat requestedCornerRadius;
@property (nonatomic) CGFloat laidOutCornerRadius;
@property (nonatomic) CGRect laidOutBounds;
@property (nonatomic, strong) UIVisualEffectView *systemBlur;
@end

@implementation LGGlassView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) {
        return nil;
    }
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    self.clipsToBounds = NO;
    self.layer.shadowColor = UIColor.blackColor.CGColor;
    self.layer.shadowOpacity = LGShadowOpacity;
    self.layer.shadowRadius = LGShadowRadius;
    self.layer.shadowOffset = CGSizeMake(0, LGShadowOffsetY);

    // Only the material is clipped. The outer layer can cast a shadow.
    self.glassContent = [[UIView alloc] initWithFrame:self.bounds];
    self.glassContent.clipsToBounds = YES;
    self.glassContent.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:self.glassContent];
    self.laidOutBounds = CGRectNull;

    self.backdropLayer = [self makeBackdropLayer];
    if (self.backdropLayer) {
        [self.glassContent.layer addSublayer:self.backdropLayer];
    } else {
        self.systemBlur = [[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        self.systemBlur.frame = self.glassContent.bounds;
        self.systemBlur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.glassContent addSubview:self.systemBlur];
    }
    self.adaptiveTint = [CALayer layer];
    [self.glassContent.layer addSublayer:self.adaptiveTint];
    self.appearanceTint = [CALayer layer];
    self.appearanceTint.backgroundColor = [UIColor colorWithWhite:0.0 alpha:LGDarkGlassShadeOpacity].CGColor;
    [self.glassContent.layer addSublayer:self.appearanceTint];
    self.pressGlow = [CAGradientLayer layer];
    self.pressGlow.type = kCAGradientLayerRadial;
    self.pressGlow.startPoint = CGPointMake(0.5, 0.5);
    self.pressGlow.endPoint = CGPointMake(1.0, 1.0);
    self.pressGlow.bounds = CGRectMake(0, 0, LGPressGlowDiameter, LGPressGlowDiameter);
    self.pressGlow.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:LGPressGlowAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
    ];
    self.pressGlow.opacity = 0.0;
    [self.glassContent.layer addSublayer:self.pressGlow];
    [self installOpticalEdges];
    return self;
}

- (void)installOpticalEdges {
    self.topGlow = [CAGradientLayer layer];
    self.topGlow.startPoint = CGPointMake(0.5, 0.0);
    self.topGlow.endPoint = CGPointMake(0.5, 1.0);
    self.topGlow.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:LGTopGlowAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
    ];
    [self.glassContent.layer addSublayer:self.topGlow];

    self.rim = [CAGradientLayer layer];
    self.rim.startPoint = LGRimStart;
    self.rim.endPoint = LGRimEnd;
    self.rim.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:LGRimBrightAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:LGRimMiddleAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:LGRimDimAlpha].CGColor,
    ];
    self.rim.locations = @[@0.0, @0.34, @1.0];
    self.rimMask = [CALayer layer];
    self.rimMask.cornerCurve = kCACornerCurveContinuous;
    self.rimMask.borderColor = UIColor.whiteColor.CGColor;
    self.rimMask.borderWidth = LGRimWidth;
    self.rim.mask = self.rimMask;
    [self.glassContent.layer addSublayer:self.rim];
}

- (CALayer *)makeBackdropLayer {
    Class backdropClass = NSClassFromString(@"CABackdropLayer");
    Class<LGMaterialFilterFactory> factory = (Class<LGMaterialFilterFactory>)NSClassFromString(@"CAFilter");
    if (![backdropClass isSubclassOfClass:CALayer.class] ||
        !class_getClassMethod(factory, @selector(filterWithType:))) {
        return nil;
    }

    @try {
        id blur = LGConfiguredFilter(factory, @"gaussianBlur", @"inputRadius", LGBaseBlurRadius);
        id saturation = LGConfiguredFilter(factory, @"colorSaturate", @"inputSaturation", LGBaseSaturation);
        id brightness = LGConfiguredFilter(factory, @"colorBrightness", @"inputBrightness", LGBaseBrightness);
        if (!blur || !saturation || !brightness) {
            return nil;
        }

        CALayer *backdrop = [backdropClass layer];
        [backdrop setValue:@NO forKey:@"layerUsesCoreImageFilters"];
        [backdrop setValue:@YES forKey:@"windowServerAware"];
        [backdrop setValue:NSUUID.UUID.UUIDString forKey:@"groupName"];
        [backdrop setValue:@"io.github.ratnik00.auraglass.base" forKey:@"groupNamespace"];
        [backdrop setValue:@(LGBackdropCaptureScale) forKey:@"scale"];
        backdrop.filters = @[blur, saturation, brightness];
        return backdrop;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

- (BOOL)isUsingBackdropFilters {
    return self.backdropLayer != nil;
}

- (CALayer *)opticalOverlayAnchor {
    return self.wallpaperCore ?: self.adaptiveTint;
}

- (void)setWallpaperCoreImage:(UIImage *)image {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!image.CGImage) {
        [self.wallpaperCore removeAnimationForKey:@"wallpaperCoreAppearance"];
        self.wallpaperCore.contents = nil;
        [CATransaction commit];
        return;
    }

    if (!self.wallpaperCore) {
        self.wallpaperCore = [CALayer layer];
        self.wallpaperCore.opacity = LGWallpaperCoreOpacity;
        CALayer *mask = [CALayer layer];
        CGFloat previousAlpha = 0.0;
        for (NSUInteger index = 1; index <= LGWallpaperCoreFeatherBands; index++) {
            CGFloat progress = (CGFloat)index / LGWallpaperCoreFeatherBands;
            CGFloat alpha = progress * progress * (3.0 - 2.0 * progress);
            CALayer *band = [CALayer layer];
            band.cornerCurve = kCACornerCurveContinuous;
            // Each inset band composites over the previous bands.
            band.backgroundColor = [UIColor colorWithWhite:1.0
                alpha:(alpha - previousAlpha) / (1.0 - previousAlpha)].CGColor;
            [mask addSublayer:band];
            previousAlpha = alpha;
        }
        self.wallpaperCore.mask = mask;
        [self.glassContent.layer insertSublayer:self.wallpaperCore below:self.adaptiveTint];
        self.wallpaperCore.frame = self.glassContent.bounds;
        [self layoutWallpaperCoreMaskWithRadius:self.glassContent.layer.cornerRadius];
    }

    BOOL reveal = !self.suppressWallpaperRevealAnimation && self.wallpaperCore.contents == nil &&
        !UIAccessibilityIsReduceMotionEnabled();
    self.wallpaperCore.contents = (__bridge id)image.CGImage;
    if (reveal) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0.0;
        fade.toValue = @(LGWallpaperCoreOpacity);
        fade.duration = LGWallpaperCoreFadeDuration;
        [self.wallpaperCore addAnimation:fade forKey:@"wallpaperCoreAppearance"];
    }
    [CATransaction commit];
}

- (void)setWallpaperCoreImage:(UIImage *)image contentsRect:(CGRect)rect {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (self.wallpaperCore.contents != (__bridge id)image.CGImage) {
        [self setWallpaperCoreImage:image];
    }
    if (!CGRectEqualToRect(self.wallpaperCore.contentsRect, rect)) {
        self.wallpaperCore.contentsRect = rect;
    }
    [CATransaction commit];
}

- (void)layoutWallpaperCoreMaskWithRadius:(CGFloat)radius {
    CALayer *mask = self.wallpaperCore.mask;
    mask.frame = self.wallpaperCore.bounds;
    CGRect bounds = mask.bounds;
    CGFloat shortSide = MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    CGFloat maxInset = shortSide * 0.25;
    CGFloat clearRim = MIN(LGWallpaperCoreClearRim, maxInset);
    CGFloat featherWidth = self.wallpaperCoreFeatherWidth;
    if (featherWidth <= 0.0) {
        featherWidth = LGWallpaperCoreFeatherWidth;
    }
    CGFloat feather = MIN(featherWidth, maxInset - clearRim);
    [mask.sublayers enumerateObjectsUsingBlock:^(CALayer *band, NSUInteger index, BOOL *stop) {
        CGFloat fraction = (CGFloat)index / (LGWallpaperCoreFeatherBands - 1);
        CGFloat inset = clearRim + feather * fraction;
        band.frame = CGRectInset(bounds, inset, inset);
        band.cornerRadius = MAX(0.0, radius - inset);
    }];
}

- (void)setLiveRefractionActive:(BOOL)active {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.backdropLayer.hidden = active;
    self.systemBlur.hidden = active;
    [CATransaction commit];
}

- (void)updateRimWidth:(CGFloat)width {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.rimMask.borderWidth = width;
    [CATransaction commit];
}

- (void)updateRimIntensity:(CGFloat)intensity {
    if (self.rim.opacity == (float)intensity) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.rim.opacity = intensity;
    [CATransaction commit];
}

- (void)updateCornerRadius:(CGFloat)radius {
    if (_requestedCornerRadius != radius) {
        _requestedCornerRadius = radius;
        [self setNeedsLayout];
    }
}

- (void)updateBackdropLuma:(CGFloat)luma tintStrength:(CGFloat)strength {
    CGFloat delta = fmax(0.0, fmin(luma, 1.0)) - LGTintNeutralLuma;
    BOOL lighten = delta < 0.0;
    CGFloat distance = lighten ? -delta / LGTintNeutralLuma : delta / (1.0 - LGTintNeutralLuma);
    CGFloat opacity = distance * distance * (3.0 - 2.0 * distance)
        * (lighten ? LGTintLightenLimit : LGTintDarkenLimit) * fmax(0.0, fmin(strength, 1.0));
    // Density is independent of sampled luminance: neutral backdrops still
    // respond to the user's tint slider. Keep adaptive brightness underneath.
    CGFloat tint = fmax(0.0, fmin(strength, 1.0));
    CGFloat density = 0.45 * tint * tint;
    CGFloat materialWhite = 0.96;
    CGFloat combinedOpacity = density + opacity * (1.0 - density);
    CGFloat white = combinedOpacity > 0.0
        ? (materialWhite * density + (lighten ? 1.0 : 0.0) * opacity * (1.0 - density)) / combinedOpacity
        : materialWhite;
    UIColor *target = [UIColor colorWithWhite:white alpha:combinedOpacity];
    CGColorRef previous = self.adaptiveTint.backgroundColor;
    if (previous && CGColorEqualToColor(previous, target.CGColor)) {
        return;
    }

    CABasicAnimation *transition = nil;
    if (!self.suppressAdaptiveTintAnimation && !UIAccessibilityIsReduceMotionEnabled() && self.window && previous) {
        CGColorRef visible = self.adaptiveTint.presentationLayer.backgroundColor;
        transition = [CABasicAnimation animationWithKeyPath:@"backgroundColor"];
        transition.fromValue = (__bridge id)(visible ?: previous);
        transition.duration = LGTintTransitionDuration;
        transition.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    }
    [self.adaptiveTint removeAnimationForKey:@"adaptiveTint"];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.adaptiveTint.backgroundColor = target.CGColor;
    if (transition) {
        [self.adaptiveTint addAnimation:transition forKey:@"adaptiveTint"];
    }
    [CATransaction commit];
}

- (void)updateRimLightingOffset:(CGPoint)offset {
    CGPoint start = CGPointMake(fmax(0.0, fmin(1.0, LGRimStart.x + offset.x)),
                                fmax(0.0, fmin(1.0, LGRimStart.y + offset.y)));
    CGPoint end = CGPointMake(fmax(0.0, fmin(1.0, LGRimEnd.x + offset.x)),
                              fmax(0.0, fmin(1.0, LGRimEnd.y + offset.y)));
    if (CGPointEqualToPoint(self.rim.startPoint, start) && CGPointEqualToPoint(self.rim.endPoint, end)) {
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.rim.startPoint = start;
    self.rim.endPoint = end;
    [CATransaction commit];
}

- (void)beginPressAtPoint:(CGPoint)point {
    [self movePressToPoint:point];
    self.pressed = YES;
    [self animatePress:YES];
}

- (void)movePressToPoint:(CGPoint)point {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.pressGlow.position = CGPointMake(
        MAX(CGRectGetMinX(self.bounds), MIN(point.x, CGRectGetMaxX(self.bounds))),
        MAX(CGRectGetMinY(self.bounds), MIN(point.y, CGRectGetMaxY(self.bounds))));
    [CATransaction commit];
}

- (void)endPress {
    if (!self.pressed) {
        return;
    }
    self.pressed = NO;
    [self animatePress:NO];
}

- (void)animatePress:(BOOL)pressed {
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled() || !self.window;
    NSTimeInterval duration = pressed ? LGPressDuration : LGReleaseDuration;
    CGAffineTransform transform = pressed && !reduceMotion
        ? CGAffineTransformMakeScale(LGPressScale, LGPressScale) : CGAffineTransformIdentity;
    if (reduceMotion) {
        [self.glassContent.layer removeAllAnimations];
        self.glassContent.transform = transform;
    } else {
        [UIView animateWithDuration:duration delay:0 usingSpringWithDamping:LGPressSpringDamping
              initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState |
              UIViewAnimationOptionAllowUserInteraction animations:^{
            self.glassContent.transform = transform;
        } completion:nil];
    }

    CALayer *visibleGlow = self.pressGlow.presentationLayer ?: self.pressGlow;
    float previousOpacity = visibleGlow.opacity;
    [self.pressGlow removeAnimationForKey:@"press"];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.pressGlow.opacity = pressed ? 1.0 : 0.0;
    if (!reduceMotion) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @(previousOpacity);
        fade.duration = duration;
        fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [self.pressGlow addAnimation:fade forKey:@"press"];
    }
    [CATransaction commit];
}

- (void)setKeepsLightGlass:(BOOL)keepsLightGlass {
    if (_keepsLightGlass == keepsLightGlass) return;
    _keepsLightGlass = keepsLightGlass;
    [self refreshAppearanceTint];
}

- (void)refreshAppearanceTint {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    UIUserInterfaceStyle style = self.window.screen.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) style = self.traitCollection.userInterfaceStyle;
    BOOL hidden = self.keepsLightGlass || style != UIUserInterfaceStyleDark;
    if (self.appearanceTint.hidden != hidden) self.appearanceTint.hidden = hidden;
    [CATransaction commit];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self refreshAppearanceTint];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [self refreshAppearanceTint];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self refreshAppearanceTint];
    CGRect bounds = self.bounds;
    if (CGRectIsEmpty(bounds) ||
        (CGRectEqualToRect(bounds, self.laidOutBounds) && self.requestedCornerRadius == self.laidOutCornerRadius)) {
        return;
    }
    self.laidOutBounds = bounds;
    self.laidOutCornerRadius = self.requestedCornerRadius;
    CGFloat radius = MIN(self.requestedCornerRadius, MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds)) * 0.5);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.glassContent.bounds = (CGRect){CGPointZero, bounds.size};
    self.glassContent.center = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    self.glassContent.layer.cornerRadius = radius;
    CGRect contentBounds = self.glassContent.bounds;
    self.backdropLayer.frame = contentBounds;
    self.adaptiveTint.frame = contentBounds;
    self.appearanceTint.frame = contentBounds;
    self.wallpaperCore.frame = contentBounds;
    [self layoutWallpaperCoreMaskWithRadius:radius];
    self.topGlow.frame = CGRectMake(0.0, 0.0, CGRectGetWidth(contentBounds),
                                    MIN(LGTopGlowHeight, CGRectGetHeight(contentBounds)));
    self.rim.frame = contentBounds;
    self.rimMask.frame = self.rim.bounds;

    // Use Core Animation's continuous corner geometry for both the rim and the glass clip.
    self.rimMask.cornerRadius = radius;
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:radius].CGPath;
    [CATransaction commit];
}

@end
