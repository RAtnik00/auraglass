#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <notify.h>
#import <objc/runtime.h>
#import "DockRefraction.h"
#import "ClockRefraction.h"
#import "GlassPreferences.h"
#import "GlassMaterial.h"
#import "LiveRenderer/Backdrop.h"

static CGFloat LGCurrentGlassLevel = 1.0;
static NSHashTable<UIView *> *LGGlassViews;

@interface SBDockView : UIView
@property (nonatomic, readonly) UIView *backgroundView;
@end

static char DockRimKey;

@protocol LGWallpaperController <NSObject>
+ (instancetype)sharedInstance;
- (UIView *)homeScreenWallpaperView;
- (UIView *)homescreenWallpaperView;
@end

@interface UIApplication (LGHomeScreenState)
- (BOOL)isShowingHomescreen;
@end

@protocol LGLockScreenManager <NSObject>
+ (instancetype)sharedInstance;
- (BOOL)isLockScreenVisible;
@end

static char DockGlassKey;
static char DockGlassLayerKey;
static char DockSolidLayerKey;
static char DockTintKey;
static char DockReportedSolidKey;
static NSString *const LGBuildStamp = @(__DATE__ " " __TIME__);

static BOOL LGHomeScreenIsVisible(UIView *dock) {
    UIWindow *window = dock.window;
    if (!window || !CGRectIntersectsRect(window.bounds, [dock convertRect:dock.bounds toView:window])) {
        return NO;
    }
    for (UIView *view = dock; view; view = view.superview) {
        if (view.hidden || view.alpha < 0.01) {
            return NO;
        }
    }

    UIApplication *application = UIApplication.sharedApplication;
    if ([application respondsToSelector:@selector(isShowingHomescreen)] && [application isShowingHomescreen]) {
        return YES;
    }

    if (!window.isKeyWindow || application.applicationState != UIApplicationStateActive) {
        return NO;
    }
    Class<LGLockScreenManager> managerClass = (Class<LGLockScreenManager>)NSClassFromString(@"SBLockScreenManager");
    id<LGLockScreenManager> manager = class_getClassMethod(managerClass, @selector(sharedInstance))
        ? [managerClass sharedInstance] : nil;
    return [manager respondsToSelector:@selector(isLockScreenVisible)] && ![manager isLockScreenVisible];
}

static BOOL LGWallpaperCropHasCoverage(CGImageRef image) {
    uint8_t alpha[64] = {0};
    CGContextRef context = CGBitmapContextCreate(alpha, 8, 8, 8, 8, NULL, kCGImageAlphaOnly);
    if (!context) {
        return NO;
    }

    CGContextDrawImage(context, CGRectMake(0, 0, 8, 8), image);
    CGContextRelease(context);

    for (uint8_t value : alpha) {
        if (value < 24) {
            return NO;
        }
    }
    return YES;
}

static UIView *LGViewFromIvar(id owner, const char *name) {
    Ivar ivar = class_getInstanceVariable([owner class], name);
    if (!ivar || ivar_getTypeEncoding(ivar)[0] != '@') {
        return nil;
    }

    id view = object_getIvar(owner, ivar);
    return [view isKindOfClass:[UIView class]] ? view : nil;
}

typedef CGImageRef (^LGWallpaperRenderer)(CGImageRef source, CGRect crop, CGFloat cropScale);

@interface LGWallpaperFrame : NSObject
@property (nonatomic, strong) UIImage *image;
@property (nonatomic) CGRect bounds;
@property (nonatomic) CFTimeInterval capturedAt;
@end

@implementation LGWallpaperFrame
@end

static char WallpaperFramesKey;

static BOOL LGWallpaperCropFits(CGRect bounds, CGRect crop) {
    const CGFloat edgeTolerance = 8.0;
    if (CGRectIsEmpty(bounds) || CGRectIsEmpty(crop) || CGRectIsInfinite(crop) ||
        !CGRectContainsRect(CGRectInset(bounds, -edgeTolerance, -edgeTolerance), crop)) {
        return NO;
    }
    CGRect overlap = CGRectIntersection(bounds, crop);
    return CGRectGetWidth(overlap) >= 0.85 * CGRectGetWidth(crop) &&
           CGRectGetHeight(overlap) >= 0.85 * CGRectGetHeight(crop);
}

static UIImage *LGCaptureWallpaper(UIView *wallpaper, CGRect bounds, BOOL usePresentedFrame, BOOL reuseFrame) {
    // Adjacent SpringBoard surfaces can share the same wallpaper capture during layout.
    NSMutableDictionary<NSNumber *, LGWallpaperFrame *> *frames = nil;
    if (reuseFrame) {
        frames = objc_getAssociatedObject(wallpaper, &WallpaperFramesKey);
        if (!frames) {
            frames = [NSMutableDictionary dictionary];
            objc_setAssociatedObject(wallpaper, &WallpaperFramesKey, frames, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        LGWallpaperFrame *recent = frames[@(usePresentedFrame)];
        if (recent && CGRectEqualToRect(recent.bounds, bounds) && CACurrentMediaTime() - recent.capturedAt < 0.08) {
            return recent.image;
        }
    }

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = NO;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:bounds.size format:format];
    __block BOOL drewWallpaper = NO;
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        drewWallpaper = [wallpaper drawViewHierarchyInRect:(CGRect){CGPointZero, bounds.size}
                                       afterScreenUpdates:!usePresentedFrame];
    }];
    if (!drewWallpaper || !image.CGImage) {
        return nil;
    }
    if (frames) {
        LGWallpaperFrame *frame = [LGWallpaperFrame new];
        frame.image = image;
        frame.bounds = bounds;
        frame.capturedAt = CACurrentMediaTime();
        frames[@(usePresentedFrame)] = frame;
    }
    return image;
}

static UIImage *LGRenderWallpaperView(UIView *wallpaper, UIView *target,
                                      BOOL usePresentedFrame, CGFloat cropScale,
                                      BOOL reuseFrame, LGWallpaperRenderer render, NSString **diagnostic) {
    BOOL sourceIsWindow = [wallpaper isKindOfClass:UIWindow.class];
    UIWindow *wallpaperWindow = sourceIsWindow ? (UIWindow *)wallpaper : wallpaper.window;
    UIWindow *targetWindow = target.window;
    if (!wallpaperWindow || !targetWindow || wallpaperWindow.screen != targetWindow.screen) {
        *diagnostic = [NSString stringWithFormat:@"window mismatch (source=%@ target=%@)",
            NSStringFromClass(wallpaperWindow.class) ?: @"none", NSStringFromClass(targetWindow.class) ?: @"none"];
        return nil;
    }
    if (wallpaper == targetWindow || [target isDescendantOfView:wallpaper]) {
        *diagnostic = @"source also contains the target";
        return nil;
    }

    CGRect bounds = wallpaper.bounds;
    CGRect targetRect = [target convertRect:target.bounds toView:targetWindow];
    CGRect windowRect = [targetWindow convertRect:targetRect toWindow:wallpaperWindow];
    CGRect crop = [wallpaper convertRect:windowRect fromView:wallpaperWindow];
    CGPoint displayCenter = CGPointMake(CGRectGetMidX(targetWindow.bounds), CGRectGetMidY(targetWindow.bounds));
    CGPoint centerInWallpaperWindow = [targetWindow convertPoint:displayCenter toWindow:wallpaperWindow];
    CGPoint cropCenter = [wallpaper convertPoint:centerInWallpaperWindow fromView:wallpaperWindow];
    if (usePresentedFrame) {
        CALayer *displayedWallpaper = wallpaper.layer.presentationLayer;
        CALayer *displayedWindow = wallpaperWindow.layer.presentationLayer;
        if (displayedWallpaper && displayedWindow) {
            bounds = displayedWallpaper.bounds;
            crop = [displayedWallpaper convertRect:windowRect fromLayer:displayedWindow];
            cropCenter = [displayedWallpaper convertPoint:centerInWallpaperWindow fromLayer:displayedWindow];
        }
    }
    crop.origin.x = cropCenter.x + (crop.origin.x - cropCenter.x) * cropScale;
    crop.origin.y = cropCenter.y + (crop.origin.y - cropCenter.y) * cropScale;
    crop.size.width *= cropScale;
    crop.size.height *= cropScale;
    if (!LGWallpaperCropFits(bounds, crop)) {
        *diagnostic = [NSString stringWithFormat:@"crop %@ outside bounds %@ (target %@)",
            NSStringFromCGRect(crop), NSStringFromCGRect(bounds), NSStringFromCGRect(targetRect)];
        return nil;
    }

    UIImage *snapshot = LGCaptureWallpaper(wallpaper, bounds, usePresentedFrame, reuseFrame);
    if (!snapshot) {
        *diagnostic = @"UIKit не смог снять обои";
        return nil;
    }

    CGRect pixels = CGRectIntegral(CGRectOffset(crop, -bounds.origin.x, -bounds.origin.y));
    CGRect imageBounds = CGRectMake(0, 0, CGImageGetWidth(snapshot.CGImage),
                                    CGImageGetHeight(snapshot.CGImage));
    if (!LGWallpaperCropFits(imageBounds, pixels)) {
        *diagnostic = [NSString stringWithFormat:@"pixel crop %@ outside image %@",
            NSStringFromCGRect(pixels), NSStringFromCGRect(imageBounds)];
        return nil;
    }

    // Include pixels beyond the edge for the lens displacement and the Gaussian blur.
    const CGFloat padding = LGMaximumRefractionShift + 12.0;
    CGRect sampleRect = CGRectIntersection(CGRectInset(pixels, -padding, -padding), imageBounds);
    CGImageRef source = CGImageCreateWithImageInRect(snapshot.CGImage, sampleRect);
    if (!source || !LGWallpaperCropHasCoverage(source)) {
        if (source) {
            CGImageRelease(source);
        }
        sampleRect = CGRectIntersection(pixels, imageBounds);
        source = CGImageCreateWithImageInRect(snapshot.CGImage, sampleRect);
    }

    if (!source) {
        *diagnostic = @"Не удалось вырезать участок обоев";
        return nil;
    }
    if (!LGWallpaperCropHasCoverage(source)) {
        *diagnostic = @"Внутри участка есть пустоты на снимке";
        CGImageRelease(source);
        return nil;
    }

    // Keep the requested origin and dimensions. The renderer extends edge pixels when needed.
    CGRect targetInSource = CGRectOffset(pixels, -sampleRect.origin.x, -sampleRect.origin.y);
    CGImageRef refracted = render(source, targetInSource, cropScale);
    CGImageRelease(source);
    if (!refracted) {
        *diagnostic = @"Не удалось отрисовать линзу";
        return nil;
    }

    UIImage *image = [UIImage imageWithCGImage:refracted];
    CGImageRelease(refracted);
    return image;
}

