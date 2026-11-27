#import "LGGlassView.h"
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static const CGFloat LGBaseBlurRadius = 16.0;
static const CGFloat LGBaseSaturation = 1.22;
static const CGFloat LGBaseBrightness = 0.04;
static const CGFloat LGBackdropCaptureScale = 0.5;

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
@property (nonatomic, strong) CALayer *backdropLayer;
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
    self.clipsToBounds = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    self.backdropLayer = [self makeBackdropLayer];
    if (self.backdropLayer) {
        [self.layer addSublayer:self.backdropLayer];
    } else {
        self.systemBlur = [[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        self.systemBlur.frame = self.bounds;
        self.systemBlur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:self.systemBlur];
    }
    return self;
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
    self.layer.cornerRadius = radius;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.backdropLayer.frame = self.bounds;
    [CATransaction commit];
}

@end
