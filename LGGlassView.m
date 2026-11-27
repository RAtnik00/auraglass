#import "LGGlassView.h"
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static const CGFloat LGBaseBlurRadius = 16.0;
static const CGFloat LGBaseSaturation = 1.22;
static const CGFloat LGBaseBrightness = 0.04;
static const CGFloat LGBackdropCaptureScale = 0.5;
static const CGFloat LGRimWidth = 0.8;
static const CGFloat LGRimBrightAlpha = 0.52;
static const CGFloat LGRimMiddleAlpha = 0.16;
static const CGFloat LGRimDimAlpha = 0.04;
static const CGFloat LGTopGlowHeight = 8.0;
static const CGFloat LGTopGlowAlpha = 0.14;
static const CGFloat LGShadowOpacity = 0.20;
static const CGFloat LGShadowRadius = 8.0;
static const CGFloat LGShadowOffsetY = 3.0;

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
@property (nonatomic, strong) CAGradientLayer *rim;
@property (nonatomic, strong) CAShapeLayer *rimMask;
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
    self.rim.startPoint = CGPointMake(0.03, 0.0);
    self.rim.endPoint = CGPointMake(0.97, 1.0);
    self.rim.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:LGRimBrightAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:LGRimMiddleAlpha].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:LGRimDimAlpha].CGColor,
    ];
    self.rim.locations = @[@0.0, @0.34, @1.0];
    self.rimMask = [CAShapeLayer layer];
    self.rimMask.fillColor = nil;
    self.rimMask.strokeColor = UIColor.whiteColor.CGColor;
    self.rimMask.lineWidth = LGRimWidth;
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
        [backdrop setValue:@"io.github.ratnik00.liquidglass16.base" forKey:@"groupNamespace"];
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

- (void)updateCornerRadius:(CGFloat)radius {
    if (_requestedCornerRadius != radius) {
        _requestedCornerRadius = radius;
        [self setNeedsLayout];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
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
    self.glassContent.frame = bounds;
    self.glassContent.layer.cornerRadius = radius;
    CGRect contentBounds = self.glassContent.bounds;
    self.backdropLayer.frame = contentBounds;
    self.topGlow.frame = CGRectMake(0.0, 0.0, CGRectGetWidth(contentBounds),
                                    MIN(LGTopGlowHeight, CGRectGetHeight(contentBounds)));
    self.rim.frame = contentBounds;
    self.rimMask.frame = self.rim.bounds;

    // The stroke and shadow use an explicit rounded outline. The actual material keeps its continuous curve.
    CGRect strokeBounds = CGRectInset(self.rimMask.bounds, LGRimWidth * 0.5, LGRimWidth * 0.5);
    self.rimMask.path = CGRectIsEmpty(strokeBounds) ? NULL :
        [UIBezierPath bezierPathWithRoundedRect:strokeBounds cornerRadius:MAX(0.0, radius - LGRimWidth * 0.5)].CGPath;
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:radius].CGPath;
    [CATransaction commit];
}

@end