static UIImage *LGRenderWallpaper(UIView *target, NSString *surface, CGFloat layerCropScale,
                                  LGWallpaperRenderer render, BOOL reuseFrame = NO, BOOL preferHomeWallpaper = YES,
                                  BOOL preferPresentedFrame = YES) {
    Class<LGWallpaperController> controllerClass =
        (Class<LGWallpaperController>)NSClassFromString(@"SBWallpaperController");
    if (!class_getClassMethod(controllerClass, @selector(sharedInstance))) {
        NSLog(@"[LiquidGlass16] Wallpaper controller unavailable");
        return nil;
    }

    id<LGWallpaperController> controller = [controllerClass sharedInstance];
    UIView *homeWallpaper = nil;
    if (preferHomeWallpaper) {
        if ([controller respondsToSelector:@selector(homeScreenWallpaperView)]) {
            homeWallpaper = controller.homeScreenWallpaperView;
        }
        if (![homeWallpaper isKindOfClass:UIView.class] &&
            [controller respondsToSelector:@selector(homescreenWallpaperView)]) {
            homeWallpaper = controller.homescreenWallpaperView;
        }
    }
    UIView *sources[] = {
        homeWallpaper,
        LGViewFromIvar(controller, "_wallpaperWindow"),
        LGViewFromIvar(controller, "_wallpaperContainerView"),
    };
    NSString *sourceNames[] = {@"home view", @"window", @"container"};
    const CGFloat cropScales[] = {1.0, 1.0, layerCropScale};
    const BOOL captureModes[] = {preferPresentedFrame, !preferPresentedFrame};

    for (BOOL usePresentedFrame : captureModes) {
        for (NSUInteger index = 0; index < sizeof(sources) / sizeof(sources[0]); ++index) {
            UIView *wallpaper = sources[index];
            if (![wallpaper isKindOfClass:UIView.class]) {
                continue;
            }

            NSString *failure = nil;
            CGFloat cropScale = cropScales[index];
            UIImage *image = LGRenderWallpaperView(wallpaper, target, usePresentedFrame,
                                                   cropScale, reuseFrame, render, &failure);
            if (image) {
                NSLog(@"[LiquidGlass16] %@ wallpaper captured (%@, presented=%d, scale=%.3f)",
                      surface, sourceNames[index], usePresentedFrame, cropScale);
                return image;
            }

            NSLog(@"[LiquidGlass16] %@ wallpaper capture failed (%@, presented=%d): %@",
                  surface, sourceNames[index], usePresentedFrame, failure);
        }
    }
    return nil;
}

static CGFloat LGHomeWallpaperScale(UIView *target) {
    // Measured on the 375 × 812 pt portrait Home Screen with the stock wallpaper.
    return CGSizeEqualToSize(target.window.bounds.size, CGSizeMake(375.0, 812.0)) ? 0.912 : 1.0;
}

static CGImageRef LGCreateDiffusedRefraction(CGImageRef source, CGRect crop, CGFloat radius,
                                             CGFloat level, CGFloat sigma, CGFloat centerOpacity) {
    static CIContext *context;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        context = [CIContext contextWithOptions:@{kCIContextCacheIntermediates: @NO}];
    });
    CIImage *original = [CIImage imageWithCGImage:source];
    CIImage *softened = [original.imageByClampingToExtent imageByApplyingGaussianBlurWithSigma:sigma];
    CGImageRef blurred = [context createCGImage:softened fromRect:original.extent];
    if (!blurred) {
        return NULL;
    }
    CGImageRef result = LGCreateRefractedRoundedImage(blurred, crop, radius, level, centerOpacity);
    CGImageRelease(blurred);
    return result;
}

static UIColor *LGDockTint(CGImageRef crop) {
    const size_t width = 8;
    const size_t height = 3;
    CGContextRef context = LGCreatePixelContext(width, height);
    if (!context) {
        return nil;
    }
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), crop);

    const uint8_t *pixels = (const uint8_t *)CGBitmapContextGetData(context);
    size_t stride = CGBitmapContextGetBytesPerRow(context);
    unsigned int channels[4] = {0};
    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            const uint8_t *pixel = pixels + y * stride + x * 4;
            for (size_t channel = 0; channel < 4; ++channel) {
                channels[channel] += pixel[channel];
            }
        }
    }
    CGContextRelease(context);
    if (!channels[3]) {
        return nil;
    }

    // Keep dark wallpapers readable while carrying their hue into the solid fill.
    CGFloat weight = 0.60 / channels[3];
    return [UIColor colorWithRed:0.24 + channels[0] * weight
                           green:0.24 + channels[1] * weight
                            blue:0.24 + channels[2] * weight
                           alpha:1.0];
}

static void LGUpdateDockFill(UIView *background, CALayer *rim, CGFloat level) {
    UIColor *tint = objc_getAssociatedObject(background, &DockTintKey);
    CALayer *solid = objc_getAssociatedObject(background, &DockSolidLayerKey);
    if (!solid && level >= 1.0) {
        return;
    }
    if (!solid) {
        solid = [CALayer layer];
        objc_setAssociatedObject(background, &DockSolidLayerKey, solid, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CALayer *preview = objc_getAssociatedObject(background, &DockGlassLayerKey);
    if (solid.superlayer != background.layer) {
        [background.layer insertSublayer:solid below:preview.superlayer == background.layer ? preview : rim];
    }
    solid.frame = rim.frame;
    solid.cornerRadius = rim.cornerRadius;
    solid.cornerCurve = rim.cornerCurve;
    solid.backgroundColor = (tint ?: [UIColor colorWithWhite:0.32 alpha:1.0]).CGColor;
    solid.opacity = 1.0 - level;
}

static void LGShowDockGlass(UIView *background, CALayer *rim, CGFloat level, NSUInteger attempt = 0) {
    CALayer *preview = objc_getAssociatedObject(background, &DockGlassLayerKey);
    if (level <= 0.0) {
        [preview removeFromSuperlayer];
        objc_setAssociatedObject(background, &DockGlassLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (objc_getAssociatedObject(background, &DockTintKey)) {
            objc_setAssociatedObject(background, &DockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
    }

    preview.opacity = 0.72 * level;
    CGFloat tintAmount = level > 0.0 ? LGGlassTintAmount : 0.0;
    NSArray *request = @[@(level), @(tintAmount)];
    if (!background.window || [request isEqual:objc_getAssociatedObject(background, &DockGlassKey)]) {
        return;
    }

    objc_setAssociatedObject(background, &DockGlassKey, request, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, attempt == 0 ? NSEC_PER_SEC / 4 : NSEC_PER_SEC / 2),
                   dispatch_get_main_queue(), ^{
        if (LGCurrentGlassLevel != level || (level > 0.0 && LGGlassTintAmount != tintAmount) ||
            objc_getAssociatedObject(background, &DockGlassKey) != request) {
            return;
        }
        if (!background.window || rim.superlayer != background.layer) {
            objc_setAssociatedObject(background, &DockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        if (!LGHomeScreenIsVisible(background)) {
            objc_setAssociatedObject(background, &DockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (attempt < 2) {
                LGShowDockGlass(background, rim, level, attempt + 1);
            } else {
                NSLog(@"[LiquidGlass16] Dock capture deferred (build=%@ level=%.0f keyWindow=%d)",
                      LGBuildStamp, level * 100.0, background.window.isKeyWindow);
            }
            return;
        }

        __block UIColor *tint = nil;
        UIImage *image = LGRenderWallpaper(background, @"Dock", LGHomeWallpaperScale(background),
            ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
                CGRect bounds = CGRectMake(0, 0, CGImageGetWidth(source), CGImageGetHeight(source));
                CGImageRef sample = CGImageCreateWithImageInRect(source, CGRectIntersection(crop, bounds));
                if (sample) {
                    tint = LGDockTint(sample);
                    if (level <= 0.0) {
                        return sample;
                    }
                    CGImageRelease(sample);
                }
                return LGCreateDiffusedRefraction(source, crop, rim.cornerRadius * cropScale, level,
                                                  0.25 + 1.65 * tintAmount, 1.0);
            });
        if (objc_getAssociatedObject(background, &DockGlassKey) != request) {
            return;
        }
        if (!image.CGImage) {
            objc_setAssociatedObject(background, &DockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (attempt < 2) {
                LGShowDockGlass(background, rim, level, attempt + 1);
            }
            return;
        }
        if (tint) {
            objc_setAssociatedObject(background, &DockTintKey, tint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            LGUpdateDockFill(background, rim, level);
            [CATransaction commit];
        }
        if (level <= 0.0) {
            NSLog(@"[LiquidGlass16] Dock solid wallpaper tint: %@", tint ? @"sampled" : @"fallback");
            return;
        }

        CALayer *preview = objc_getAssociatedObject(background, &DockGlassLayerKey);
        if (!preview) {
            preview = [CALayer layer];
            objc_setAssociatedObject(background, &DockGlassLayerKey, preview, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        preview.frame = rim.frame;
        preview.cornerRadius = rim.cornerRadius;
        preview.cornerCurve = rim.cornerCurve;
        preview.masksToBounds = YES;
        preview.opacity = 0.72 * level;
        preview.contents = (__bridge id)image.CGImage;
        [background.layer insertSublayer:preview below:rim];
        NSLog(@"[LiquidGlass16] Dock glass installed");
    });
}

%hook SBDockView

- (void)layoutSubviews {
    %orig;
    [LGGlassViews addObject:self];

    UIView *background = [self respondsToSelector:@selector(backgroundView)] ? self.backgroundView : nil;
    if (![background isKindOfClass:UIView.class]) {
        background = LGViewFromIvar(self, "_backgroundView");
    }
    CGFloat level = LGCurrentGlassLevel;
    BOOL reportedSolid = objc_getAssociatedObject(self, &DockReportedSolidKey) != nil;
    if (level <= 0.0 && !reportedSolid && self.window) {
        NSLog(@"[LiquidGlass16] Dock solid: host=%@ opacity=%.2f hidden=%d home=%d reduceTransparency=%d",
              NSStringFromClass(background.class) ?: @"missing", background.alpha, background.hidden,
              LGHomeScreenIsVisible(background), UIAccessibilityIsReduceTransparencyEnabled());
        objc_setAssociatedObject(self, &DockReportedSolidKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (level > 0.0 && reportedSolid) {
        objc_setAssociatedObject(self, &DockReportedSolidKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (![background isDescendantOfView:self] ||
        CGRectIsEmpty(background.bounds)) {
        return;
    }

    LGGlassEdge *rim = objc_getAssociatedObject(background, &DockRimKey);
    if (!rim) {
        rim = [LGGlassEdge layer];
        objc_setAssociatedObject(background, &DockRimKey, rim, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    if (rim.superlayer != background.layer) {
        [background.layer addSublayer:rim];
    }

    CGFloat radius = background.layer.cornerRadius;
    CALayerCornerCurve curve = background.layer.cornerCurve;
    if (radius <= 0.0) {
        radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * 0.32;
        curve = kCACornerCurveContinuous;
    }
    rim.cornerRadius = radius;
    rim.cornerCurve = curve;
    [rim updateForBounds:background.bounds radius:radius cornerCurve:curve level:0.72 * level];
    [rim setMaterialTint:LGGlassTintColor(background, level)];
    LGUpdateDockFill(background, rim, level);
    BOOL live = LGUpdateLiveBackdrop(background.layer, rim, background.traitCollection, LGHostIdentifierDock,
                                     radius, curve, level);
    if (live) {
        CALayer *snapshot = objc_getAssociatedObject(background, &DockGlassLayerKey);
        [snapshot removeFromSuperlayer];
        objc_setAssociatedObject(background, &DockGlassLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(background, &DockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    [CATransaction commit];
    if (!live) {
        LGShowDockGlass(background, rim, level);
    }
}

- (void)didMoveToWindow {
    %orig;
    [self setNeedsLayout];
}

%end
@interface CSProminentTimeView : UIView
@property (nonatomic, readonly) UILabel *textLabel;
@end

@interface CSProminentDisplayView : UIView
@property (nonatomic, readonly) CSProminentTimeView *timeView;
@end

@interface LGClockGlass : NSObject
@property (nonatomic, weak) UILabel *label;
@property (nonatomic, strong) UIVisualEffectView *view;
@property (nonatomic, strong) UIImageView *fillView;
@property (nonatomic, strong) CALayer *opacityMask;
@property (nonatomic) BOOL reportedSolid;
@property (nonatomic) BOOL reportedSolidVisible;
@end

@implementation LGClockGlass
@end

static char ClockGlassKey;
static char ClockGlassTextKey;
static char ClockRimViewKey;
static char ClockRefractionViewKey;
static char ClockRefractionRequestKey;

@interface LGClockRefractionRequest : NSObject
@property (nonatomic, strong) UIImage *glyphs;
@property (nonatomic, weak) UIWindow *window;
@property (nonatomic) CGRect rect;
@property (nonatomic) CGFloat level;
@property (nonatomic) CFTimeInterval failedAt;
@end

@implementation LGClockRefractionRequest
@end

static UIImage *LGClockMask(UILabel *label, NSAttributedString *text) {
    NSMutableAttributedString *filled = [text mutableCopy];
    NSRange characters = NSMakeRange(0, filled.length);
    [filled removeAttribute:NSStrokeWidthAttributeName range:characters];
    [filled removeAttribute:NSStrokeColorAttributeName range:characters];
    [filled removeAttribute:NSShadowAttributeName range:characters];
    [filled removeAttribute:NSBackgroundColorAttributeName range:characters];
    [filled addAttribute:NSForegroundColorAttributeName value:UIColor.whiteColor range:characters];

    UILabel *mask = [[UILabel alloc] initWithFrame:(CGRect){CGPointZero, label.bounds.size}];
    mask.font = label.font;
    mask.textAlignment = label.textAlignment;
    mask.numberOfLines = label.numberOfLines;
    mask.lineBreakMode = label.lineBreakMode;
    mask.adjustsFontSizeToFitWidth = label.adjustsFontSizeToFitWidth;
    mask.minimumScaleFactor = label.minimumScaleFactor;
    mask.baselineAdjustment = label.baselineAdjustment;
    mask.attributedText = filled;

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    format.scale = label.window.screen.scale ?: UIScreen.mainScreen.scale;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:mask.bounds.size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect textRect = [mask textRectForBounds:mask.bounds limitedToNumberOfLines:mask.numberOfLines];
        [mask drawTextInRect:textRect];
    }];
}

static UIImage *LGClockRim(UIImage *mask) {
    CGImageRef glyphs = mask.CGImage;
    if (!glyphs) {
        return nil;
    }

    size_t width = CGImageGetWidth(glyphs);
    size_t height = CGImageGetHeight(glyphs);
    CGContextRef coverage = CGBitmapContextCreate(NULL, width, height, 8, 0, NULL, kCGImageAlphaOnly);
    if (!coverage) {
        return nil;
    }

    CGContextRef rim = LGCreatePixelContext(width, height);
    if (!rim) {
        CGContextRelease(coverage);
        return nil;
    }

    CGContextDrawImage(coverage, CGRectMake(0, 0, width, height), glyphs);
    const uint8_t *alpha = (const uint8_t *)CGBitmapContextGetData(coverage);
    uint8_t *pixels = (uint8_t *)CGBitmapContextGetData(rim);
    size_t alphaStride = CGBitmapContextGetBytesPerRow(coverage);
    size_t rimStride = CGBitmapContextGetBytesPerRow(rim);
    size_t step = (size_t)MAX(1.0, round(mask.scale * 0.75));
    BOOL drewRim = NO;

    for (size_t y = 0; y < height; ++y) {
        size_t top = y >= step ? y - step : 0;
        size_t bottom = MIN(y + step, height - 1);
        for (size_t x = 0; x < width; ++x) {
            uint8_t center = alpha[y * alphaStride + x];
            if (!center) {
                continue;
            }

            size_t left = x >= step ? x - step : 0;
            size_t right = MIN(x + step, width - 1);
            uint8_t above = alpha[top * alphaStride + x];
            uint8_t below = alpha[bottom * alphaStride + x];
            uint8_t west = alpha[y * alphaStride + left];
            uint8_t east = alpha[y * alphaStride + right];
            uint8_t interior = MIN(MIN(above, below), MIN(west, east));
            CGFloat edge = MAX(0, (int)center - (int)interior);
            CGFloat light = ((CGFloat)below - above + 0.25 * ((CGFloat)east - west)) / 255.0;
            CGFloat opacity = 0.23 + 0.29 * MAX(0.0, MIN(light, 1.0));
            uint8_t value = (uint8_t)lround(edge * opacity);
            drewRim |= value > 0;

            uint8_t *pixel = pixels + y * rimStride + x * 4;
            pixel[0] = value;
            pixel[1] = value;
            pixel[2] = value;
            pixel[3] = value;
        }
    }

    CGImageRef image = drewRim ? CGBitmapContextCreateImage(rim) : NULL;
    CGContextRelease(rim);
    CGContextRelease(coverage);
    if (!image) {
        return nil;
    }

    UIImage *result = [UIImage imageWithCGImage:image scale:mask.scale orientation:UIImageOrientationUp];
    CGImageRelease(image);
    return result;
}

static CGRect LGClockCaptureRect(UILabel *label, UIVisualEffectView *glass) {
    UIWindow *window = label.window;
    if (!window || glass.window != window || glass.hidden) {
        return CGRectNull;
    }
    CGRect rect = CGRectIntegral([label convertRect:label.bounds toView:window]);
    // Cover Sheet keeps the clock in its window even when it slides off screen.
    return LGWallpaperCropFits(window.bounds, rect) ? rect : CGRectNull;
}

static void LGQueueClockRefraction(UILabel *label, UIVisualEffectView *glass, UIImageView *refraction,
                                   LGClockRefractionRequest *request, BOOL canRetry) {
    __weak UILabel *weakLabel = label;
    __weak UIVisualEffectView *weakGlass = glass;
    __weak UIImageView *weakRefraction = refraction;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        UILabel *target = weakLabel;
        UIVisualEffectView *material = weakGlass;
        UIImageView *imageView = weakRefraction;
        if (objc_getAssociatedObject(imageView, &ClockRefractionRequestKey) != request) {
            return;
        }
        if (!request.window || target.window != request.window || LGCurrentGlassLevel != request.level ||
            ((UIImageView *)material.maskView).image != request.glyphs ||
            !CGRectEqualToRect(LGClockCaptureRect(target, material), request.rect)) {
            objc_setAssociatedObject(imageView, &ClockRefractionRequestKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }

        // After a respring the presented wallpaper can still be incomplete on Cover Sheet.
        UIImage *image = LGRenderWallpaper(target, @"Clock", 1.0,
            ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
                return LGCreateRefractedClockImage(source, crop, request.glyphs.CGImage, request.glyphs.scale, request.level);
            }, NO, NO, NO);
        if (objc_getAssociatedObject(imageView, &ClockRefractionRequestKey) != request) {
            return;
        }
        if (image) {
            imageView.image = image;
        } else if (canRetry) {
            LGQueueClockRefraction(target, material, imageView, request, NO);
        } else {
            request.failedAt = CACurrentMediaTime();
        }
    });
}

static void LGClearClockRefraction(UIImageView *refraction) {
    refraction.image = nil;
    if (refraction) {
        objc_setAssociatedObject(refraction, &ClockRefractionRequestKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void LGShowClockRefraction(UILabel *label, UIVisualEffectView *glass, CGFloat level) {
    UIImageView *refraction = objc_getAssociatedObject(glass, &ClockRefractionViewKey);
    CGRect rect = LGClockCaptureRect(label, glass);
    UIImage *glyphs = ((UIImageView *)glass.maskView).image;
    if (CGRectIsNull(rect) || !glyphs.CGImage) {
        LGClearClockRefraction(refraction);
        return;
    }

    if (!refraction) {
        refraction = [[UIImageView alloc] initWithFrame:(CGRect){CGPointZero, glass.bounds.size}];
        refraction.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [glass.contentView insertSubview:refraction atIndex:0];
        objc_setAssociatedObject(glass, &ClockRefractionViewKey, refraction, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    refraction.alpha = 0.72 * level;
    LGClockRefractionRequest *previous = objc_getAssociatedObject(refraction, &ClockRefractionRequestKey);
    if (previous.glyphs == glyphs && previous.window == label.window && previous.level == level &&
        CGRectEqualToRect(previous.rect, rect) &&
        (previous.failedAt == 0.0 || CACurrentMediaTime() - previous.failedAt < 1.0)) {
        return;
    }

    refraction.image = nil;
    LGClockRefractionRequest *request = [LGClockRefractionRequest new];
    request.glyphs = glyphs;
    request.window = label.window;
    request.rect = rect;
    request.level = level;
    objc_setAssociatedObject(refraction, &ClockRefractionRequestKey, request, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    LGQueueClockRefraction(label, glass, refraction, request, YES);
}

static void LGSetClockGlyphHidden(CALayer *labelLayer, CALayer *mask, BOOL hidden) {
    if (labelLayer.mask && labelLayer.mask != mask) {
        return;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (hidden) {
        mask.frame = labelLayer.bounds;
        labelLayer.mask = mask;
    } else if (labelLayer.mask == mask) {
        labelLayer.mask = nil;
    }
    [CATransaction commit];
}

static void LGHideClockBlur(UIVisualEffectView *glass) {
    if (!glass.superview) {
        return;
    }
    [glass removeFromSuperview];
    LGClearClockRefraction(objc_getAssociatedObject(glass, &ClockRefractionViewKey));
}

static void LGDetachClockGlass(LGClockGlass *clockGlass) {
    if (clockGlass) {
        LGSetClockGlyphHidden(clockGlass.label.layer, clockGlass.opacityMask, NO);
        [clockGlass.fillView removeFromSuperview];
        LGHideClockBlur(clockGlass.view);
    }
}

static UIColor *LGClockFillColor(UILabel *label, NSAttributedString *text) {
    __block UIColor *color = label.textColor;
    [text enumerateAttribute:NSForegroundColorAttributeName inRange:NSMakeRange(0, text.length) options:0
                   usingBlock:^(id value, NSRange range, BOOL *stop) {
        if ([value isKindOfClass:UIColor.class] && CGColorGetAlpha([value CGColor]) > 0.0) {
            color = value;
            *stop = YES;
        }
    }];
    UIColor *resolved = [color resolvedColorWithTraitCollection:label.traitCollection];
    return resolved && CGColorGetAlpha(resolved.CGColor) > 0.0
        ? [resolved colorWithAlphaComponent:1.0] : UIColor.whiteColor;
}

static BOOL LGPlaceClockFill(UIImageView *fill, UILabel *label, CGFloat opacity, BOOL solid) {
    Class vibrancyClass = NSClassFromString(@"BSUIVibrancyEffectView");
    Class displayClass = NSClassFromString(@"CSProminentDisplayView");
    UIView *vibrancy = nil;
    UIView *anchor = label;
    for (UIView *ancestor = label.superview; ancestor.superview; ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:vibrancyClass]) {
            vibrancy = ancestor;
            anchor = ancestor;
        }
        if (vibrancy && [ancestor.superview isKindOfClass:displayClass]) {
            anchor = ancestor;
            break;
        }
    }

    UIView *host = anchor.superview;
    BOOL hidden = label.hidden;
    // The portal renders its source even when the source views have zero alpha.
    BOOL followSourceOpacity = !solid || !vibrancy;
    for (UIView *ancestor = label.superview; ancestor && ancestor != host; ancestor = ancestor.superview) {
        hidden |= ancestor.hidden;
        if (followSourceOpacity && ancestor != vibrancy) {
            opacity *= ancestor.alpha;
        }
    }

    // Use the label's coordinate basis because the vibrancy view may be nested or scaled.
    CGRect bounds = label.bounds;
    CGPoint midpoint = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    CGPoint center = [label convertPoint:midpoint toView:host];
    CGPoint right = [label convertPoint:CGPointMake(midpoint.x + 1.0, midpoint.y) toView:host];
    CGPoint down = [label convertPoint:CGPointMake(midpoint.x, midpoint.y + 1.0) toView:host];
    fill.bounds = bounds;
    fill.center = center;
    fill.transform = CGAffineTransformMake(right.x - center.x, right.y - center.y,
                                           down.x - center.x, down.y - center.y, 0.0, 0.0);
    fill.alpha = opacity;
    fill.hidden = hidden;
    fill.layer.zPosition = anchor.layer.zPosition;
    if (fill.superview != host) {
        [host insertSubview:fill aboveSubview:anchor];
    }
    return vibrancy != nil;
}

static void LGApplyClockGlass(CSProminentTimeView *clock) {
    if (![clock respondsToSelector:@selector(textLabel)]) {
        return;
    }

    UILabel *label = clock.textLabel;
    LGClockGlass *clockGlass = objc_getAssociatedObject(clock, &ClockGlassKey);
    if (clockGlass && clockGlass.label != label) {
        LGDetachClockGlass(clockGlass);
        objc_setAssociatedObject(clock, &ClockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        clockGlass = nil;
    }

    CGFloat level = LGCurrentGlassLevel;
    if (![label isKindOfClass:UILabel.class] || !label.superview || CGRectIsEmpty(label.bounds)) {
        LGDetachClockGlass(clockGlass);
        return;
    }

    NSAttributedString *text = label.attributedText;
    if (!text.length && label.text.length) {
        text = [[NSAttributedString alloc] initWithString:label.text attributes:@{
            NSFontAttributeName: label.font ?: [UIFont systemFontOfSize:UIFont.labelFontSize],
            NSForegroundColorAttributeName: label.textColor ?: UIColor.labelColor
        }];
    }
    if (!text.length) {
        LGDetachClockGlass(clockGlass);
        return;
    }

    if (!clockGlass) {
        clockGlass = [LGClockGlass new];
        clockGlass.label = label;
        clockGlass.opacityMask = [CALayer layer];
        clockGlass.opacityMask.backgroundColor = UIColor.clearColor.CGColor;
        clockGlass.fillView = [[UIImageView alloc] init];
        clockGlass.fillView.userInteractionEnabled = NO;
        clockGlass.fillView.accessibilityElementsHidden = YES;
        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
        clockGlass.view = [[UIVisualEffectView alloc] initWithEffect:blur];
        clockGlass.view.userInteractionEnabled = NO;
        clockGlass.view.accessibilityElementsHidden = YES;
        objc_setAssociatedObject(clock, &ClockGlassKey, clockGlass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    UIVisualEffectView *glass = clockGlass.view;
    UIImageView *fill = clockGlass.fillView;
    BOOL hasNativeMask = label.maskView || (label.layer.mask && label.layer.mask != clockGlass.opacityMask);
    glass.bounds = label.bounds;
    glass.center = label.center;
    glass.transform = label.transform;
    glass.hidden = label.hidden;

    NSAttributedString *previous = objc_getAssociatedObject(glass, &ClockGlassTextKey);
    if (!previous || ![text isEqualToAttributedString:previous] ||
        !CGRectEqualToRect(glass.maskView.frame, label.bounds)) {
        UIImage *mask = LGClockMask(label, text);
        UIImage *rim = LGClockRim(mask);
        if (!mask.CGImage || !rim.CGImage) {
            LGDetachClockGlass(clockGlass);
            return;
        }

        UIImageView *maskView = [[UIImageView alloc] initWithImage:mask];
        maskView.frame = label.bounds;
        glass.maskView = maskView;
        fill.image = [mask imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];

        UIImageView *rimView = objc_getAssociatedObject(glass, &ClockRimViewKey);
        if (!rimView) {
            rimView = [[UIImageView alloc] init];
            rimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [glass.contentView addSubview:rimView];
            objc_setAssociatedObject(glass, &ClockRimViewKey, rimView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        rimView.frame = (CGRect){CGPointZero, glass.bounds.size};
        rimView.image = rim;
        objc_setAssociatedObject(glass, &ClockGlassTextKey, text, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }

    // SpringBoard composites the native clock through a vibrancy portal on iOS 16.
    fill.tintColor = LGClockFillColor(label, text);
    BOOL solid = level <= 0.0;
    CGFloat fillOpacity = 1.0 - level + 0.52 * LGGlassTintOpacity(level);
    BOOL outsideVibrancy = LGPlaceClockFill(fill, label, hasNativeMask && !solid ? 0.0 : fillOpacity, solid);
    if (solid) {
        UIWindow *window = fill.window;
        BOOL onScreen = window && CGRectIntersectsRect(window.bounds, [fill convertRect:fill.bounds toView:window]);
        BOOL visible = onScreen && fill.alpha > 0.0 && !fill.hidden;
        if (!clockGlass.reportedSolid || clockGlass.reportedSolidVisible != visible) {
            NSLog(@"[LiquidGlass16] Clock solid: host=%@ outsideVibrancy=%d opacity=%.2f hidden=%d onScreen=%d",
                  NSStringFromClass(fill.superview.class), outsideVibrancy, fill.alpha, fill.hidden, onScreen);
        }
        clockGlass.reportedSolidVisible = visible;
    }
    clockGlass.reportedSolid = solid;
    if (solid || hasNativeMask) {
        LGSetClockGlyphHidden(label.layer, clockGlass.opacityMask, NO);
        LGHideClockBlur(glass);
        return;
    }

    UIImageView *rimView = objc_getAssociatedObject(glass, &ClockRimViewKey);
    rimView.alpha = level;
    if (glass.superview != label.superview) {
        [label.superview insertSubview:glass belowSubview:label];
    }
    LGSetClockGlyphHidden(label.layer, clockGlass.opacityMask, YES);
    LGShowClockRefraction(label, glass, level);
}

%hook CSProminentTimeView

- (void)layoutSubviews {
    %orig;
    [LGGlassViews addObject:self];
    LGApplyClockGlass(self);
}

- (void)setDate:(NSDate *)date {
    %orig;
    LGApplyClockGlass(self);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        LGDetachClockGlass(objc_getAssociatedObject(self, &ClockGlassKey));
    }
}

%end

%hook CSProminentDisplayView

- (void)layoutSubviews {
    %orig;
    if (LGCurrentGlassLevel < 1.0 && [self respondsToSelector:@selector(timeView)]) {
        [self.timeView setNeedsLayout];
    }
}

%end

%group ClockDisplayDate

%hook CSProminentDisplayView

- (void)setDisplayDate:(NSDate *)date {
    %orig;
    if ([self respondsToSelector:@selector(timeView)]) {
        [self.timeView setNeedsLayout];
    }
}

%end

%end

@interface SBFolderBackgroundView : UIView
@property (nonatomic, readonly) CGFloat continuousCornerRadius;
@end

@interface SBFolderIconImageView : UIView
@end

@interface SBFolderTitleTextField : UITextField
@property (nonatomic, readonly) BOOL showingEditUI;
- (void)setShowsEditUI:(BOOL)shows animated:(BOOL)animated;
@end

@interface SBFloatyFolderView : UIView
- (CGRect)_frameForScalingView;
- (UIView *)borrowScalingView;
- (void)returnScalingView;
@end

typedef NS_ENUM(NSUInteger, LGFolderSurface) {
    LGFolderSurfacePreview,
    LGFolderSurfacePanel,
    LGFolderSurfaceRename,
};

@interface LGFolderGlass : NSObject
@property (nonatomic, strong) CALayer *surface;
@property (nonatomic, strong) LGGlassEdge *edge;
@property (nonatomic, weak) CALayer *tintLayer;
@property (nonatomic) float nativeTintOpacity;
@property (nonatomic) float appliedTintOpacity;
@end

@implementation LGFolderGlass
@end

static char FolderGlassKey;
static char FolderTitleLayoutKey;

@interface LGFolderTitleLayout : NSObject
@property (nonatomic, strong) UIFont *nativeFont;
@property (nonatomic) NSTextAlignment nativeAlignment;
@property (nonatomic) CGRect nativeBounds;
@property (nonatomic) CGPoint nativeCenter;
@property (nonatomic, strong) UIFont *font;
@property (nonatomic) NSTextAlignment alignment;
@property (nonatomic) CGRect bounds;
@property (nonatomic) CGPoint center;
@end

@implementation LGFolderTitleLayout
@end

static void LGAnimateLayerOpacity(CALayer *layer, float opacity, CFTimeInterval duration) {
    if (layer.opacity == opacity) {
        return;
    }
    float fromOpacity = layer.presentationLayer ? layer.presentationLayer.opacity : layer.opacity;
    layer.opacity = opacity;
    [layer removeAnimationForKey:@"LGOpacity"];
    if (duration <= 0.0 || fromOpacity == opacity) {
        return;
    }
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(fromOpacity);
    fade.toValue = @(opacity);
    fade.duration = duration;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [layer addAnimation:fade forKey:@"LGOpacity"];
}

static SBFloatyFolderView *LGFloatyFolderContainingView(UIView *view) {
    Class folderClass = NSClassFromString(@"SBFloatyFolderView");
    for (UIView *ancestor = view.superview; ancestor; ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:folderClass]) {
            return (SBFloatyFolderView *)ancestor;
        }
    }
    return nil;
}

static BOOL LGIsHomeFolderView(UIView *view, BOOL requireOpenFolder) {
    Class openFolder = NSClassFromString(@"SBFloatyFolderView");
    Class folderClip = NSClassFromString(@"SBFloatyFolderBackgroundClipView");
    Class folderIcon = NSClassFromString(@"SBFolderIconImageView");
    BOOL insideOpenFolder = NO;
    for (UIView *ancestor = view.superview; ancestor; ancestor = ancestor.superview) {
        if ([NSStringFromClass(ancestor.class) hasPrefix:@"SBHLibrary"] ||
            (requireOpenFolder && [ancestor isKindOfClass:folderIcon])) {
            return NO;
        }
        insideOpenFolder |= [ancestor isKindOfClass:openFolder] || [ancestor isKindOfClass:folderClip];
    }
    return !requireOpenFolder || insideOpenFolder;
}

static void LGRestoreFolderTint(LGFolderGlass *glass) {
    CALayer *tint = glass.tintLayer;
    if (tint && tint.opacity == glass.appliedTintOpacity) {
        tint.opacity = glass.nativeTintOpacity;
    }
    glass.tintLayer = nil;
}

static void LGSetFolderTintOpacity(LGFolderGlass *glass, CALayer *tintLayer, CGFloat multiplier) {
    if (!tintLayer || multiplier >= 1.0) {
        LGRestoreFolderTint(glass);
        return;
    }

    if (glass.tintLayer != tintLayer) {
        LGRestoreFolderTint(glass);
        glass.tintLayer = tintLayer;
        glass.nativeTintOpacity = tintLayer.opacity;
    } else if (tintLayer.opacity != glass.appliedTintOpacity) {
        glass.nativeTintOpacity = tintLayer.opacity;
    }
    glass.appliedTintOpacity = glass.nativeTintOpacity * multiplier;
    tintLayer.opacity = glass.appliedTintOpacity;
}

static void LGUpdateFolderTint(LGFolderGlass *glass, UIView *panel, CGFloat level) {
    UIView *tint = LGViewFromIvar(panel, "_tintView");
    UIView *blur = LGViewFromIvar(panel, "_blurView");
    if (tint == panel || blur == panel || blur == tint || blur.hidden || blur.alpha <= 0.01 ||
        ![tint isDescendantOfView:panel] || ![blur isDescendantOfView:panel] ||
        [blur isDescendantOfView:tint]) {
        LGRestoreFolderTint(glass);
        return;
    }
    // Keep the native blur and reduce the separate tint as the glass becomes clearer.
    LGSetFolderTintOpacity(glass, tint.layer, 1.0 - 0.85 * level);
}

static CALayer *LGFolderRenameBackground(UITextField *field) {
    // UIKit's background provider installs a separate view below the text and controls.
    Class backgroundClasses[] = {
        NSClassFromString(@"UITextFieldBackgroundView"),
        NSClassFromString(@"_UITextFieldRoundedRectBackgroundViewNeue"),
        NSClassFromString(@"_UITextFieldSystemBackgroundView"),
        NSClassFromString(@"_UITextFieldImageBackgroundView"),
    };
    for (CALayer *layer in field.layer.sublayers) {
        for (Class backgroundClass : backgroundClasses) {
            if (backgroundClass && [(id)layer.delegate isKindOfClass:backgroundClass]) {
                return layer;
            }
        }
    }
    return nil;
}

static void LGRemoveFolderGlass(UIView *background) {
    LGFolderGlass *glass = objc_getAssociatedObject(background, &FolderGlassKey);
    if (!glass) {
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    LGRestoreFolderTint(glass);
    [glass.surface removeFromSuperlayer];
    [CATransaction commit];
    objc_setAssociatedObject(background, &FolderGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static LGFolderGlass *LGCreateFolderGlass(UIView *background, LGFolderSurface surface) {
    BOOL behindContent = surface == LGFolderSurfaceRename;
    LGFolderGlass *glass = [LGFolderGlass new];
    glass.surface = [CALayer layer];
    glass.surface.masksToBounds = YES;
    glass.surface.opacity = behindContent ? 0.0 : 1.0;

    glass.edge = [LGGlassEdge layer];
    [glass.surface addSublayer:glass.edge];

    if (behindContent) {
        [background.layer insertSublayer:glass.surface atIndex:0];
    } else {
        [background.layer addSublayer:glass.surface];
    }
    objc_setAssociatedObject(background, &FolderGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return glass;
}

static UIColor *LGFolderFill(LGFolderSurface surface, CGFloat level) {
    const CGFloat minimumOpacity[] = {0.05, 0.04, 0.24};
    CGFloat opacity = 1.0 - level + minimumOpacity[surface] * level;
    return [UIColor colorWithRed:0.31 green:0.35 blue:0.42 alpha:opacity];
}

static void LGApplyFolderGlass(UIView *owner, UIView *background, CGFloat radius, LGFolderSurface surface) {
    if (!background.window || background.hidden || CGRectIsEmpty(background.bounds)) {
        LGRemoveFolderGlass(background);
        return;
    }
    [LGGlassViews addObject:owner];

    CGFloat halfSide = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) / 2.0;
    radius = MIN(radius, halfSide);
    CGFloat level = LGCurrentGlassLevel;
    BOOL behindContent = surface == LGFolderSurfaceRename;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    LGFolderGlass *glass = objc_getAssociatedObject(background, &FolderGlassKey);
    if (!glass) {
        glass = LGCreateFolderGlass(background, surface);
    }
    glass.surface.hidden = NO;
    glass.surface.frame = background.bounds;
    glass.surface.cornerRadius = radius;
    glass.surface.cornerCurve = behindContent ? kCACornerCurveCircular : kCACornerCurveContinuous;
    glass.surface.backgroundColor = LGFolderFill(surface, level).CGColor;
    [glass.edge updateForBounds:glass.surface.bounds radius:radius cornerCurve:glass.surface.cornerCurve
                         level:(surface == LGFolderSurfacePreview ? 0.72 : 1.0) * level];
    [glass.edge setMaterialTint:LGGlassTintColor(owner, level)];
    if (!behindContent) {
        // Use the native folder background through the crossfade from preview to panel.
        LGUpdateFolderTint(glass, background, level);
        enum LGHostIdentifier host = surface == LGFolderSurfacePreview ? LGHostIdentifierFolderIcon : LGHostIdentifierOpenFolder;
        LGUpdateLiveBackdrop(glass.surface, glass.edge, owner.traitCollection, host, radius, glass.surface.cornerCurve, level);
    }
    [CATransaction commit];
}

static void LGApplyFolderTitleGlass(SBFolderTitleTextField *field) {
    if (!field.window || field.hidden || CGRectIsEmpty(field.bounds) || !LGIsHomeFolderView(field, YES)) {
        LGRemoveFolderGlass(field);
        return;
    }
    [LGGlassViews addObject:field];
    if (LGCurrentGlassLevel <= 0.0) {
        LGRemoveFolderGlass(field);
        return;
    }

    BOOL editing = field.isFirstResponder ||
        ([field respondsToSelector:@selector(showingEditUI)] && field.showingEditUI);
    if (editing) {
        LGApplyFolderGlass(field, field, CGRectGetHeight(field.bounds) / 2.0, LGFolderSurfaceRename);
    }

    CALayer *nativeBackground = LGFolderRenameBackground(field);
    LGFolderGlass *glass = objc_getAssociatedObject(field, &FolderGlassKey);
    if (!glass && !nativeBackground) {
        return;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!glass) {
        glass = LGCreateFolderGlass(field, LGFolderSurfaceRename);
    }
    CFTimeInterval duration = UIAccessibilityIsReduceMotionEnabled() ? 0.0 : 0.16;
    LGAnimateLayerOpacity(glass.surface, editing ? 1.0 : 0.0, duration);
    if (nativeBackground && glass.tintLayer != nativeBackground) {
        NSLog(@"[LiquidGlass16] Folder rename background: %@", NSStringFromClass([nativeBackground.delegate class]));
    }
    LGSetFolderTintOpacity(glass, nativeBackground, 0.0);
    [CATransaction commit];
}

static void LGRestoreFloatyFolderTitle(UITextField *title) {
    LGFolderTitleLayout *layout = objc_getAssociatedObject(title, &FolderTitleLayoutKey);
    if (!layout) {
        return;
    }
    objc_setAssociatedObject(title, &FolderTitleLayoutKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([title.font isEqual:layout.font]) {
        title.font = layout.nativeFont;
    }
    if (title.textAlignment == layout.alignment) {
        title.textAlignment = layout.nativeAlignment;
    }
    if (CGRectEqualToRect(title.bounds, layout.bounds)) {
        title.bounds = layout.nativeBounds;
    }
    if (CGPointEqualToPoint(title.center, layout.center)) {
        title.center = layout.nativeCenter;
    }
}

static BOOL LGIsExpandedFolderFrame(CGRect frame, CGRect bounds) {
    return CGRectGetWidth(frame) >= 140.0 && CGRectGetHeight(frame) >= 140.0 &&
        CGRectGetWidth(frame) <= 0.94 * CGRectGetWidth(bounds) && CGRectIntersectsRect(frame, bounds);
}

static CGRect LGExpandedFolderFrame(SBFloatyFolderView *folder, UIView *titleContainer) {
    // SpringBoard temporarily moves the scaling view outside the folder during its zoom.
    if ([folder respondsToSelector:@selector(_frameForScalingView)]) {
        CGRect frame = [folder _frameForScalingView];
        if (LGIsExpandedFolderFrame(frame, folder.bounds)) {
            return [folder convertRect:frame toView:titleContainer];
        }
    }

    UIView *clip = LGViewFromIvar(folder, "_scrollClipView");
    UIView *candidates[] = {LGViewFromIvar(clip, "_backgroundView"),
                           LGViewFromIvar(folder, "_scalingView"), clip};
    for (UIView *candidate : candidates) {
        if (![candidate isDescendantOfView:folder]) {
            continue;
        }
        CGRect frame = [candidate convertRect:candidate.bounds toView:folder];
        if (LGIsExpandedFolderFrame(frame, folder.bounds)) {
            return [folder convertRect:frame toView:titleContainer];
        }
    }
    return CGRectNull;
}

static void LGLayoutFloatyFolderTitle(SBFloatyFolderView *folder) {
    UITextField *title = (UITextField *)LGViewFromIvar(folder, "_titleTextField");
    if (![title isKindOfClass:UITextField.class] || ![title isDescendantOfView:folder]) {
        return;
    }
    if (LGCurrentGlassLevel <= 0.0 || !folder.window || !LGIsHomeFolderView(title, YES)) {
        LGRestoreFloatyFolderTitle(title);
        return;
    }

    CGRect panelFrame = LGExpandedFolderFrame(folder, title.superview);
    LGFolderTitleLayout *layout = objc_getAssociatedObject(title, &FolderTitleLayoutKey);
    if (CGRectIsNull(panelFrame) && !layout) {
        return;
    }
    UIFont *font = [UIFont systemFontOfSize:28.0 weight:UIFontWeightBold];
    NSTextAlignment alignment = title.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft
        ? NSTextAlignmentRight : NSTextAlignmentLeft;
    if (!layout) {
        layout = [LGFolderTitleLayout new];
        objc_setAssociatedObject(title, &FolderTitleLayoutKey, layout, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!layout.font || ![title.font isEqual:layout.font]) {
        layout.nativeFont = title.font;
    }
    if (title.textAlignment != layout.alignment) {
        layout.nativeAlignment = title.textAlignment;
    }
    if (!CGRectEqualToRect(title.bounds, layout.bounds)) {
        layout.nativeBounds = title.bounds;
    }
    if (!CGPointEqualToPoint(title.center, layout.center)) {
        layout.nativeCenter = title.center;
    }

    if (!CGRectIsNull(panelFrame)) {
        layout.bounds = (CGRect){title.bounds.origin, CGSizeMake(CGRectGetWidth(panelFrame) + 12.0, 54.0)};
        layout.center = CGPointMake(CGRectGetMidX(panelFrame), CGRectGetMinY(panelFrame) - 46.0);
    }
    layout.font = font;
    layout.alignment = alignment;
    if (![title.font isEqual:font]) {
        title.font = font;
    }
    if (title.textAlignment != alignment) {
        title.textAlignment = alignment;
    }
    if (!CGRectEqualToRect(title.bounds, layout.bounds)) {
        title.bounds = layout.bounds;
    }
    if (!CGPointEqualToPoint(title.center, layout.center)) {
        title.center = layout.center;
    }
}

static CGRect LGInsetFloatyFolderTitle(UITextField *title, CGRect bounds, CGRect textRect) {
    if (LGCurrentGlassLevel <= 0.0 || !objc_getAssociatedObject(title, &FolderTitleLayoutKey)) {
        return textRect;
    }
    if (title.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        CGFloat right = MIN(CGRectGetMaxX(textRect), CGRectGetMaxX(bounds) - 24.0);
        textRect.size.width = MAX(0.0, right - CGRectGetMinX(textRect));
    } else {
        CGFloat right = CGRectGetMaxX(textRect);
        textRect.origin.x = MAX(CGRectGetMinX(textRect), CGRectGetMinX(bounds) + 24.0);
        textRect.size.width = MAX(0.0, right - textRect.origin.x);
    }
    return textRect;
}

%hook SBFloatyFolderView

- (void)layoutSubviews {
    %orig;
    if (self.window) {
        [LGGlassViews addObject:self];
    }
    LGLayoutFloatyFolderTitle(self);
}

%end

%hook SBFolderIconImageView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_backgroundView");
    if (![background isDescendantOfView:self] || !LGIsHomeFolderView(self, NO)) {
        LGRemoveFolderGlass(background);
        return;
    }

    CGFloat radius = background.layer.cornerRadius;
    if (radius <= 0.0) {
        radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * 0.23;
    }
    LGApplyFolderGlass(self, background, radius, LGFolderSurfacePreview);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        LGRemoveFolderGlass(LGViewFromIvar(self, "_backgroundView"));
    }
}

%end

%hook SBFolderBackgroundView

- (void)layoutSubviews {
    %orig;
    if (!LGIsHomeFolderView(self, YES)) {
        return;
    }

    CGFloat radius = [self respondsToSelector:@selector(continuousCornerRadius)] ? self.continuousCornerRadius : 0.0;
    if (radius <= 0.0) {
        radius = MIN(CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds)) * 0.13;
    }
    LGApplyFolderGlass(self, self, radius, LGFolderSurfacePanel);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        LGRemoveFolderGlass(self);
    }
}

%end

%hook SBFolderTitleTextField

- (CGRect)textRectForBounds:(CGRect)bounds {
    CGRect textRect = %orig;
    return LGInsetFloatyFolderTitle(self, bounds, textRect);
}

- (CGRect)editingRectForBounds:(CGRect)bounds {
    CGRect textRect = %orig;
    return LGInsetFloatyFolderTitle(self, bounds, textRect);
}

- (void)layoutSubviews {
    LGLayoutFloatyFolderTitle(LGFloatyFolderContainingView(self));
    %orig;
    LGApplyFolderTitleGlass(self);
}

- (BOOL)becomeFirstResponder {
    BOOL result = %orig;
    [self setNeedsLayout];
    return result;
}

- (BOOL)resignFirstResponder {
    BOOL result = %orig;
    [self setNeedsLayout];
    return result;
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        LGLayoutFloatyFolderTitle(LGFloatyFolderContainingView(self));
    } else {
        LGRestoreFloatyFolderTitle(self);
        LGRemoveFolderGlass(self);
    }
}

%end

%group FolderTitleEditing

%hook SBFolderTitleTextField

- (void)setShowsEditUI:(BOOL)shows animated:(BOOL)animated {
    %orig;
    LGLayoutFloatyFolderTitle(LGFloatyFolderContainingView(self));
    [self setNeedsLayout];
}

%end

%end

%group FolderTitleTransition

%hook SBFloatyFolderView

- (UIView *)borrowScalingView {
    LGLayoutFloatyFolderTitle(self);
    return %orig;
}

- (void)returnScalingView {
    %orig;
    LGLayoutFloatyFolderTitle(self);
}

%end

%end

@interface SBHSearchPillView : UIView @end
@interface SBHSearchTextField : UIView @end
@interface SBHLibraryCategoryPodBackgroundView : UIView @end
@interface SPUITextField : UIView @end
@interface CSQuickActionsButton : UIView @end
@interface NCNotificationShortLookView : UIView @end
@interface NCExpandedPlatterView : UIView @end
@interface CCUIContentModuleBackgroundView : UIView @end
@interface CCUIContinuousSliderView : UIView @end
@interface SBElasticSliderMaterialWrapperView : UIView @end
@interface SBHAddWidgetButton : UIView @end
@interface SBHEditingDoneButton : UIView @end
@interface SBHWidgetWrapperBackgroundView : UIView @end
@interface CCUIRoundButton : UIView @end
@interface PLPlatterActionButton : UIView @end
@interface CSMediaControlsView : UIView @end
@interface SBRingerPillView : UIView @end
@interface SBUIPasscodePillButton : UIView @end
@interface _UIContextMenuListView : UIView @end
@interface _UIEditMenuListView : UIView @end
@interface _UIAlertControllerInterfaceActionGroupView : UIView @end

@interface LGPressGlassView : UIView
@property (nonatomic) CGFloat glassLevel;
- (void)updatePressAtPoint:(CGPoint)point;
- (void)endPress;
@end

@implementation LGPressGlassView {
    UIView *_body;
    UIVisualEffectView *_material;
    LGGlassEdge *_edge;
    CALayer *_touchRim;
    CAGradientLayer *_touchGlow;
    UIViewPropertyAnimator *_pressAnimator;
    CGPoint _pressPoint;
    BOOL _pressed;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) {
        return nil;
    }

    self.userInteractionEnabled = NO;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _body = [UIView new];
    _body.layer.shadowColor = [UIColor colorWithRed:0.68 green:0.82 blue:1.0 alpha:1.0].CGColor;
    _body.layer.shadowRadius = 8.0;
    _body.layer.shadowOffset = CGSizeMake(0.0, 1.5);
    [self addSubview:_body];

    _material = [[UIVisualEffectView alloc] initWithEffect:
        [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
    _material.clipsToBounds = YES;
    _material.layer.cornerCurve = kCACornerCurveContinuous;
    [_body addSubview:_material];

    _edge = [LGGlassEdge layer];
    [_material.contentView.layer addSublayer:_edge];

    _touchRim = [CALayer layer];
    _touchRim.opacity = 0.0;
    _touchRim.mask = [CALayer layer];
    _touchRim.mask.borderColor = UIColor.whiteColor.CGColor;
    _touchRim.mask.cornerCurve = kCACornerCurveContinuous;
    [_material.contentView.layer addSublayer:_touchRim];

    _touchGlow = [CAGradientLayer layer];
    _touchGlow.type = kCAGradientLayerRadial;
    _touchGlow.startPoint = CGPointMake(0.5, 0.5);
    _touchGlow.endPoint = CGPointMake(1.0, 1.0);
    _touchGlow.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.76].CGColor,
        (__bridge id)[UIColor colorWithRed:0.74 green:0.88 blue:1.0 alpha:0.33].CGColor,
        (__bridge id)UIColor.clearColor.CGColor,
    ];
    _touchGlow.locations = @[@0.0, @0.34, @1.0];
    [_touchRim addSublayer:_touchGlow];
    return self;
}

- (void)setGlassLevel:(CGFloat)glassLevel {
    if (_glassLevel != glassLevel) {
        _glassLevel = glassLevel;
        [self setNeedsLayout];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _body.bounds = (CGRect){CGPointZero, self.bounds.size};
    _body.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    _material.frame = _body.bounds;
    CGRect bounds = _material.contentView.bounds;
    CGFloat shortSide = MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    CGFloat radius = shortSide * 0.5;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _body.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:_body.bounds
                                                       cornerRadius:radius].CGPath;
    _body.layer.shadowOpacity = 0.20 * _glassLevel;
    _material.layer.cornerRadius = radius;
    _material.contentView.backgroundColor = [UIColor colorWithWhite:0.21
        alpha:0.55 * (1.0 - _glassLevel)];
    [_edge updateForBounds:bounds radius:radius cornerCurve:kCACornerCurveContinuous level:_glassLevel];
    [_edge setMaterialTint:LGGlassTintColor(self, _glassLevel)];
    _edge.highlight.mask.borderWidth = MIN(1.5, shortSide * 0.10);
    _touchRim.frame = bounds;
    _touchRim.mask.frame = _touchRim.bounds;
    _touchRim.mask.cornerRadius = radius;
    _touchRim.mask.borderWidth = _edge.highlight.mask.borderWidth;
    CGFloat glowSize = shortSide * 1.35;
    _touchGlow.bounds = CGRectMake(0, 0, glowSize, glowSize);
    [self positionTouchGlowAnimated:NO];
    LGAnimateLayerOpacity(_touchRim, _pressed ? 0.65 * _glassLevel : 0.0, 0.0);
    [CATransaction commit];
}

- (void)positionTouchGlowAnimated:(BOOL)animated {
    CGPoint position = CGPointMake(_pressPoint.x * CGRectGetWidth(_touchRim.bounds),
                                  _pressPoint.y * CGRectGetHeight(_touchRim.bounds));
    if (CGPointEqualToPoint(_touchGlow.position, position)) {
        return;
    }

    CALayer *visible = _touchGlow.presentationLayer;
    CGPoint previous = visible ? visible.position : _touchGlow.position;
    _touchGlow.position = position;
    [_touchGlow removeAnimationForKey:@"LGTouchGlowPosition"];
    if (animated && !CGPointEqualToPoint(previous, position)) {
        CABasicAnimation *follow = [CABasicAnimation animationWithKeyPath:@"position"];
        follow.fromValue = [NSValue valueWithCGPoint:previous];
        follow.toValue = [NSValue valueWithCGPoint:position];
        follow.duration = 0.08;
        follow.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [_touchGlow addAnimation:follow forKey:@"LGTouchGlowPosition"];
    }
}

- (void)animateBodyTo:(CGAffineTransform)transform duration:(NSTimeInterval)duration damping:(CGFloat)damping {
    if (CGAffineTransformEqualToTransform(_body.transform, transform)) {
        return;
    }
    if (_pressAnimator.state == UIViewAnimatingStateActive) {
        CALayer *visible = _body.layer.presentationLayer;
        CGAffineTransform transform = visible ? visible.affineTransform : _body.transform;
        [_pressAnimator stopAnimation:YES];
        _body.transform = transform;
    }

    if (UIAccessibilityIsReduceMotionEnabled() || !self.window) {
        _body.transform = CGAffineTransformIdentity;
        return;
    }
    UISpringTimingParameters *spring = [[UISpringTimingParameters alloc] initWithDampingRatio:damping];
    _pressAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:duration timingParameters:spring];
    UIView *body = _body;
    [_pressAnimator addAnimations:^{ body.transform = transform; }];
    [_pressAnimator startAnimation];
}

- (void)updatePressAtPoint:(CGPoint)point {
    CGRect bounds = self.bounds;
    // A small margin keeps the highlight steady when a finger grazes the edge.
    CGRect pressBounds = _pressed ? CGRectInset(bounds, -3.0, -3.0) : bounds;
    if (CGRectIsEmpty(bounds) || !CGRectContainsPoint(pressBounds, point)) {
        [self endPress];
        return;
    }

    CGFloat x = (point.x - CGRectGetMinX(bounds)) / CGRectGetWidth(bounds);
    CGFloat y = (point.y - CGRectGetMinY(bounds)) / CGRectGetHeight(bounds);
    BOOL started = !_pressed;
    _pressed = YES;
    _pressPoint = CGPointMake(MIN(1.0, MAX(0.0, x)), MIN(1.0, MAX(0.0, y)));

    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    BOOL glowIsFading = [_touchRim animationForKey:@"LGOpacity"] != nil;
    [self positionTouchGlowAnimated:!reduceMotion && (!started || glowIsFading)];
    if (started) {
        LGAnimateLayerOpacity(_touchRim, 0.65 * _glassLevel, reduceMotion ? 0.0 : 0.12);
    }
    [CATransaction commit];

    if (started) {
        [self animateBodyTo:CGAffineTransformMakeScale(0.965, 0.965) duration:0.22 damping:0.9];
    }
}

- (void)endPress {
    if (!_pressed) {
        return;
    }
    _pressed = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CFTimeInterval duration = self.window && !UIAccessibilityIsReduceMotionEnabled() ? 0.20 : 0.0;
    LGAnimateLayerOpacity(_touchRim, 0.0, duration);
    [CATransaction commit];
    [self animateBodyTo:CGAffineTransformIdentity duration:0.3 damping:0.9];
}

@end

// Observe the existing search gesture without recognizing a competing gesture.
@interface LGSearchPressObserver : UIGestureRecognizer
@property (nonatomic, weak) LGPressGlassView *glass;
@end

@implementation LGSearchPressObserver {
    __weak UITouch *_touch;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    if (_touch) {
        return;
    }
    LGPressGlassView *glass = self.glass;
    UITouch *touch = touches.anyObject;
    if (!glass.window || !CGRectContainsPoint(glass.bounds, [touch locationInView:glass])) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    _touch = touch;
    [glass updatePressAtPoint:[touch locationInView:glass]];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];
    UITouch *touch = _touch;
    LGPressGlassView *glass = self.glass;
    if (touch && [touches containsObject:touch]) {
        [glass updatePressAtPoint:[touch locationInView:glass]];
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self finishTouchInSet:touches];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    [self finishTouchInSet:touches];
}

- (void)finishTouchInSet:(NSSet<UITouch *> *)touches {
    UITouch *touch = _touch;
    if (touch && ![touches containsObject:touch]) {
        return;
    }
    [self.glass endPress];
    self.state = UIGestureRecognizerStateFailed;
}

- (void)reset {
    [self.glass endPress];
    _touch = nil;
    [super reset];
}

@end

@interface LGMaterialWallpaperRequest : NSObject
@property (nonatomic, weak) UIView *background;
@property (nonatomic, weak) UIWindow *window;
@property (nonatomic) CGRect rect;
@property (nonatomic) CGFloat radius;
@property (nonatomic) CGFloat level;
@property (nonatomic) CGFloat tint;
@property (nonatomic) BOOL rendered;
@property (nonatomic) CFTimeInterval failedAt;
@end

@implementation LGMaterialWallpaperRequest
@end

static char LGMaterialWallpaperKey;

static CGRect LGVisibleMaterialRect(UIView *view) {
    UIWindow *window = view.window;
    if (!window) {
        return CGRectNull;
    }
    for (UIView *ancestor = view; ancestor; ancestor = ancestor.superview) {
        if (ancestor.hidden || ancestor.alpha < 0.01) {
            return CGRectNull;
        }
    }
    CGRect rect = CGRectIntegral([view convertRect:view.bounds toView:window]);
    return CGRectContainsRect(window.bounds, rect) && !CGRectIsEmpty(rect) ? rect : CGRectNull;
}

static void LGUpdateMaterialWallpaper(UIView *owner, UIView *background, CGFloat radius,
                                      BOOL homeWallpaper, CGFloat level, CGFloat centerOpacity = 0.10) {
    CGRect rect = LGVisibleMaterialRect(background);
    if (level <= 0.0 || CGRectIsNull(rect)) {
        objc_setAssociatedObject(owner, &LGMaterialWallpaperKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        LGSetMaterialRefraction(owner, NULL);
        return;
    }

    LGMaterialWallpaperRequest *previous = objc_getAssociatedObject(owner, &LGMaterialWallpaperKey);
    BOOL sameGeometry = previous.background == background && previous.window == background.window &&
        CGRectEqualToRect(previous.rect, rect) && previous.radius == radius;
    if (sameGeometry && previous.level == level && previous.tint == LGGlassTintAmount &&
        (previous.rendered || previous.failedAt == 0.0 || CACurrentMediaTime() - previous.failedAt < 1.0)) {
        return;
    }
    if (!sameGeometry) {
        LGSetMaterialRefraction(owner, NULL);
    }

    LGMaterialWallpaperRequest *request = [LGMaterialWallpaperRequest new];
    request.background = background;
    request.window = background.window;
    request.rect = rect;
    request.radius = radius;
    request.level = level;
    request.tint = LGGlassTintAmount;
    objc_setAssociatedObject(owner, &LGMaterialWallpaperKey, request, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakOwner = owner;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(), ^{
        UIView *targetOwner = weakOwner;
        UIView *target = request.background;
        if (!targetOwner || objc_getAssociatedObject(targetOwner, &LGMaterialWallpaperKey) != request ||
            LGCurrentGlassLevel != request.level || LGGlassTintAmount != request.tint) {
            return;
        }
        if (!target || target.window != request.window || !CGRectEqualToRect(LGVisibleMaterialRect(target), request.rect)) {
            objc_setAssociatedObject(targetOwner, &LGMaterialWallpaperKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [targetOwner setNeedsLayout];
            return;
        }

        CGFloat scale = homeWallpaper ? LGHomeWallpaperScale(target) : 1.0;
        NSString *surfaceName = NSStringFromClass(targetOwner.class);
        UIImage *image = LGRenderWallpaper(target, surfaceName, scale,
            ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
                CGFloat shortSide = MIN(CGRectGetWidth(crop), CGRectGetHeight(crop));
                CGFloat sigma = MIN(3.5, 0.066 * shortSide) * (0.75 + 0.72 * request.tint);
                return LGCreateDiffusedRefraction(source, crop, request.radius * cropScale,
                                                   request.level, sigma, centerOpacity);
            }, YES, homeWallpaper);
        if (objc_getAssociatedObject(targetOwner, &LGMaterialWallpaperKey) != request) {
            return;
        }
        LGSetMaterialRefraction(targetOwner, image.CGImage);
        request.rendered = image.CGImage != NULL;
        if (!request.rendered) {
            request.failedAt = CACurrentMediaTime();
        }
    });
}

static void LGStyleSpringBoardMaterial(UIView *owner, UIView *background, CGFloat fallbackRadius) {
    if (owner.window) {
        [LGGlassViews addObject:owner];
    }
    CGFloat radius = background.layer.cornerRadius;
    LGApplyMaterial(owner, background, radius > 0.0 ? radius : fallbackRadius, LGCurrentGlassLevel);
}

static void LGStyleWallpaperMaterial(UIView *owner, UIView *background, CGFloat fallbackRadius, BOOL homeWallpaper) {
    LGStyleSpringBoardMaterial(owner, background, fallbackRadius);
    CALayer *surface = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    LGUpdateMaterialWallpaper(owner, surface ? background : nil, surface.cornerRadius, homeWallpaper, LGCurrentGlassLevel);
}

static BOOL LGMaterialIsOnCoverSheet(UIView *view) {
    Class coverSheet = NSClassFromString(@"CSCoverSheetView");
    for (UIView *ancestor = view.superview; ancestor; ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:coverSheet]) {
            return YES;
        }
    }
    return NO;
}

static void LGStyleSystemChrome(UIView *owner, UIView *background, CGFloat fallbackRadius, BOOL aboveNativeFill = NO) {
    if (owner.window) {
        [LGGlassViews addObject:owner];
    }
    if (LGCurrentGlassLevel <= 0.0 || UIAccessibilityIsReduceTransparencyEnabled()) {
        LGRemoveMaterial(owner);
        return;
    }

    BOOL hasBackground = background && !background.hidden && background.alpha >= 0.01 &&
        !CGRectIsEmpty(background.bounds) && (background == owner || [background isDescendantOfView:owner]);
    UIView *surface = hasBackground ? background : owner;
    CGFloat radius = surface.layer.cornerRadius;
    if (radius <= 0.0) {
        radius = fallbackRadius > 0.0 ? fallbackRadius : MIN(CGRectGetWidth(surface.bounds), CGRectGetHeight(surface.bounds)) * 0.5;
    }
    // When the system exposes no separate material, keep the native fill and add only an edge.
    LGApplyMaterial(owner, surface, radius, LGCurrentGlassLevel, !hasBackground, aboveNativeFill);
}

static char LGSearchPressObserverKey;

static void LGRemoveSearchPressGlass(UIView *pill) {
    LGSearchPressObserver *observer = objc_getAssociatedObject(pill, &LGSearchPressObserverKey);
    if (!observer) {
        return;
    }
    [observer.glass removeFromSuperview];
    [pill removeGestureRecognizer:observer];
    objc_setAssociatedObject(pill, &LGSearchPressObserverKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL LGUpdateSearchPressGlass(UIView *pill, UIView *background) {
    if (LGCurrentGlassLevel <= 0.0 || UIAccessibilityIsReduceTransparencyEnabled() || !pill.window ||
        background == pill || ![background isDescendantOfView:pill] || background.hidden ||
        CGRectIsEmpty(background.bounds)) {
        LGRemoveSearchPressGlass(pill);
        return NO;
    }

    UIView *host = [background isKindOfClass:UIVisualEffectView.class]
        ? ((UIVisualEffectView *)background).contentView : background;
    LGSearchPressObserver *observer = objc_getAssociatedObject(pill, &LGSearchPressObserverKey);
    LGPressGlassView *glass = observer.glass;
    if (!glass || glass.superview != host) {
        LGRemoveSearchPressGlass(pill);
        LGRemoveMaterial(pill);
        LGUpdateMaterialWallpaper(pill, nil, 0.0, YES, 0.0);
        glass = [[LGPressGlassView alloc] initWithFrame:host.bounds];
        [host insertSubview:glass atIndex:0];
        observer = [[LGSearchPressObserver alloc] initWithTarget:nil action:NULL];
        observer.glass = glass;
        observer.cancelsTouchesInView = NO;
        observer.delaysTouchesBegan = NO;
        observer.delaysTouchesEnded = NO;
        [pill addGestureRecognizer:observer];
        objc_setAssociatedObject(pill, &LGSearchPressObserverKey, observer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    glass.frame = host.bounds;
    glass.glassLevel = LGCurrentGlassLevel;
    [glass setNeedsLayout];
    return YES;
}

%hook SBHSearchPillView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_backgroundView");
    if (self.window) {
        [LGGlassViews addObject:self];
    }
    if (!LGUpdateSearchPressGlass(self, background)) {
        LGStyleWallpaperMaterial(self, background, CGRectGetHeight(background.bounds) * 0.5, YES);
    }
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        LGRemoveSearchPressGlass(self);
        LGRemoveMaterial(self);
        LGUpdateMaterialWallpaper(self, nil, 0.0, YES, 0.0);
    }
}

%end

%hook SBHSearchTextField

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_backgroundView");
    LGStyleWallpaperMaterial(self, background, CGRectGetHeight(background.bounds) * 0.5, YES);
}

%end

%hook SBHLibraryCategoryPodBackgroundView

- (void)layoutSubviews {
    %orig;
    LGStyleSpringBoardMaterial(self, self, 20.0);
    CALayer *surface = objc_getAssociatedObject(self, &LGMaterialLayerKey);
    // This view owns only the category background. Its native tint would otherwise cover the glass.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    surface.zPosition = LGCurrentGlassLevel > 0.0 ? 1.0 : 0.0;
    [CATransaction commit];
    LGUpdateMaterialWallpaper(self, surface ? self : nil, surface.cornerRadius, YES, LGCurrentGlassLevel, 0.68);
}

%end

%hook SPUITextField

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_materialView") ?: LGViewFromIvar(self, "_blurView");
    LGStyleWallpaperMaterial(self, background, CGRectGetHeight(background.bounds) * 0.5, YES);
}

%end

%hook CSQuickActionsButton

- (void)layoutSubviews {
    %orig;
    UIView *background = LGMaterialBackground(self, self.bounds.size, 2);
    LGStyleWallpaperMaterial(self, background, CGRectGetHeight(background.bounds) * 0.5, NO);
}

%end

%hook NCNotificationShortLookView

- (void)layoutSubviews {
    %orig;
    UIView *platter = LGViewFromIvar(self, "_platterView");
    UIView *background = LGViewFromIvar(platter, "_backgroundView");
    CGFloat radius = platter.layer.cornerRadius ?: 24.0;
    if (LGMaterialIsOnCoverSheet(self)) {
        LGStyleWallpaperMaterial(self, background, radius, NO);
    } else {
        LGStyleSpringBoardMaterial(self, background, radius);
        LGUpdateMaterialWallpaper(self, nil, 0.0, NO, 0.0);
    }
}

%end

%hook CCUIContentModuleBackgroundView

- (void)layoutSubviews {
    %orig;
    // This class owns the background only. Keep tint and rim above its material sublayers.
    LGStyleSystemChrome(self, self, 22.0, YES);
}

%end

%hook NCExpandedPlatterView

- (void)layoutSubviews {
    %orig;
    LGStyleSpringBoardMaterial(self, LGMaterialBackground(self, self.bounds.size, 2), 24.0);
}

%end

%hook CCUIContinuousSliderView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_backgroundView");
    CGFloat radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * 0.5;
    LGStyleSpringBoardMaterial(self, background, radius);
}

%end

%hook SBElasticSliderMaterialWrapperView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_baseMaterialView");
    CGFloat radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * 0.5;
    LGStyleSpringBoardMaterial(self, background, radius);
}

%end

%hook SBHAddWidgetButton

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGViewFromIvar(self, "_backgroundView"), 0.0);
}

%end

%hook SBHEditingDoneButton

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGMaterialBackground(self, self.bounds.size, 2), 0.0);
}

%end

%hook SBHWidgetWrapperBackgroundView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_underlyingBackgroundView");
    // Widgets supply their own content; decorate only SpringBoard's background wrapper.
    LGStyleSystemChrome(self, LGMaterialBackground(background, self.bounds.size, 1), 22.0);
}

%end

%hook CCUIRoundButton

- (void)layoutSubviews {
    %orig;
    // The button swaps backgrounds with its state. A shared rim follows the button through the swap.
    LGStyleSystemChrome(self, nil, 0.0);
}

%end

%hook PLPlatterActionButton

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGViewFromIvar(self, "_backgroundView"), 14.0);
}

%end

%hook CSMediaControlsView

- (void)layoutSubviews {
    %orig;
    CGSize size = self.bounds.size;
    BOOL isCard = self.subviews.count > 0 && size.width >= 160.0 && size.height >= 44.0 &&
        size.height <= CGRectGetHeight(self.window.bounds) * 0.5 && LGMaterialIsOnCoverSheet(self);
    if (isCard) {
        // The player is remote. Draw the rim on its host without entering the remote view hierarchy.
        LGStyleSystemChrome(self, nil, 24.0);
    } else {
        LGRemoveMaterial(self);
    }
}

%end

%hook SBRingerPillView

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGViewFromIvar(self, "_materialView"), 0.0);
}

%end

%hook SBUIPasscodePillButton

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGViewFromIvar(self, "_backdropView"), 0.0);
}

%end

%hook _UIContextMenuListView

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGMaterialBackground(self, self.bounds.size, 2), 15.0);
}

%end

%hook _UIEditMenuListView

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGMaterialBackground(self, self.bounds.size, 2), 15.0);
}

%end

%hook _UIAlertControllerInterfaceActionGroupView

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGMaterialBackground(self, self.bounds.size, 2), 14.0);
}

%end

static void LGReadLiveRendererStatus(int token) {
    uint64_t version = 0;
    BOOL ready = notify_get_state(token, &version) == NOTIFY_STATUS_OK && version == LGRendererProtocolVersion;
    if (LGLiveRendererReady != ready) {
        LGLiveRendererReady = ready;
        NSLog(@"[LiquidGlass16] Live renderer ready: %d", ready);
        [LGGlassViews.allObjects makeObjectsPerformSelector:@selector(setNeedsLayout)];
    }
}

%ctor {
    @autoreleasepool {
        CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
        LGCurrentGlassLevel = LGReadGlassPreference(CFSTR("GlassLevel"));
        LGGlassTintAmount = LGReadGlassPreference(CFSTR("GlassTint"));
        LGGlassViews = [NSHashTable weakObjectsHashTable];
        int rendererToken;
        if (notify_register_dispatch(LGRendererStatusNotification, &rendererToken, dispatch_get_main_queue(), ^(int changedToken) {
            LGReadLiveRendererStatus(changedToken);
        }) == NOTIFY_STATUS_OK) {
            LGReadLiveRendererStatus(rendererToken);
        }
        int token;
        uint32_t status = notify_register_dispatch(LGGlassPreferencesChanged, &token, dispatch_get_main_queue(), ^(int changedToken) {
            CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
            CGFloat level = LGReadGlassPreference(CFSTR("GlassLevel"));
            CGFloat tint = LGReadGlassPreference(CFSTR("GlassTint"));
            if (level == LGCurrentGlassLevel && tint == LGGlassTintAmount) {
                return;
            }

            LGCurrentGlassLevel = level;
            LGGlassTintAmount = tint;
            NSLog(@"[LiquidGlass16] Glass level: %.0f tint: %.0f", level * 100.0, tint * 100.0);
            [LGGlassViews.allObjects makeObjectsPerformSelector:@selector(setNeedsLayout)];
        });
        [NSNotificationCenter.defaultCenter addObserverForName:UIAccessibilityReduceTransparencyStatusDidChangeNotification
                                                       object:nil queue:NSOperationQueue.mainQueue
                                                   usingBlock:^(__unused NSNotification *note) {
            [LGGlassViews.allObjects makeObjectsPerformSelector:@selector(setNeedsLayout)];
        }];
        %init;
        Class displayClass = NSClassFromString(@"CSProminentDisplayView");
        if (displayClass && class_getInstanceMethod(displayClass, @selector(setDisplayDate:))) {
            %init(ClockDisplayDate);
        }
        Class folderTitleClass = NSClassFromString(@"SBFolderTitleTextField");
        if (class_getInstanceMethod(folderTitleClass, @selector(setShowsEditUI:animated:))) {
            %init(FolderTitleEditing);
        }
        Class folderClass = NSClassFromString(@"SBFloatyFolderView");
        if (class_getInstanceMethod(folderClass, @selector(borrowScalingView)) &&
            class_getInstanceMethod(folderClass, @selector(returnScalingView))) {
            %init(FolderTitleTransition);
        }
        Class dockClass = NSClassFromString(@"SBDockView");
        [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeKeyNotification
                                                       object:nil queue:NSOperationQueue.mainQueue
                                                   usingBlock:^(NSNotification *notification) {
            for (UIView *view in LGGlassViews.allObjects) {
                if ([view isKindOfClass:dockClass] && view.window == notification.object) {
                    [view setNeedsLayout];
                }
            }
        }];
        NSLog(@"[LiquidGlass16] Loaded build %@ level=%.0f notify=%u",
              LGBuildStamp, LGCurrentGlassLevel * 100.0, status);
    }
}
