#import <os/log.h>
#import "LGGlassView.h"
#import <CoreMotion/CoreMotion.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreImage/CoreImage.h>
#import <notify.h>
#import <objc/runtime.h>
#import "DockRefraction.h"
#import "ClockRefraction.h"
#import "GlassPreferences.h"
static CGFloat LGMaterialLevelForView(UIView *view);
static CGFloat LGMaterialTintForView(UIView *view);
#import "GlassMaterial.h"
#import "LiveRenderer/Backdrop.h"

static CGFloat LGCurrentGlassLevel = 1.0;
static LGSectionMaterialSettings LGSectionMaterialCache[LGMaterialSectionCount];
static BOOL LGRefreshSectionMaterialCache(void) {
    BOOL changed = NO;
    for (unsigned i = 0; i < LGMaterialSectionCount; ++i) {
        LGSectionMaterialSettings next = LGReadSectionMaterial((LGMaterialSection)i);
        LGSectionMaterialSettings old = LGSectionMaterialCache[i];
        changed |= next.custom != old.custom || next.level != old.level || next.tint != old.tint;
        LGSectionMaterialCache[i] = next;
    }
    return changed;
}
static LGMaterialSection LGMaterialSectionForView(UIView *view) {
    for (UIView *node = view; node; node = node.superview) {
        NSString *name = NSStringFromClass(node.class);
        if ([name hasPrefix:@"CCUI"] || [name containsString:@"ControlCenter"]) return LGMaterialSectionControlCenter;
        if ([name hasPrefix:@"NCNotification"] || [name hasPrefix:@"NCExpandedPlatter"]) return LGMaterialSectionNotifications;
        if ([name containsString:@"Folder"]) return LGMaterialSectionFolders;
        if ([name hasPrefix:@"SBDock"]) return LGMaterialSectionDock;
        if ([name hasPrefix:@"SBHSearch"] || [name hasPrefix:@"SBSearch"]) return LGMaterialSectionSearch;
    }
    return LGMaterialSectionGlobal;
}
static CGFloat LGMaterialLevelForSection(LGMaterialSection section) {
    return LGSectionMaterialCache[section].custom ? LGSectionMaterialCache[section].level : LGCurrentGlassLevel;
}
static CGFloat LGMaterialTintForSection(LGMaterialSection section) {
    return LGSectionMaterialCache[section].custom ? LGSectionMaterialCache[section].tint : LGGlassTintAmount;
}
static CGFloat LGMaterialLevelForView(UIView *view) {
    LGMaterialSection section = LGMaterialSectionForView(view);
    return LGSectionMaterialCache[section].custom ? LGSectionMaterialCache[section].level : LGCurrentGlassLevel;
}
static CGFloat LGMaterialTintForView(UIView *view) {
    LGMaterialSection section = LGMaterialSectionForView(view);
    return LGSectionMaterialCache[section].custom ? LGSectionMaterialCache[section].tint : LGGlassTintAmount;
}

static BOOL LGClockGlassEnabled = YES;
static BOOL LGLibraryCategoriesGlassEnabled = YES;
static BOOL LGLibrarySearchGlassEnabled = YES;
static BOOL LGQuickActionsGlassEnabled = YES;
static BOOL LGAlertsGlassEnabled = YES;
static NSHashTable<UIView *> *LGGlassViews;
static BOOL LGInstallControlCenterSliderHooks(void);
static BOOL LGInstallShadePresentationHooks(void);
static void LGTrackControlCenterShadeFromView(UIView *view);
static void LGTrackNotificationShadeFromView(UIView *view);
static BOOL LGInstallRequestedButtonHooks(void);
static void LGRefreshEditingButtonLayouts(UIView *view);

@interface SBDockView : UIView
@property (nonatomic, readonly) UIView *backgroundView;
@end

static char DockRimKey;
static char DockBaseGlassViewKey;
static char DockTouchObserverKey;
static char DockAdaptiveSampleKey;
static const NSTimeInterval LGDockTintRetryInterval = 2.0;
static const CGFloat LGDockTintNeutralSample = 0.50;
static const CGFloat LGDockFallbackCornerRatio = 0.32;
static const CGFloat LGDockWallpaperFeatherWidth = 4.0;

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
static char DockDiagnosticStateKey;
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
    UIWindow *targetWindow = [target isKindOfClass:UIWindow.class] ? (UIWindow *)target : target.window;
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
    CGRect targetRect = target == targetWindow ? target.bounds : [target convertRect:target.bounds toView:targetWindow];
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
    UIWindow *window = [target isKindOfClass:UIWindow.class] ? (UIWindow *)target : target.window;
    return CGSizeEqualToSize(window.bounds.size, CGSizeMake(375.0, 812.0)) ? 0.912 : 1.0;
}

static CIContext *LGWallpaperImageContext(void) {
    static CIContext *context;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        context = [CIContext contextWithOptions:@{kCIContextCacheIntermediates: @NO}];
    });
    return context;
}

static const CGFloat LGWallpaperCoreBlurSigma = 3.0;

static CGImageRef LGCreateBlurredWallpaperCore(CGImageRef source, CGRect crop, CGFloat cropScale) {
    CGRect bounds = CGRectMake(0, 0, CGImageGetWidth(source), CGImageGetHeight(source));
    if (!CGRectContainsRect(bounds, crop)) return NULL;

    CIImage *wallpaper = [CIImage imageWithCGImage:source];
    CIImage *softened = [wallpaper.imageByClampingToExtent
        imageByApplyingGaussianBlurWithSigma:LGWallpaperCoreBlurSigma * cropScale];
    CGRect ciCrop = CGRectMake(CGRectGetMinX(crop), CGRectGetHeight(bounds) - CGRectGetMaxY(crop),
                               CGRectGetWidth(crop), CGRectGetHeight(crop));
    CGImageRef image = [LGWallpaperImageContext() createCGImage:softened fromRect:ciCrop];
    return image ?: CGImageCreateWithImageInRect(source, crop);
}

static CGImageRef LGCreateDiffusedRefraction(CGImageRef source, CGRect crop, CGFloat radius,
                                             CGFloat level, CGFloat sigma, CGFloat centerOpacity) {
    CIContext *context = LGWallpaperImageContext();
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

    preview.opacity = 0.95 * level;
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
        preview.opacity = 0.95 * level;
        preview.contents = (__bridge id)image.CGImage;
        [background.layer insertSublayer:preview below:rim];
        NSLog(@"[LiquidGlass16] Dock glass installed");
    });
}

static void LGLogDockRenderState(UIView *dock, UIView *background, CGFloat level, NSString *path) {
    if (!dock.window) {
        return;
    }

    NSString *state = [NSString stringWithFormat:@"path=%@ level=%.2f tintAlpha=%.3f nativeView=%@ nativeAlpha=%.2f nativeOpacity=%.2f",
        path, level, LGGlassTintOpacity(level), NSStringFromClass(background.class), background.alpha, background.layer.opacity];
    if ([state isEqualToString:objc_getAssociatedObject(dock, &DockDiagnosticStateKey)]) {
        return;
    }
    objc_setAssociatedObject(dock, &DockDiagnosticStateKey, state, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSLog(@"[LiquidGlass16] Dock %@", state);
}

@interface LGDockAdaptiveSample : NSObject
@property (nonatomic, weak) UIWindow *window;
@property (nonatomic, weak) UIView *background;
@property (nonatomic) CGRect rect;
@property (nonatomic) CGSize backgroundSize;
@property (nonatomic, strong) NSNumber *luma;
@property (nonatomic, strong) UIImage *wallpaperCore;
@property (nonatomic) BOOL usesWallpaperCore;
@property (nonatomic) BOOL wallpaperCoreShown;
@property (nonatomic) CFTimeInterval retryAt;
@property (nonatomic) BOOL needsRefresh;
@end

@implementation LGDockAdaptiveSample
@end

static NSNumber *LGSampleDockBackdropLuma(UIView *background, UIImage **wallpaperCore) {
    BOOL includesWallpaperCore = wallpaperCore != nullptr;
    __block UIImage *softenedWallpaper = nil;
    UIImage *wallpaper = LGRenderWallpaper(background, @"Dock tint", LGHomeWallpaperScale(background),
        ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
            CGRect bounds = CGRectMake(0, 0, CGImageGetWidth(source), CGImageGetHeight(source));
            CGRect region = CGRectIntersection(bounds, crop);
            if (CGRectIsEmpty(region)) return NULL;
            CGImageRef cropImage = CGImageCreateWithImageInRect(source, region);
            if (cropImage && includesWallpaperCore) {
                CGImageRef softened = LGCreateBlurredWallpaperCore(source, crop, cropScale);
                if (softened) {
                    softenedWallpaper = [UIImage imageWithCGImage:softened];
                    CGImageRelease(softened);
                }
            }
            return cropImage;
        }, YES);
    if (!wallpaper.CGImage) {
        return nil;
    }
    if (wallpaperCore) *wallpaperCore = softenedWallpaper;
    CGContextRef pixelContext = LGCreatePixelContext(1, 1);
    if (!pixelContext) {
        return nil;
    }
    CGContextSetInterpolationQuality(pixelContext, kCGInterpolationHigh);
    CGContextDrawImage(pixelContext, CGRectMake(0, 0, 1, 1), wallpaper.CGImage);
    const uint8_t *pixel = (const uint8_t *)CGBitmapContextGetData(pixelContext);
    NSNumber *result = nil;
    if (pixel && pixel[3] >= 250) {
        CGFloat luma = (0.2126 * pixel[0] + 0.7152 * pixel[1] + 0.0722 * pixel[2]) / pixel[3];
        result = @(luma);
    }
    CGContextRelease(pixelContext);
    return result;
}

static void LGShowDockWallpaperCore(LGDockAdaptiveSample *sample, LGGlassView *glass) {
    BOOL show = sample.usesWallpaperCore && sample.wallpaperCore != nil;
    if (sample.wallpaperCoreShown == show) return;
    [glass setWallpaperCoreImage:show ? sample.wallpaperCore : nil];
    sample.wallpaperCoreShown = show;
    if (show) os_log(OS_LOG_DEFAULT, "[LiquidGlass16] Dock wallpaper core applied");
}

static void LGUpdateDockAdaptiveTint(UIView *dock, UIView *background, LGGlassView *glass, __unused BOOL live) {
    const CGFloat LGGlassTintAmount = LGMaterialTintForView(dock);
    UIWindow *window = background.window;
    if (!window) return;
    CGRect rect = CGRectIntegral([background convertRect:background.bounds toView:window]);
    LGDockAdaptiveSample *sample = objc_getAssociatedObject(dock, &DockAdaptiveSampleKey);
    if (!sample) {
        sample = [LGDockAdaptiveSample new];
        sample.needsRefresh = YES;
        objc_setAssociatedObject(dock, &DockAdaptiveSampleKey, sample, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (sample.background != background || !CGSizeEqualToSize(sample.backgroundSize, background.bounds.size)) {
        // Keep a finished core through reparenting and the unlock zoom. Do not
        // flash an empty center merely because its screen-space origin changed.
        sample.needsRefresh = YES;
        sample.retryAt = 0.0;
    }
    sample.background = background;
    sample.window = window;
    sample.rect = rect;
    sample.backgroundSize = background.bounds.size;
    sample.usesWallpaperCore = YES;
    BOOL needsSample = sample.needsRefresh || !sample.luma || !sample.wallpaperCore;
    if (needsSample && CACurrentMediaTime() >= sample.retryAt && CGRectIntersectsRect(rect, window.bounds)) {
        UIImage *core = nil;
        NSNumber *luma = LGSampleDockBackdropLuma(background, &core);
        sample.retryAt = CACurrentMediaTime() + LGDockTintRetryInterval;
        if (luma) sample.luma = luma;
        if (core) {
            sample.wallpaperCore = core;
            sample.wallpaperCoreShown = NO;
        }
        sample.needsRefresh = !luma || !core;
    }
    // Apply core and tint together in the native layout pass, not 250ms later.
    LGShowDockWallpaperCore(sample, glass);
    [glass updateBackdropLuma:sample.luma ? sample.luma.doubleValue : LGDockTintNeutralSample tintStrength:LGGlassTintAmount];
}

// This recognizer only observes touches; it never recognizes a gesture.
@interface LGDockTouchObserver : UIGestureRecognizer
@property (nonatomic, weak) LGGlassView *glass;
@property (nonatomic, weak) UITouch *trackedTouch;
- (void)stopObserving;
@end

@implementation LGDockTouchObserver

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other { return NO; }

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.trackedTouch) {
        return;
    }
    LGGlassView *glass = self.glass;
    if (!glass.window) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    for (UITouch *touch in touches) {
        CGPoint point = [touch locationInView:glass];
        if (CGRectContainsPoint(glass.bounds, point)) {
            self.trackedTouch = touch;
            [glass beginPressAtPoint:point];
            return;
        }
    }
    self.state = UIGestureRecognizerStateFailed;
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *touch = self.trackedTouch;
    if (touch && [touches containsObject:touch]) {
        LGGlassView *glass = self.glass;
        [glass movePressToPoint:[touch locationInView:glass]];
    }
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *touch = self.trackedTouch;
    if (touch && [touches containsObject:touch]) {
        [self stopObserving];
        self.state = UIGestureRecognizerStateFailed;
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self touchesEnded:touches withEvent:event];
}

- (void)stopObserving {
    [self.glass endPress];
    self.trackedTouch = nil;
}

- (void)reset {
    [super reset];
    [self stopObserving];
}

@end

static void LGSetDockTouchGlass(UIView *dock, LGGlassView *glass) {
    LGDockTouchObserver *observer = objc_getAssociatedObject(dock, &DockTouchObserverKey);
    if (!observer && glass) {
        observer = [[LGDockTouchObserver alloc] initWithTarget:nil action:NULL];
        observer.cancelsTouchesInView = NO;
        observer.delaysTouchesBegan = NO;
        observer.delaysTouchesEnded = NO;
        [dock addGestureRecognizer:observer];
        objc_setAssociatedObject(dock, &DockTouchObserverKey, observer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (observer.glass != glass) {
        [observer stopObserving];
        observer.glass = glass;
    }
    observer.enabled = glass != nil;
}

static const NSTimeInterval LGDockMotionInterval = 1.0 / 20.0;
static const CGFloat LGDockMotionBlend = 0.30;
static const CGFloat LGDockMotionMaxOffsetX = 0.24;
static const CGFloat LGDockMotionMaxOffsetY = 0.36;
static const CGFloat LGDockMotionDeadZone = 0.002;

static CMMotionManager *LGDockMotionManager;
static __weak LGGlassView *LGDockMotionGlass;
static CGPoint LGDockMotionOffset;
static NSUInteger LGDockMotionGeneration;

static NSString *LGDockMotionBlockReason(LGGlassView *glass) {
    UIApplication *application = UIApplication.sharedApplication;
    if (!glass.window) return @"no Dock window";
    if (!glass.window.isKeyWindow) return @"Dock window is not key";
    if (application.applicationState != UIApplicationStateActive) return @"SpringBoard is not active";
    if (UIAccessibilityIsReduceMotionEnabled()) return @"Reduce Motion is enabled";
    if (UIAccessibilityIsReduceTransparencyEnabled()) return @"Reduce Transparency is enabled";
    if ([application respondsToSelector:@selector(isShowingHomescreen)] && ![application isShowingHomescreen]) {
        return @"SpringBoard reports Home Screen hidden";
    }
    return LGHomeScreenIsVisible(glass) ? nil : @"Dock is not visible";
}

static void LGReportDockMotionGate(NSString *reason) {
    static NSString *lastState;
    NSString *state = reason ?: @"ready";
    if ([lastState isEqualToString:state]) return;
    lastState = state;
    NSLog(@"[LiquidGlass16] Dock motion gate: %@", state);
}

static void LGStopDockMotionLighting(void) {
    if (!LGDockMotionGlass && !LGDockMotionManager.deviceMotionActive) {
        return;
    }
    ++LGDockMotionGeneration;
    [LGDockMotionManager stopDeviceMotionUpdates];
    NSLog(@"[LiquidGlass16] Dock motion stopped");
    [LGDockMotionGlass updateRimLightingOffset:CGPointZero];
    LGDockMotionGlass = nil;
    LGDockMotionOffset = CGPointZero;
}

static void LGUpdateDockMotionLighting(LGGlassView *glass) {
    NSString *reason = LGDockMotionBlockReason(glass);
    if (reason) {
        LGReportDockMotionGate(reason);
        if (LGDockMotionGlass == glass) {
            LGStopDockMotionLighting();
        }
        return;
    }
    if (LGDockMotionGlass == glass && LGDockMotionManager.deviceMotionActive) {
        return;
    }
    LGStopDockMotionLighting();
    if (!LGDockMotionManager) {
        LGDockMotionManager = [CMMotionManager new];
        LGDockMotionManager.deviceMotionUpdateInterval = LGDockMotionInterval;
    }
    if (!LGDockMotionManager.deviceMotionAvailable) {
        LGReportDockMotionGate(@"device motion unavailable");
        return;
    }
    LGReportDockMotionGate(nil);

    LGDockMotionGlass = glass;
    NSUInteger generation = ++LGDockMotionGeneration;
    __block BOOL reportedFirstSample = NO;
    NSLog(@"[LiquidGlass16] Dock motion start requested (%.0f Hz)", 1.0 / LGDockMotionInterval);
    [LGDockMotionManager startDeviceMotionUpdatesToQueue:NSOperationQueue.mainQueue
        withHandler:^(CMDeviceMotion *motion, NSError *error) {
            if (generation != LGDockMotionGeneration) {
                return;
            }
            LGGlassView *target = LGDockMotionGlass;
            if (error) {
                NSLog(@"[LiquidGlass16] Dock motion error: %@ (%ld)", error.domain, (long)error.code);
            }
            NSString *stopReason = error ? @"CoreMotion error" : LGDockMotionBlockReason(target);
            if (stopReason) {
                LGReportDockMotionGate(stopReason);
                LGStopDockMotionLighting();
                return;
            }
            if (!motion) {
                return;
            }

            CMAcceleration gravity = motion.gravity;
            if (!reportedFirstSample) {
                reportedFirstSample = YES;
                NSLog(@"[LiquidGlass16] Dock motion first sample: gravity=(%.3f, %.3f, %.3f)",
                      gravity.x, gravity.y, gravity.z);
            }
            CGPoint desired = CGPointMake(gravity.x * LGDockMotionMaxOffsetX,
                                          -gravity.y * LGDockMotionMaxOffsetY);
            LGDockMotionOffset.x += (desired.x - LGDockMotionOffset.x) * LGDockMotionBlend;
            LGDockMotionOffset.y += (desired.y - LGDockMotionOffset.y) * LGDockMotionBlend;
            CGPoint offset = LGDockMotionOffset;
            if (fabs(offset.x) < LGDockMotionDeadZone) offset.x = 0.0;
            if (fabs(offset.y) < LGDockMotionDeadZone) offset.y = 0.0;
            [target updateRimLightingOffset:offset];
        }];
}

@interface LGDockNativeBackdrop : NSObject
@property (nonatomic, weak) CALayer *layer;
@property (nonatomic, strong) CALayer *originalMask;
@property (nonatomic, strong) CALayer *clearMask;
@end

@implementation LGDockNativeBackdrop
@end

static char LGDockNativeBackdropKey;

static void LGRestoreDockBackdrop(UIView *dock) {
    LGDockNativeBackdrop *state = objc_getAssociatedObject(dock, &LGDockNativeBackdropKey);
    if (!state) return;
    if (state.layer.mask == state.clearMask) {
        state.clearMask.mask = nil;
        state.layer.mask = state.originalMask;
    }
    objc_setAssociatedObject(dock, &LGDockNativeBackdropKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LGHideNativeDockBackdrop(UIView *dock, CALayer *layer, CGFloat level) {
    LGDockNativeBackdrop *state = objc_getAssociatedObject(dock, &LGDockNativeBackdropKey);
    if (state && state.layer != layer) {
        LGRestoreDockBackdrop(dock);
        state = nil;
    }
    if (!state) {
        state = [LGDockNativeBackdrop new];
        state.layer = layer;
        state.clearMask = [CALayer layer];
        objc_setAssociatedObject(dock, &LGDockNativeBackdropKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (layer.mask != state.clearMask) state.originalMask = layer.mask;
    // Crossfade the native plate without racing UIKit's view alpha during unlock.
    state.clearMask.frame = layer.bounds;
    state.clearMask.backgroundColor = UIColor.whiteColor.CGColor;
    state.clearMask.opacity = 1.0 - level;
    state.clearMask.mask = state.originalMask;
    layer.mask = state.clearMask;
}

%hook SBDockView

- (void)layoutSubviews {
    %orig;
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(self);
    if (LGInstallRequestedButtonHooks()) LGRefreshEditingButtonLayouts(self.window);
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
        LGRestoreDockBackdrop(self);
        return;
    }

    CGFloat radius = background.layer.cornerRadius;
    if (radius <= 0.0) {
        radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * LGDockFallbackCornerRatio;
    }

    LGGlassView *glass = objc_getAssociatedObject(self, &DockBaseGlassViewKey);
    if (level > 0.0 && !UIAccessibilityIsReduceTransparencyEnabled()) {
        if (!glass) {
            glass = [[LGGlassView alloc] initWithFrame:CGRectZero];
            glass.suppressWallpaperRevealAnimation = YES;
            glass.suppressAdaptiveTintAnimation = YES;
            glass.wallpaperCoreFeatherWidth = LGDockWallpaperFeatherWidth;
            objc_setAssociatedObject(self, &DockBaseGlassViewKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        CALayer *solid = objc_getAssociatedObject(background, &DockSolidLayerKey);
        [solid removeFromSuperlayer];
        [objc_getAssociatedObject(background, &DockRimKey) removeFromSuperlayer];
        objc_setAssociatedObject(background, &DockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        UIView *container = background.superview;
        if (glass.superview != container) {
            [container insertSubview:glass aboveSubview:background];
        }
        glass.frame = [background convertRect:background.bounds toView:container];
        glass.alpha = level;
        [glass updateCornerRadius:radius];
        [glass layoutIfNeeded];

        CALayer *overlay = glass.opticalOverlayAnchor;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        BOOL live = LGUpdateLiveBackdrop(overlay.superlayer, overlay, glass.traitCollection,
                                         LGHostIdentifierDock, overlay.superlayer.cornerRadius,
                                         kCACornerCurveContinuous, 1.0);
        // Keep the optical surface visible from the first frame; renderer
        // readiness adds only refraction, never a second material underneath.
        [glass setLiveRefractionActive:YES];
        glass.hidden = NO;
        if (self.window && background != self) {
            // Some native material recipes draw a rectangular capture outside
            // their visual corner filter. Clip that plate to the same outline.
            background.layer.cornerRadius = radius;
            background.layer.cornerCurve = kCACornerCurveContinuous;
            background.layer.masksToBounds = YES;
            // Use one glass surface from the first frame; do not expose the
            // native flat material while the live renderer is warming up.
            LGHideNativeDockBackdrop(self, background.layer, level);
        } else {
            LGRestoreDockBackdrop(self);
        }
        [CATransaction commit];
        LGUpdateDockAdaptiveTint(self, background, glass, live);
        LGSetDockTouchGlass(self, glass);
        LGUpdateDockMotionLighting(glass);
        LGLogDockRenderState(self, background, level,
            live ? @"live lens attached" :
                (glass.isUsingBackdropFilters ? @"base backdrop filters" : @"base system blur"));
        return;
    }

    LGRestoreDockBackdrop(self);
    LGSetDockTouchGlass(self, nil);
    if (self.window) {
        LGReportDockMotionGate(level <= 0.0 ? @"glass level is zero" : @"Reduce Transparency is enabled");
    }
    if (glass && LGDockMotionGlass == glass) LGStopDockMotionLighting();
    [glass setWallpaperCoreImage:nil];
    objc_setAssociatedObject(self, &DockAdaptiveSampleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [glass removeFromSuperview];
    // At zero, leave the original Dock material rather than painting a solid substitute.
    [objc_getAssociatedObject(background, &DockSolidLayerKey) removeFromSuperlayer];
    [objc_getAssociatedObject(background, &DockRimKey) removeFromSuperlayer];
}

- (void)didMoveToWindow {
    %orig;
    if (!self.window) {
        LGRestoreDockBackdrop(self);
        LGGlassView *glass = objc_getAssociatedObject(self, &DockBaseGlassViewKey);
        [glass setWallpaperCoreImage:nil];
        LGSetDockTouchGlass(self, nil);
        if (LGDockMotionGlass == objc_getAssociatedObject(self, &DockBaseGlassViewKey)) {
            LGStopDockMotionLighting();
        }
    }
    LGDockAdaptiveSample *sample = objc_getAssociatedObject(self, &DockAdaptiveSampleKey);
    sample.wallpaperCoreShown = NO;
    if (!sample.wallpaperCore || !sample.luma) {
        sample.needsRefresh = YES;
        sample.retryAt = 0.0;
    }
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
    if (!LGClockGlassEnabled) {
        LGClockGlass *clockGlass = objc_getAssociatedObject(clock, &ClockGlassKey);
        if (clockGlass) {
            LGDetachClockGlass(clockGlass);
            objc_setAssociatedObject(clock, &ClockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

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
    LGTrackNotificationShadeFromView(self);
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
@property (nonatomic, weak) CALayer *nativeBlurLayer;
@property (nonatomic) float nativeBlurOpacity;
@property (nonatomic) float appliedBlurOpacity;
@property (nonatomic, weak) UIWindow *wallpaperCoreWindow;
@property (nonatomic) CGRect wallpaperCoreRect;
@property (nonatomic, strong) NSObject *wallpaperCoreRequest;
@property (nonatomic) BOOL wallpaperCorePending;
@property (nonatomic) BOOL wallpaperCoreShown;
@property (nonatomic, strong) UIImage *wallpaperCoreImage;
@end

@implementation LGFolderGlass
@end

static char FolderGlassKey;
static char SharedFolderMaterialKey;
static const CGFloat LGClosedFolderFallbackCornerRatio = 0.23;
static const CGFloat LGFolderRimIntensity = 0.76;
static const CGFloat LGFolderNativeBlurReduction = 0.58;
static const CGFloat LGFolderWallpaperGeometryTolerance = 2.0;
static const NSTimeInterval LGFolderWallpaperDelay = 0.18;
static const NSTimeInterval LGFolderWallpaperRetryDelay = 0.32;
static const CGFloat LGOpenFolderFallbackCornerRatio = 0.13;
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

static BOOL LGIsHomeFolderView(UIView *view, BOOL requireOpenFolder, BOOL allowBorrowedBackground = NO) {
    Class openFolder = NSClassFromString(@"SBFloatyFolderView");
    Class folderClip = NSClassFromString(@"SBFloatyFolderBackgroundClipView");
    Class folderIcon = NSClassFromString(@"SBFolderIconImageView");
    Class homeScreen = allowBorrowedBackground ? NSClassFromString(@"SBHomeScreenView") : Nil;
    BOOL insideOpenFolder = NO;
    BOOL foundFolderClip = NO;
    BOOL requiresHomeAncestor = NO;
    BOOL foundHomeAncestor = NO;
    for (UIView *ancestor = view.superview; ancestor; ancestor = ancestor.superview) {
        if ([NSStringFromClass(ancestor.class) hasPrefix:@"SBHLibrary"]) {
            return NO;
        }
        if (requireOpenFolder && [ancestor isKindOfClass:folderIcon]) {
            if (!allowBorrowedBackground || !foundFolderClip) {
                return NO;
            }
            // iOS 16.7.5 can leave the expanded clip inside the originating Home Screen icon.
            requiresHomeAncestor = YES;
        }
        foundFolderClip |= [ancestor isKindOfClass:folderClip];
        insideOpenFolder |= [ancestor isKindOfClass:openFolder] || foundFolderClip;
        if (requiresHomeAncestor && [ancestor isKindOfClass:homeScreen]) {
            foundHomeAncestor = YES;
        }
    }
    if (requiresHomeAncestor && !foundHomeAncestor) {
        return NO;
    }
    if (requireOpenFolder && !insideOpenFolder) {
        return NO;
    }
    return YES;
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
    LGSetFolderTintOpacity(glass, tint.layer, (1.0 - level) * (1.0 - 0.35 * level));
}

static void LGRestoreFolderBlur(LGFolderGlass *glass) {
    CALayer *blur = glass.nativeBlurLayer;
    if (blur && blur.opacity == glass.appliedBlurOpacity) {
        blur.opacity = glass.nativeBlurOpacity;
    }
    glass.nativeBlurLayer = nil;
}

static void LGUpdateFolderBlur(LGFolderGlass *glass, UIView *panel, LGGlassView *material,
                               CGFloat level, CGFloat reduction) {
    UIView *blur = LGViewFromIvar(panel, "_blurView");
    UIView *tint = LGViewFromIvar(panel, "_tintView");
    if (!blur || blur == panel || blur == tint || blur.hidden ||
        ![blur isDescendantOfView:panel] || [material isDescendantOfView:blur] ||
        [blur isDescendantOfView:material] ||
        (tint && ([blur isDescendantOfView:tint] || [tint isDescendantOfView:blur]))) {
        LGRestoreFolderBlur(glass);
        return;
    }

    CALayer *layer = blur.layer;
    if (layer != glass.nativeBlurLayer) {
        LGRestoreFolderBlur(glass);
        glass.nativeBlurLayer = layer;
        glass.nativeBlurOpacity = layer.opacity;
    } else if (layer.opacity != glass.appliedBlurOpacity) {
        // SpringBoard may change the original opacity during a transition.
        glass.nativeBlurOpacity = layer.opacity;
    }
    glass.appliedBlurOpacity = glass.nativeBlurOpacity * (1.0 - reduction * level);
    layer.opacity = glass.appliedBlurOpacity;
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
    LGRestoreFolderBlur(glass);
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
    const CGFloat minimumOpacity[] = {0.05, 0.02, 0.24};
    CGFloat opacity = minimumOpacity[surface] * level;
    return [UIColor colorWithRed:0.31 green:0.35 blue:0.42 alpha:opacity];
}

static void LGApplyFolderGlass(UIView *owner, UIView *background, CGFloat radius, LGFolderSurface surface) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(background);
    if (LGCurrentGlassLevel <= 0.0 || !background.window || background.hidden || CGRectIsEmpty(background.bounds)) {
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
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(field);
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
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(folder);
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

static void LGCaptureFolderWallpaper(UIView *panel, LGFolderGlass *state,
                                         NSObject *request, BOOL preview, BOOL retry) {
    __weak UIView *weakPanel = panel;
    NSTimeInterval delay = retry ? LGFolderWallpaperRetryDelay : LGFolderWallpaperDelay;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIView *target = weakPanel;
        if (!target || objc_getAssociatedObject(target, &FolderGlassKey) != state ||
            state.wallpaperCoreRequest != request) {
            return;
        }

        UIWindow *window = target.window;
        if (!window) {
            if (!retry) {
                LGCaptureFolderWallpaper(target, state, request, preview, YES);
                return;
            }
            state.wallpaperCorePending = NO;
            return;
        }
        state.wallpaperCoreWindow = window;
        state.wallpaperCoreRect = CGRectIntegral([target convertRect:target.bounds toView:window]);

        NSString *surface = preview ? @"Closed folder wallpaper" : @"Open folder wallpaper";
        UIImage *image = LGRenderWallpaper(target, surface, LGHomeWallpaperScale(target),
            ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
                return LGCreateBlurredWallpaperCore(source, crop, cropScale);
            }, YES);
        if (image.CGImage) {
            state.wallpaperCoreImage = image;
            [target setNeedsLayout];
        } else if (!retry) {
            LGCaptureFolderWallpaper(target, state, request, preview, YES);
            return;
        }
        state.wallpaperCorePending = NO;
    });
}

static void LGUpdateFolderWallpaper(UIView *panel, LGGlassView *material, LGFolderGlass *state, BOOL preview) {
    UIWindow *window = panel.window;
    CGRect rect = CGRectIntegral([panel convertRect:panel.bounds toView:window]);
    CGFloat tolerance = LGFolderWallpaperGeometryTolerance;
    BOOL sameGeometry = CGRectContainsRect(CGRectInset(state.wallpaperCoreRect, -tolerance, -tolerance), rect) &&
                        CGRectContainsRect(CGRectInset(rect, -tolerance, -tolerance), state.wallpaperCoreRect);
    if (state.wallpaperCorePending ||
        (state.wallpaperCoreRequest && state.wallpaperCoreWindow == window &&
         (sameGeometry || !state.wallpaperCoreImage))) {
        if (state.wallpaperCoreImage && sameGeometry && !state.wallpaperCoreShown &&
            (material.superview == panel || (preview && material.superview == panel.superview))) {
            [material setWallpaperCoreImage:state.wallpaperCoreImage];
            state.wallpaperCoreShown = YES;
        }
        return;
    }

    [material setWallpaperCoreImage:nil];
    state.wallpaperCorePending = YES;
    state.wallpaperCoreShown = NO;
    state.wallpaperCoreImage = nil;
    state.wallpaperCoreWindow = window;
    state.wallpaperCoreRect = rect;
    state.wallpaperCoreRequest = [NSObject new];
    LGCaptureFolderWallpaper(panel, state, state.wallpaperCoreRequest, preview, NO);
}

static void LGDetachSharedFolderMaterial(UIView *panel) {
    LGGlassView *material = objc_getAssociatedObject(panel, &SharedFolderMaterialKey);
    LGRemoveLiveBackdrop(material.opticalOverlayAnchor.superlayer);
    [material setWallpaperCoreImage:nil];
    [material removeFromSuperview];
}

static BOOL LGApplySharedFolderMaterial(UIView *panel, CGFloat radius, CGFloat level,
                                        LGFolderSurface surface, BOOL capturesWallpaper = YES,
                                        NSString **failure = nullptr, BOOL besideNative = NO) {
    level = LGMaterialLevelForView(panel);
    const CGFloat LGGlassTintAmount = LGMaterialTintForView(panel);
    BOOL preview = surface == LGFolderSurfacePreview;
    NSString *reason = nil;
    if (level <= 0.0) {
        reason = @"intensity is zero";
    } else if (UIAccessibilityIsReduceTransparencyEnabled()) {
        reason = @"Reduce Transparency is enabled";
    } else if (!preview && LGLiveRendererVersion < LGRendererDockAndFoldersVersion) {
        reason = @"renderer version does not support folder glass";
    }
    if (failure) *failure = reason;
    if (reason) {
        LGDetachSharedFolderMaterial(panel);
        return NO;
    }

    LGGlassView *material = objc_getAssociatedObject(panel, &SharedFolderMaterialKey);
    if (!material) {
        material = [[LGGlassView alloc] initWithFrame:panel.bounds];
        [material updateRimIntensity:LGFolderRimIntensity];
        objc_setAssociatedObject(panel, &SharedFolderMaterialKey, material, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *previewContainer = (preview || besideNative) ? panel.superview : nil;
    material.frame = material.superview && material.superview == previewContainer
        ? [panel convertRect:panel.bounds toView:previewContainer] : panel.bounds;
    if (!preview || material.superview != previewContainer || !previewContainer) material.alpha = level;
    [material updateCornerRadius:radius];
    [material updateBackdropLuma:0.50 tintStrength:LGGlassTintAmount];
    [material layoutIfNeeded];

    CALayer *overlay = material.opticalOverlayAnchor;
    CALayer *host = overlay.superlayer;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    BOOL live = LGUpdateLiveBackdrop(host, overlay, panel.traitCollection,
                                     LGHostIdentifierOpenFolder, host.cornerRadius,
                                     kCACornerCurveContinuous, 1.0);
    if (!live && failure) *failure = @"live backdrop setup failed";
    BOOL useSharedMaterial = live || preview;
    if (useSharedMaterial) {
        // Both the live path and the native-background fallback keep the same folder overlay.
        [material setLiveRefractionActive:YES];
        if (live && previewContainer) {
            material.frame = [panel convertRect:panel.bounds toView:previewContainer];
            if (material.superview != previewContainer) {
                [previewContainer insertSubview:material aboveSubview:panel];
            }
        } else if (material.superview != panel) {
            material.frame = panel.bounds;
            material.alpha = level;
            [panel addSubview:material];
        }
        LGFolderGlass *state = objc_getAssociatedObject(panel, &FolderGlassKey);
        if (state.surface) {
            LGRemoveFolderGlass(panel);
            state = nil;
        }
        if (!state) {
            state = [LGFolderGlass new];
            objc_setAssociatedObject(panel, &FolderGlassKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        LGUpdateFolderTint(state, panel, level);
        if (live) {
            LGUpdateFolderBlur(state, panel, material, level, LGFolderNativeBlurReduction);
        } else {
            LGRestoreFolderBlur(state);
        }
        if (capturesWallpaper) {
            LGUpdateFolderWallpaper(panel, material, state, preview);
        }
    } else {
        LGDetachSharedFolderMaterial(panel);
    }
    [CATransaction commit];
    return useSharedMaterial;
}

static void LGApplyFolderBackground(UIView *owner, UIView *background, CGFloat radius, LGFolderSurface surface) {
    [LGGlassViews addObject:owner];
    if (LGApplySharedFolderMaterial(background, radius, LGCurrentGlassLevel, surface)) {
        return;
    }
    LGFolderGlass *state = objc_getAssociatedObject(background, &FolderGlassKey);
    if (state && !state.surface) {
        LGRemoveFolderGlass(background);
    }
    LGApplyFolderGlass(owner, background, radius, surface);
}

static char LGClosedFolderNativeFiltersKey;

static void LGSetClosedFolderNativeFilters(CALayer *layer, NSArray *filters) {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.filters = filters;
    [CATransaction commit];
}

static void LGRestoreClosedFolderNativeFilters(UIView *background) {
    if (!background) return;

    NSArray *original = objc_getAssociatedObject(background, &LGClosedFolderNativeFiltersKey);
    if (!original) return;
    if (background.layer.filters.count == 0) {
        LGSetClosedFolderNativeFilters(background.layer, original);
    }
    objc_setAssociatedObject(background, &LGClosedFolderNativeFiltersKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

static void LGUpdateClosedFolderNativeFilters(UIView *background) {
    LGGlassView *material = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    CALayer *host = material.opticalOverlayAnchor.superlayer;
    CALayer *backdrop = host ? objc_getAssociatedObject(host, &LGBackdropLayerKey) : nil;
    CALayer *native = background.layer;
    if (!material.superview || material.superview != background.superview || !backdrop ||
        ![native isKindOfClass:NSClassFromString(@"MTMaterialLayer")]) {
        LGRestoreClosedFolderNativeFilters(background);
        return;
    }

    NSArray *filters = native.filters;
    if (filters.count != 4) {
        if (filters.count != 0) LGRestoreClosedFolderNativeFilters(background);
        return;
    }

    objc_setAssociatedObject(background, &LGClosedFolderNativeFiltersKey, filters, OBJC_ASSOCIATION_COPY_NONATOMIC);
    LGSetClosedFolderNativeFilters(native, nil);
}

@interface LGClosedFolderHandoff : NSObject
@property (nonatomic, strong) NSHashTable<UIView *> *backgrounds;
@property (nonatomic, strong) CADisplayLink *displayLink;
- (void)update:(CADisplayLink *)link;
@end

static const CGFloat LGClosedFolderFadeEnd = 0.04;
static const CGFloat LGClosedFolderFadeStart = 0.72;

static void LGUpdateClosedFolderGlassOpacity(UIView *background, LGGlassView *material) {
    CALayer *visible = background.layer.presentationLayer ?: background.layer;
    CGFloat progress = (visible.opacity - LGClosedFolderFadeEnd) / (LGClosedFolderFadeStart - LGClosedFolderFadeEnd);
    progress = MIN(1.0, MAX(0.0, progress));
    CGFloat alpha = visible.hidden ? 0.0 : LGCurrentGlassLevel * progress * progress * (3.0 - 2.0 * progress);
    if (fabs(material.alpha - alpha) < 0.001 && (alpha != 0.0 || material.alpha == 0.0)) return;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    material.alpha = alpha;
    [CATransaction commit];
}

@implementation LGClosedFolderHandoff
- (void)update:(CADisplayLink *)link {
    for (UIView *background in self.backgrounds.allObjects) {
        LGGlassView *material = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
        if (!background.window || !material.superview || material.superview != background.superview) {
            [self.backgrounds removeObject:background];
            continue;
        }
        LGUpdateClosedFolderGlassOpacity(background, material);
    }
    if (self.backgrounds.count == 0) {
        [link invalidate];
        self.displayLink = nil;
    }
}
@end

static char LGClosedFolderHandoffWindowKey;
static char LGClosedFolderHandoffOwnerKey;

static void LGStopClosedFolderHandoff(UIView *background) {
    if (!background) return;
    LGClosedFolderHandoff *handoff = objc_getAssociatedObject(background, &LGClosedFolderHandoffOwnerKey);
    if (!handoff) return;
    [handoff.backgrounds removeObject:background];
    objc_setAssociatedObject(background, &LGClosedFolderHandoffOwnerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LGTrackClosedFolderHandoff(UIView *background) {
    LGGlassView *material = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    UIWindow *window = background.window;
    if (!window || !material.superview || material.superview != background.superview) {
        LGStopClosedFolderHandoff(background);
        return;
    }

    LGClosedFolderHandoff *handoff = objc_getAssociatedObject(window, &LGClosedFolderHandoffWindowKey);
    if (!handoff) {
        handoff = [LGClosedFolderHandoff new];
        handoff.backgrounds = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(window, &LGClosedFolderHandoffWindowKey, handoff, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (objc_getAssociatedObject(background, &LGClosedFolderHandoffOwnerKey) != handoff) {
        LGStopClosedFolderHandoff(background);
        objc_setAssociatedObject(background, &LGClosedFolderHandoffOwnerKey, handoff, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [handoff.backgrounds addObject:background];
    LGUpdateClosedFolderGlassOpacity(background, material);
    if (!handoff.displayLink) {
        handoff.displayLink = [CADisplayLink displayLinkWithTarget:handoff selector:@selector(update:)];
        [handoff.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}

%hook SBFolderIconImageView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_backgroundView");
    if (!background.window || background.hidden || CGRectIsEmpty(background.bounds) ||
        ![background isDescendantOfView:self] || !LGIsHomeFolderView(self, NO)) {
        LGStopClosedFolderHandoff(background);
        LGRestoreClosedFolderNativeFilters(background);
        LGDetachSharedFolderMaterial(background);
        LGRemoveFolderGlass(background);
        return;
    }

    CGFloat radius = background.layer.cornerRadius;
    if (radius <= 0.0) {
        radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * LGClosedFolderFallbackCornerRatio;
    }
    LGApplyFolderBackground(self, background, radius, LGFolderSurfacePreview);
    LGUpdateClosedFolderNativeFilters(background);
    LGTrackClosedFolderHandoff(background);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        UIView *background = LGViewFromIvar(self, "_backgroundView");
        LGStopClosedFolderHandoff(background);
        LGRestoreClosedFolderNativeFilters(background);
        LGDetachSharedFolderMaterial(background);
        LGRemoveFolderGlass(background);
    }
}

%end

%group ClosedFolderHighlight

%hook SBIconView

- (void)setHighlighted:(BOOL)highlighted {
    UIView *icon = (UIView *)self;
    if (highlighted && icon.window && LGCurrentGlassLevel > 0.0 && !UIAccessibilityIsReduceTransparencyEnabled()) {
        LGClosedFolderHandoff *handoff = objc_getAssociatedObject(icon.window, &LGClosedFolderHandoffWindowKey);
        for (UIView *background in handoff.backgrounds.allObjects) {
            if (![background isDescendantOfView:icon] || background.hidden) continue;

            LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
            CALayer *host = glass.opticalOverlayAnchor.superlayer;
            if (glass.superview && glass.superview == background.superview &&
                glass.alpha > 0.01 && host && objc_getAssociatedObject(host, &LGBackdropLayerKey)) {
                %orig(NO);
                return;
            }
        }
    }

    %orig;
}

%end

%end

%hook SBFolderBackgroundView

- (void)layoutSubviews {
    %orig;
    if (!self.window || self.hidden || CGRectIsEmpty(self.bounds) || !LGIsHomeFolderView(self, YES, YES)) {
        LGDetachSharedFolderMaterial(self);
        LGRemoveFolderGlass(self);
        return;
    }
    CGFloat radius = [self respondsToSelector:@selector(continuousCornerRadius)] ? self.continuousCornerRadius : 0.0;
    if (radius <= 0.0) {
        radius = MIN(CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds)) * LGOpenFolderFallbackCornerRatio;
    }
    LGApplyFolderBackground(self, self, radius, LGFolderSurfacePanel);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        LGDetachSharedFolderMaterial(self);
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

@interface SBHSearchTextField : UIView @end
@interface SBHLibraryCategoryPodBackgroundView : UIView @end
@interface CSQuickActionsButton : UIView @end
@interface NCNotificationShortLookView : UIView @end
@interface CCUIContentModuleContentContainerView : UIView @end
@interface CCUIButtonModuleView : UIView @end
@interface MTMaterialView : UIView @end
@interface NCExpandedPlatterView : UIView @end
@interface MRUContinuousSliderView : UIView @end
@interface SBElasticSliderMaterialWrapperView : UIView @end
@interface SBHAddWidgetButton : UIView @end
@interface SBHEditingDoneButton : UIView @end
@interface SBHWidgetWrapperBackgroundView : UIView @end
@interface WGWidgetPlatterView : UIView @end
@interface PLPlatterActionButton : UIView @end
@interface CSMediaControlsView : UIView @end
@interface SBRingerPillView : UIView @end
@interface SBUIPasscodePillButton : UIView @end
@interface _UIContextMenuListView : UIView @end
@interface _UIEditMenuListView : UIView @end
@interface _UIAlertControllerInterfaceActionGroupView : UIView @end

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
    const CGFloat LGGlassTintAmount = LGMaterialTintForView(owner);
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
            LGMaterialLevelForView(targetOwner) != request.level || LGMaterialTintForView(targetOwner) != request.tint) {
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

static BOOL LGUpdateSystemBackdrop(UIView *owner, enum LGHostIdentifier host, CGFloat opacity = 0.64) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(owner);
    CALayer *surface = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    if (!surface || (!LGIsLiveSystemHost(host) && host != LGHostIdentifierOpenFolder)) {
        return NO;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // Keep the native material visible so system colors and control states stay legible.
    BOOL live = LGUpdateLiveBackdrop(surface, surface.sublayers.lastObject, owner.traitCollection, host,
        surface.cornerRadius, surface.cornerCurve, opacity * LGCurrentGlassLevel);
    [CATransaction commit];
    static BOOL reported[LGHostIdentifierCount];
    if (live && !reported[host]) {
        reported[host] = YES;
        NSLog(@"[LiquidGlass16] Live %s glass installed on %@", kLGHostRegistry[host].identifier,
              NSStringFromClass(owner.class));
    }
    return live;
}

static void LGStyleSpringBoardMaterial(UIView *owner, UIView *background, CGFloat fallbackRadius,
                                       BOOL aboveNativeFill = NO) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(owner);
    if (owner.window) {
        [LGGlassViews addObject:owner];
    }
    CGFloat radius = background.layer.cornerRadius;
    if (UIAccessibilityIsReduceTransparencyEnabled()) {
        LGRemoveMaterial(owner);
        return;
    }
    LGApplyMaterial(owner, background, radius > 0.0 ? radius : fallbackRadius, LGCurrentGlassLevel, NO, aboveNativeFill);
}

static void LGStyleWallpaperMaterial(UIView *owner, UIView *background, CGFloat fallbackRadius, BOOL homeWallpaper,
                                     enum LGHostIdentifier host, CGFloat centerOpacity = 0.10, BOOL aboveNativeFill = NO) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(owner);
    LGStyleSpringBoardMaterial(owner, background, fallbackRadius, aboveNativeFill);
    CALayer *surface = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    BOOL live = LGUpdateSystemBackdrop(owner, host);
    LGUpdateMaterialWallpaper(owner, surface && !live ? background : nil, surface.cornerRadius,
                              homeWallpaper, LGCurrentGlassLevel, centerOpacity);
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

static void LGStyleSystemChrome(UIView *owner, UIView *background, CGFloat fallbackRadius,
                                enum LGHostIdentifier host = LGHostIdentifierCount, BOOL aboveNativeFill = NO) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(owner);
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
    if (hasBackground) {
        LGUpdateSystemBackdrop(owner, host);
    } else {
        LGRemoveLiveBackdrop(objc_getAssociatedObject(owner, &LGMaterialLayerKey));
    }
}

@interface LGControlCenterClip : NSObject
@property (nonatomic, weak) CALayer *target;
@property (nonatomic, strong) CALayer *mask;
@end

@implementation LGControlCenterClip
@end

static char LGControlCenterClipKey;
static BOOL LGMaterialIsInControlCenter(UIView *view) {
    static Class overlayClass;
    static Class menuClass;
    static Class mediaClass;
    // Control Center and MediaControls can load after the first material check.
    // Retry missing classes instead of caching a failed lookup for this process.
    if (!overlayClass) overlayClass = NSClassFromString(@"CCUIModularControlCenterOverlayViewController");
    if (!menuClass) menuClass = NSClassFromString(@"CCUIMenuModuleViewController");
    if (!mediaClass) mediaClass = NSClassFromString(@"MRUControlCenterView");
    for (UIResponder *responder = view; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:overlayClass] || [responder isKindOfClass:menuClass] ||
            [responder isKindOfClass:mediaClass]) return YES;
    }
    return NO;
}

static BOOL LGSetControlCenterClip(UIView *owner, CALayer *target, CGFloat radius) {
    LGControlCenterClip *clip = objc_getAssociatedObject(owner, &LGControlCenterClipKey);
    if (clip && (!target || clip.target != target)) {
        if (clip.target.mask == clip.mask) {
            clip.target.mask = nil;
        }
        objc_setAssociatedObject(owner, &LGControlCenterClipKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        clip = nil;
    }
    if (!target || (target.mask && target.mask != clip.mask)) {
        return NO;
    }
    if (!clip) {
        clip = [LGControlCenterClip new];
        clip.target = target;
        clip.mask = [CALayer layer];
        clip.mask.backgroundColor = UIColor.whiteColor.CGColor;
        objc_setAssociatedObject(owner, &LGControlCenterClipKey, clip, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    clip.mask.frame = target.bounds;
    clip.mask.cornerRadius = radius;
    clip.mask.cornerCurve = kCACornerCurveContinuous;
    if (target.mask != clip.mask) {
        target.mask = clip.mask;
    }
    return YES;
}

static const CGFloat LGControlCenterRoundedTileCornerRatio = 0.30;

enum class LGControlCenterStyle { Plate, Slider, ActiveFill };

static void LGStyleControlCenter(UIView *owner, UIView *background,
                                 LGControlCenterStyle style = LGControlCenterStyle::Plate) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(owner);
    const CGFloat LGGlassTintAmount = LGMaterialTintForView(owner);
    if (owner.window) {
        [LGGlassViews addObject:owner];
    }
    CGFloat level = UIAccessibilityIsReduceTransparencyEnabled() ? 0.0 : LGCurrentGlassLevel;
    BOOL folderPlate = style == LGControlCenterStyle::Plate && LGMaterialIsInControlCenter(owner);
    BOOL activeFill = style == LGControlCenterStyle::ActiveFill;
    BOOL hasBackground = !background.hidden && (activeFill || background.alpha >= 0.01) &&
        !CGRectIsEmpty(background.bounds) && [background isDescendantOfView:owner];
    CGRect windowBounds = owner.window.bounds;
    CGSize plateSize = background.bounds.size;
    // The expanded menu's full-screen blur must not sample or outline the underlying controls.
    BOOL fullScreenBackdrop = plateSize.width >= CGRectGetWidth(windowBounds) * 0.90 &&
        plateSize.height >= CGRectGetHeight(windowBounds) * 0.90;
    BOOL visible = level > 0.0 && owner.window && !owner.hidden && !CGRectIsEmpty(owner.bounds) &&
        hasBackground && !fullScreenBackdrop;
    CALayer *installedPlate = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    if (!visible && folderPlate && level > 0.0 && owner.window && !fullScreenBackdrop &&
        installedPlate && installedPlate.superlayer == background.layer &&
        [background isDescendantOfView:owner]) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!visible) {
        LGSetControlCenterClip(owner, nil, 0.0);
        LGRemoveMaterial(owner);
        [CATransaction commit];
        return;
    }

    UIView *clipView = style == LGControlCenterStyle::Slider ? owner : background;
    CGFloat shortSide = MIN(CGRectGetWidth(clipView.bounds), CGRectGetHeight(clipView.bounds));
    CGFloat compactLimit = MIN(CGRectGetWidth(windowBounds), CGRectGetHeight(windowBounds)) * 0.27;
    CGFloat radius = shortSide <= compactLimit
        ? shortSide * 0.5 : MAX(background.layer.cornerRadius, MIN(36.0, shortSide * 0.21));
    if (folderPlate) {
        CGFloat nativeRadius = background.layer.cornerRadius;
        CGFloat tileRadius = shortSide * LGControlCenterRoundedTileCornerRatio;
        radius = nativeRadius > 0.0 ? MIN(nativeRadius, tileRadius) : tileRadius;
    }
    if (folderPlate) {
        // The native track already clips its contents. Keep its transition mask intact.
        LGSetControlCenterClip(owner, nil, 0.0);
    } else if (!LGSetControlCenterClip(owner, clipView.layer, radius)) {
        radius = background.layer.cornerRadius ?: owner.layer.cornerRadius;
    }
    LGApplyMaterial(owner, background, radius, level, activeFill, YES);
    CGFloat tint = LGGlassTintOpacity(1.0);
    BOOL opticalRim = NO;
    if (!activeFill) {
        // Blend more of the refracted backdrop in as the tint slider approaches clear.
        opticalRim = LGUpdateSystemBackdrop(owner, folderPlate ? LGHostIdentifierOpenFolder : LGHostIdentifierControlCenter,
                                           folderPlate ? 1.0 : 0.86 * (1.0 - tint)) &&
            (folderPlate || LGLiveRendererVersion >= LGRendererControlCenterOpticsVersion);
    } else {
        LGRemoveLiveBackdrop(objc_getAssociatedObject(owner, &LGMaterialLayerKey));
    }

    CALayer *glass = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    LGGlassEdge *edge = (LGGlassEdge *)glass.sublayers.lastObject;
    // Keep the bevel readable on white or saturated native selection fills.
    glass.borderColor = [UIColor colorWithWhite:0.0 alpha:(activeFill ? 0.34 : 0.20) * level].CGColor;
    glass.borderWidth = activeFill ? 0.5 : 0.35;
    edge.bevel.opacity *= opticalRim ? 0.35 : (shortSide <= compactLimit ? 0.55 : 0.78);
    edge.highlight.mask.borderWidth = activeFill ? 0.75 : 0.95;
    static NSArray *rimColors;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        rimColors = @[
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.78].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.40].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.30].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.65].CGColor,
        ];
    });
    edge.highlight.colors = rimColors;
    if (folderPlate) {
        edge.highlight.opacity *= 0.60;
        edge.highlight.mask.borderWidth = 0.65;
    }
    BOOL dark = owner.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    CGFloat tintWhite = dark ? 1.0 - 0.82 * LGGlassTintAmount : 1.0;
    CGFloat tintOpacity = level * (0.06 + (opticalRim ? 0.56 : 0.72) * tint);
    [edge setMaterialTint:(activeFill || (folderPlate && opticalRim)) ? nil : [UIColor colorWithWhite:tintWhite alpha:tintOpacity]];
    [CATransaction commit];
}

static BOOL LGSurfaceGlassShouldApply(UIView *owner, BOOL enabled) {
    if (owner.window) {
        [LGGlassViews addObject:owner];
    }
    if (!enabled) {
        LGRemoveLiveBackdrop(objc_getAssociatedObject(owner, &LGMaterialLayerKey));
        LGRemoveMaterial(owner);
        objc_setAssociatedObject(owner, &LGMaterialWallpaperKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return enabled;
}

static const CGFloat LGAppLibraryCategoryFallbackRadius = 20.0;
static char LGAppLibraryCategoryLogKey;

static void LGLogAppLibraryCategory(UIView *card, NSString *status) {
    NSString *previous = objc_getAssociatedObject(card, &LGAppLibraryCategoryLogKey);
    if ([previous isEqualToString:status]) return;
    objc_setAssociatedObject(card, &LGAppLibraryCategoryLogKey, status, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSLog(@"[LiquidGlass16] App Library category: %@ (renderer=%llu)",
          status, (unsigned long long)LGLiveRendererVersion);
}

static char LGSingleNativeMaterialFilterKey;

static void LGSetNativeMaterialFilters(UIView *card, NSArray *filters) {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    card.layer.filters = filters;
    [CATransaction commit];
}

static void LGRestoreSingleNativeMaterialFilter(UIView *card) {
    NSArray *nativeFilters = objc_getAssociatedObject(card, &LGSingleNativeMaterialFilterKey);
    if (!nativeFilters) return;

    if (card.layer.filters.count == 0) {
        LGSetNativeMaterialFilters(card, nativeFilters);
    }
    objc_setAssociatedObject(card, &LGSingleNativeMaterialFilterKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

static void LGSuppressSingleNativeMaterialFilter(UIView *card, BOOL sliderMaterial = NO) {
    NSArray *filters = card.layer.filters;
    if (filters.count == 0) return;

    // The volume track can use the four-filter MTMaterialLayer configuration
    // also seen on folder materials; brightness usually exposes a single filter.
    BOOL supported = filters.count == 1 || (sliderMaterial && filters.count == 4 &&
        [card.layer isKindOfClass:NSClassFromString(@"MTMaterialLayer")]);
    for (id filter in filters) {
        if (![filter isKindOfClass:NSClassFromString(@"CAFilter")]) supported = NO;
    }
    if (!supported) {
        // SpringBoard supplied a different configuration. Leave it in place.
        LGRestoreSingleNativeMaterialFilter(card);
        return;
    }

    objc_setAssociatedObject(card, &LGSingleNativeMaterialFilterKey, filters, OBJC_ASSOCIATION_COPY_NONATOMIC);
    LGSetNativeMaterialFilters(card, nil);
}

static char LGAppLibraryOriginalFillKey;
static char LGAppLibraryAppliedFillKey;
static const CGFloat LGAppLibraryNativeFillOpacity = 0.25;

static void LGSetAppLibraryCardFill(CALayer *layer, CGColorRef fill) {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.backgroundColor = fill;
    [CATransaction commit];
}

static void LGRestoreAppLibraryCardFill(UIView *card) {
    UIColor *applied = objc_getAssociatedObject(card, &LGAppLibraryAppliedFillKey);
    if (!applied) return;

    CALayer *layer = card.layer;
    if (layer.backgroundColor && CGColorEqualToColor(layer.backgroundColor, applied.CGColor)) {
        UIColor *original = objc_getAssociatedObject(card, &LGAppLibraryOriginalFillKey);
        LGSetAppLibraryCardFill(layer, original.CGColor);
    }
    objc_setAssociatedObject(card, &LGAppLibraryAppliedFillKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, &LGAppLibraryOriginalFillKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LGReduceAppLibraryCardFill(UIView *card) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(card);
    CALayer *layer = card.layer;
    CGColorRef fill = layer.backgroundColor;
    if (!fill || CGColorGetAlpha(fill) <= 0.0) {
        LGRestoreAppLibraryCardFill(card);
        return;
    }

    UIColor *applied = objc_getAssociatedObject(card, &LGAppLibraryAppliedFillKey);
    UIColor *original = objc_getAssociatedObject(card, &LGAppLibraryOriginalFillKey);
    if (!applied || !CGColorEqualToColor(fill, applied.CGColor)) original = [UIColor colorWithCGColor:fill];
    CGFloat multiplier = 1.0 - (1.0 - LGAppLibraryNativeFillOpacity) * LGCurrentGlassLevel;
    applied = [original colorWithAlphaComponent:CGColorGetAlpha(original.CGColor) * multiplier];
    objc_setAssociatedObject(card, &LGAppLibraryOriginalFillKey, original, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(card, &LGAppLibraryAppliedFillKey, applied, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    LGSetAppLibraryCardFill(layer, applied.CGColor);
}

static UIImage *LGRefractAppLibraryWallpaper(UIImage *image, CGRect sample, CGFloat cornerRatio) {
    static CIWarpKernel *kernel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Keep the experimental kernel inline for the single-card comparison.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        kernel = [CIWarpKernel kernelWithString:
            @"kernel vec2 cardRefraction(vec2 center, vec2 halfSize, float radius, float width, float strength) {"
             "  vec2 p = destCoord() - center;"
             "  vec2 q = abs(p) - halfSize + vec2(radius);"
             "  vec2 outside = max(q, vec2(0.0));"
             "  float outsideLength = length(outside);"
             "  float distance = radius - outsideLength - min(max(q.x, q.y), 0.0);"
             "  vec2 axis = q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0);"
             "  vec2 normal = (outsideLength > 0.001 ? outside / outsideLength : axis) * sign(p);"
             "  float depth = max(0.0, distance);"
             "  float peak = width * 0.40;"
             "  float edge = smoothstep(0.0, peak, depth) * (1.0 - smoothstep(peak, width, depth));"
             "  return destCoord() + normal * strength * edge;"
             "}"];
#pragma clang diagnostic pop
    });
    if (!kernel || !image.CGImage) return nil;

    CIImage *source = [CIImage imageWithCGImage:image.CGImage];
    CGFloat width = CGRectGetWidth(source.extent);
    CGFloat height = CGRectGetHeight(source.extent);
    CGRect crop = CGRectIntegral(CGRectMake(sample.origin.x * width,
        (1.0 - CGRectGetMaxY(sample)) * height, sample.size.width * width, sample.size.height * height));
    if (!CGRectContainsRect(source.extent, crop) || CGRectIsEmpty(crop)) return nil;

    CGFloat shortSide = MIN(CGRectGetWidth(crop), CGRectGetHeight(crop));
    CGFloat edgeWidth = shortSide * 0.22;
    CGFloat strength = MIN(LGMaximumRefractionShift, shortSide * 0.125 * 0.55);
    CIImage *warped = [kernel applyWithExtent:crop roiCallback:^CGRect(int index, CGRect rect) {
        return CGRectInset(rect, -strength, -strength);
    } inputImage:source.imageByClampingToExtent arguments:@[
        [CIVector vectorWithX:CGRectGetMidX(crop) Y:CGRectGetMidY(crop)],
        [CIVector vectorWithX:CGRectGetWidth(crop) * 0.5 Y:CGRectGetHeight(crop) * 0.5],
        @(shortSide * cornerRatio), @(edgeWidth), @(strength)
    ]];
    if (!warped) return nil;

    CGImageRef result = [LGWallpaperImageContext() createCGImage:warped fromRect:crop];
    if (!result) return nil;
    UIImage *output = [UIImage imageWithCGImage:result];
    CGImageRelease(result);
    return output;
}

static __weak UIView *LGAppLibraryEdgeTestCard;

static char LGAppLibrarySearchOriginalClipKey;
static char LGControlCenterSliderTrackKey;

static void LGSyncAnimatedGlassBounds(UIView *background, LGGlassView *material) {
    CALayer *presentation = background.layer.presentationLayer;
    // Slider backgrounds already inherit the native elastic animation. Resizing
    // their child from presentation bounds would apply that deformation twice.
    BOOL sliderTrack = [objc_getAssociatedObject(background, &LGControlCenterSliderTrackKey) boolValue];
    CGRect bounds = presentation && !sliderTrack ? presentation.bounds : background.bounds;
    if (CGRectIsEmpty(bounds)) return;

    BOOL controlCenter = LGMaterialIsInControlCenter(background);
    if (controlCenter) {
        // UIKit can leave a competing animation on the glass when its parent is resized.
        // The parent already supplies the animated geometry we sample below.
        [material.layer removeAnimationForKey:@"bounds"];
        [material.layer removeAnimationForKey:@"position"];
    }
    if (CGRectEqualToRect(material.frame, bounds)) return;

    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        material.frame = bounds;
        [material layoutIfNeeded];
        CALayer *host = material.opticalOverlayAnchor.superlayer;
        CALayer *backdrop = objc_getAssociatedObject(host, &LGBackdropLayerKey);
        backdrop.frame = host.bounds;
        [CATransaction commit];
    }];
}

static CFTimeInterval LGFirstControlCenterLayoutTime;

// All cards sample the same window-sized image in window coordinates.
@interface LGAppLibraryWallpaper : NSObject
@property (nonatomic, weak) UIWindow *window;
@property (nonatomic, strong) NSHashTable<UIView *> *cards;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic) CGRect capturedBounds;
@property (nonatomic) CFTimeInterval nextCapture;
@property (nonatomic) NSUInteger attempts;
@property (nonatomic) BOOL loggedControlCenterApply;
@property (nonatomic) CGRect refractionSample;
@property (nonatomic) CFTimeInterval refractionSampleChanged;
@property (nonatomic) BOOL refractionAttempted;
@property (nonatomic, strong) UIImage *refractedImage;
- (void)update:(CADisplayLink *)link;
@end

@implementation LGAppLibraryWallpaper
- (void)update:(CADisplayLink *)link {
    UIWindow *window = self.window;
    NSArray<UIView *> *cards = self.cards.allObjects;
    if (!window || cards.count == 0) {
        [link invalidate];
        self.displayLink = nil;
        self.image = nil;
        self.refractedImage = nil;
        return;
    }

    CGRect bounds = window.bounds;
    if (!CGRectEqualToRect(self.capturedBounds, bounds)) {
        self.capturedBounds = bounds;
        self.image = nil;
        self.refractedImage = nil;
        self.refractionAttempted = NO;
        self.attempts = 0;
    }
    CFTimeInterval now = CACurrentMediaTime();
    static const NSUInteger maxCaptureAttempts = 6;
    BOOL shouldCapture = !self.image && self.attempts < maxCaptureAttempts && now >= self.nextCapture;
    if (shouldCapture) {
        // Control Center builds its hierarchy while the overlay is still hidden.
        // Wait for a visible tile before caching the wallpaper for that window.
        shouldCapture = NO;
        for (UIView *card in cards) {
            if (card.window != window) continue;
            if (!LGMaterialIsInControlCenter(card) || !CGRectIsNull(LGVisibleMaterialRect(card))) {
                shouldCapture = YES;
                break;
            }
        }
    }
    if (shouldCapture) {
        self.attempts++;
        self.nextCapture = now + LGFolderWallpaperRetryDelay;
        self.image = LGRenderWallpaper(window, @"App Library glass", LGHomeWallpaperScale(window),
            ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
                CIImage *wallpaper = [CIImage imageWithCGImage:source];
                CIImage *softened = [wallpaper.imageByClampingToExtent
                    imageByApplyingGaussianBlurWithSigma:LGWallpaperCoreBlurSigma * cropScale];
                CGRect ciCrop = CGRectMake(crop.origin.x, CGImageGetHeight(source) - CGRectGetMaxY(crop),
                                           crop.size.width, crop.size.height);
                return [LGWallpaperImageContext() createCGImage:softened fromRect:ciCrop];
            }, YES);
        if (self.image && LGFirstControlCenterLayoutTime > 0.0 &&
            [cards indexOfObjectPassingTest:^BOOL(UIView *card, NSUInteger index, BOOL *stop) {
                return LGMaterialIsInControlCenter(card);
            }] != NSNotFound) {
            NSLog(@"[LiquidGlass16] CC startup wallpaper ready elapsed=%.3fs",
                  CACurrentMediaTime() - LGFirstControlCenterLayoutTime);
        }
    }
    if (CGRectIsEmpty(bounds)) return;

    UIApplication *application = UIApplication.sharedApplication;
    BOOL homeVisible = ![application respondsToSelector:@selector(isShowingHomescreen)] ||
        [application isShowingHomescreen];
    NSUInteger appliedControlCenterTiles = 0;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *windowLayer = window.layer.presentationLayer ?: window.layer;
    for (UIView *card in cards) {
        if (card.window != window || card.hidden) continue;
        LGGlassView *material = objc_getAssociatedObject(card, &SharedFolderMaterialKey);
        BOOL siblingGlass = material.superview && material.superview == card.superview;
        if (material.superview != card && !siblingGlass) continue;
        if (siblingGlass) {
            CALayer *source = card.layer.presentationLayer ?: card.layer;
            CALayer *parent = source.superlayer;
            CGRect frame = parent ? [source convertRect:source.bounds toLayer:parent] : card.frame;
            if (!CGRectIsEmpty(frame) && !CGRectEqualToRect(material.frame, frame)) {
                [UIView performWithoutAnimation:^{
                    material.frame = frame;
                    [material layoutIfNeeded];
                    CALayer *host = material.opticalOverlayAnchor.superlayer;
                    CALayer *backdrop = objc_getAssociatedObject(host, &LGBackdropLayerKey);
                    backdrop.frame = host.bounds;
                }];
            }
        }
        BOOL controlCenter = LGMaterialIsInControlCenter(card);
        if (!siblingGlass && (objc_getAssociatedObject(card, &LGAppLibrarySearchOriginalClipKey) || controlCenter)) {
            LGSyncAnimatedGlassBounds(card, material);
        }
        if (controlCenter) {
            // White app backdrops need a darker glass tint to keep white glyphs visible.
            // Shared material applies the same user-controlled density in both contexts.
        }
        if (controlCenter && !homeVisible) {
            // Over an app, use the live backdrop instead of mixing in Home Screen colors.
            [material setWallpaperCoreImage:nil];
            continue;
        }
        if (!self.image) continue;

        CALayer *presentation = card.layer.presentationLayer;
        CGRect rect = presentation
            ? [presentation convertRect:presentation.bounds toLayer:windowLayer]
            : [card convertRect:card.bounds toView:window];
        if (CGRectIsEmpty(rect) || !CGRectIntersectsRect(rect, bounds)) continue;
        CGRect sample = CGRectMake((CGRectGetMinX(rect) - CGRectGetMinX(bounds)) / CGRectGetWidth(bounds),
                                   (CGRectGetMinY(rect) - CGRectGetMinY(bounds)) / CGRectGetHeight(bounds),
                                   CGRectGetWidth(rect) / CGRectGetWidth(bounds),
                                   CGRectGetHeight(rect) / CGRectGetHeight(bounds));
        // The left card in the third row overlaps the wallpaper's yellow-green boundary.
        CGFloat testCardX = CGRectGetMinX(bounds) + CGRectGetWidth(bounds) * 0.06;
        CGFloat testCardY = CGRectGetMinY(bounds) + CGRectGetHeight(bounds) * 0.64;
        if (!LGAppLibraryEdgeTestCard && [card isKindOfClass:NSClassFromString(@"SBHLibraryCategoryPodBackgroundView")] &&
            fabs(CGRectGetMinX(rect) - testCardX) < 12.0 &&
            fabs(CGRectGetMinY(rect) - testCardY) < 20.0 &&
            !CGRectIsNull(LGVisibleMaterialRect(card))) {
            LGAppLibraryEdgeTestCard = card;
            os_log(OS_LOG_DEFAULT, "[LiquidGlass16] App Library wallpaper lens card x=%.0f y=%.0f",
                   CGRectGetMinX(rect), CGRectGetMinY(rect));
        }
        if (LGAppLibraryEdgeTestCard == card) {
            if (!CGRectEqualToRect(self.refractionSample, sample)) {
                self.refractionSample = sample;
                self.refractionSampleChanged = link.timestamp;
                self.refractionAttempted = NO;
                self.refractedImage = nil;
            } else if (!self.refractionAttempted && link.timestamp - self.refractionSampleChanged >= 0.10) {
                self.refractionAttempted = YES;
                CGFloat shortSide = MIN(CGRectGetWidth(card.bounds), CGRectGetHeight(card.bounds));
                CGFloat radius = card.layer.cornerRadius ?: LGAppLibraryCategoryFallbackRadius;
                self.refractedImage = LGRefractAppLibraryWallpaper(self.image, sample, MIN(0.5, radius / shortSide));
                os_log(OS_LOG_DEFAULT, "[LiquidGlass16] App Library wallpaper lens rendered=%d",
                       self.refractedImage != nil);
            }
            if (self.refractedImage) {
                [material setWallpaperCoreImage:self.refractedImage contentsRect:CGRectMake(0.0, 0.0, 1.0, 1.0)];
                continue;
            }
        }
        [material setWallpaperCoreImage:self.image contentsRect:sample];
        if (controlCenter && !self.loggedControlCenterApply && card.alpha > 0.01 && !CGRectIsNull(LGVisibleMaterialRect(card))) {
            appliedControlCenterTiles++;
        }
    }
    [CATransaction commit];
    if (appliedControlCenterTiles && !self.loggedControlCenterApply) {
        self.loggedControlCenterApply = YES;
        NSLog(@"[LiquidGlass16] CC startup reflection applied tiles=%lu elapsed=%.3fs attempts=%lu",
              (unsigned long)appliedControlCenterTiles, CACurrentMediaTime() - LGFirstControlCenterLayoutTime,
              (unsigned long)self.attempts);
    }
}
@end

static char LGAppLibraryWallpaperKey;
static char LGAppLibraryWallpaperOwnerKey;

static void LGStopAppLibraryWallpaper(UIView *card) {
    LGAppLibraryWallpaper *wallpaper = objc_getAssociatedObject(card, &LGAppLibraryWallpaperOwnerKey);
    if (!wallpaper) return;
    if (LGAppLibraryEdgeTestCard == card) {
        LGAppLibraryEdgeTestCard = nil;
        wallpaper.refractedImage = nil;
        wallpaper.refractionAttempted = NO;
    }
    [wallpaper.cards removeObject:card];
    objc_setAssociatedObject(card, &LGAppLibraryWallpaperOwnerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LGTrackAppLibraryWallpaper(UIView *card) {
    UIWindow *window = card.window;
    LGAppLibraryWallpaper *wallpaper = objc_getAssociatedObject(window, &LGAppLibraryWallpaperKey);
    if (!window) return;
    if (!wallpaper) {
        wallpaper = [LGAppLibraryWallpaper new];
        wallpaper.window = window;
        wallpaper.cards = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(window, &LGAppLibraryWallpaperKey, wallpaper, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (objc_getAssociatedObject(card, &LGAppLibraryWallpaperOwnerKey) != wallpaper) {
        LGStopAppLibraryWallpaper(card);
        [wallpaper.cards addObject:card];
        objc_setAssociatedObject(card, &LGAppLibraryWallpaperOwnerKey, wallpaper, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (LGMaterialIsInControlCenter(card)) {
            NSLog(@"[LiquidGlass16] CC diagnostic wallpaper tracking started cached=%d", wallpaper.image != nil);
        }
    }
    if (!wallpaper.displayLink) {
        wallpaper.attempts = 0;
        wallpaper.nextCapture = CACurrentMediaTime();
        wallpaper.displayLink = [CADisplayLink displayLinkWithTarget:wallpaper selector:@selector(update:)];
        [wallpaper.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}

static char LGAppLibrarySearchBackgroundKey;
static char LGAppLibrarySearchWidthKey;
static char LGAppLibrarySearchTransitionKey;
static const NSTimeInterval LGAppLibrarySearchResizeDelay = 0.32;
static const CGFloat LGAppLibrarySearchWidthTolerance = 0.5;

static void LGDetachAppLibrarySearchGlass(UIView *search) {
    UIView *background = objc_getAssociatedObject(search, &LGAppLibrarySearchBackgroundKey);
    if (!background) return;

    NSNumber *originalClip = objc_getAssociatedObject(background, &LGAppLibrarySearchOriginalClipKey);
    if (originalClip) {
        background.clipsToBounds = originalClip.boolValue;
        objc_setAssociatedObject(background, &LGAppLibrarySearchOriginalClipKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    LGStopAppLibraryWallpaper(background);
    LGRestoreAppLibraryCardFill(background);
    LGDetachSharedFolderMaterial(background);
    LGRemoveFolderGlass(background);
    objc_setAssociatedObject(search, &LGAppLibrarySearchBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LGResetAppLibrarySearchTransition(UIView *search) {
    objc_setAssociatedObject(search, &LGAppLibrarySearchTransitionKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(search, &LGAppLibrarySearchWidthKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL LGAppLibrarySearchIsResizing(UIView *search, UIView *background) {
    CGFloat width = CGRectGetWidth(background.bounds);
    if (width <= 0.0) return NO;

    NSNumber *previousWidth = objc_getAssociatedObject(search, &LGAppLibrarySearchWidthKey);
    BOOL widthChanged = previousWidth && fabs(previousWidth.doubleValue - width) > LGAppLibrarySearchWidthTolerance;
    if (!previousWidth || widthChanged) {
        objc_setAssociatedObject(search, &LGAppLibrarySearchWidthKey, @(width), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CALayer *presentation = background.layer.presentationLayer;
    BOOL presentationDiffers = presentation &&
        fabs(CGRectGetWidth(presentation.bounds) - width) > LGAppLibrarySearchWidthTolerance;
    id pending = objc_getAssociatedObject(search, &LGAppLibrarySearchTransitionKey);
    if (!widthChanged && (pending || !presentationDiffers)) return pending != nil;

    NSObject *token = [NSObject new];
    objc_setAssociatedObject(search, &LGAppLibrarySearchTransitionKey, token, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSTimeInterval delay = MAX(LGAppLibrarySearchResizeDelay, UIView.inheritedAnimationDuration);
    __weak UIView *weakSearch = search;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *field = weakSearch;
        if (!field || objc_getAssociatedObject(field, &LGAppLibrarySearchTransitionKey) != token) return;
        objc_setAssociatedObject(field, &LGAppLibrarySearchTransitionKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [field setNeedsLayout];
    });
    return YES;
}

%hook SBHSearchTextField

- (void)layoutSubviews {
    %orig;
    if (!LGSurfaceGlassShouldApply(self, LGLibrarySearchGlassEnabled) || !self.window) {
        LGDetachAppLibrarySearchGlass(self);
        LGResetAppLibrarySearchTransition(self);
        return;
    }

    UIView *background = LGViewFromIvar(self, "_backgroundView");
    if (objc_getAssociatedObject(self, &LGAppLibrarySearchBackgroundKey) != background) {
        LGDetachAppLibrarySearchGlass(self);
    }
    BOOL resizing = LGAppLibrarySearchIsResizing(self, background);
    CGFloat halfHeight = CGRectGetHeight(background.bounds) * 0.5;
    CGFloat nativeRadius = background.layer.cornerRadius ?: self.layer.cornerRadius;
    const CGFloat fallbackRadius = 16.0;
    CGFloat radius = MIN(halfHeight, nativeRadius > 0.0 ? nativeRadius : fallbackRadius);
    if (background && background != self && !background.hidden && !CGRectIsEmpty(background.bounds) &&
        [background isDescendantOfView:self] &&
        LGApplySharedFolderMaterial(background, radius, LGCurrentGlassLevel, LGFolderSurfacePanel, NO)) {
        LGSurfaceGlassShouldApply(self, NO);
        objc_setAssociatedObject(self, &LGAppLibrarySearchBackgroundKey, background, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!objc_getAssociatedObject(background, &LGAppLibrarySearchOriginalClipKey)) {
            objc_setAssociatedObject(background, &LGAppLibrarySearchOriginalClipKey,
                                     @(background.clipsToBounds), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        background.clipsToBounds = YES;
        LGReduceAppLibraryCardFill(background);
        LGGlassView *material = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
        if (resizing) LGSyncAnimatedGlassBounds(background, material);
        LGTrackAppLibraryWallpaper(background);
        static dispatch_once_t firstSearchMaterial;
        dispatch_once(&firstSearchMaterial, ^{
            os_log(OS_LOG_DEFAULT, "[LiquidGlass16] App Library search shape native=%.1f glass=%.1f",
                   nativeRadius, radius);
        });
    } else {
        LGDetachAppLibrarySearchGlass(self);
        if (resizing) {
            LGSurfaceGlassShouldApply(self, NO);
        } else {
            LGStyleWallpaperMaterial(self, background, halfHeight, YES, LGHostIdentifierAppLibSearch);
        }
    }
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        LGDetachAppLibrarySearchGlass(self);
        LGResetAppLibrarySearchTransition(self);
        LGSurfaceGlassShouldApply(self, NO);
    }
}

%end

%hook SBHLibraryCategoryPodBackgroundView

- (void)layoutSubviews {
    %orig;
    BOOL enabled = LGSurfaceGlassShouldApply(self, LGLibraryCategoriesGlassEnabled);
    if (!enabled || !self.window || self.hidden || CGRectIsEmpty(self.bounds)) {
        if (self.window) {
            LGLogAppLibraryCategory(self, enabled ? @"card hidden or empty" : @"category glass disabled");
        }
        LGStopAppLibraryWallpaper(self);
        LGRestoreAppLibraryCardFill(self);
        LGRestoreSingleNativeMaterialFilter(self);
        LGDetachSharedFolderMaterial(self);
        LGRemoveFolderGlass(self);
        return;
    }

    CGFloat radius = self.layer.cornerRadius ?: LGAppLibraryCategoryFallbackRadius;
    NSString *failure = nil;
    // The category scrolls over a stationary backdrop.
    if (LGApplySharedFolderMaterial(self, radius, LGCurrentGlassLevel, LGFolderSurfacePanel, NO, &failure)) {
        LGLogAppLibraryCategory(self, @"folder material selected, live backdrop attached");
        // This view sits behind the category's miniature icons.
        LGRemoveLiveBackdrop(objc_getAssociatedObject(self, &LGMaterialLayerKey));
        LGRemoveMaterial(self);
        objc_setAssociatedObject(self, &LGMaterialWallpaperKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        LGSuppressSingleNativeMaterialFilter(self);
        LGTrackAppLibraryWallpaper(self);
        if (objc_getAssociatedObject(self, &LGSingleNativeMaterialFilterKey)) {
            LGReduceAppLibraryCardFill(self);
        } else {
            LGRestoreAppLibraryCardFill(self);
        }
    } else {
        LGStopAppLibraryWallpaper(self);
        LGRestoreAppLibraryCardFill(self);
        LGRestoreSingleNativeMaterialFilter(self);
        LGLogAppLibraryCategory(self, [NSString stringWithFormat:@"fallback path: %@", failure]);
        LGRemoveFolderGlass(self);
        if (LGLiveRendererVersion < LGRendererDockAndFoldersVersion) {
            LGSurfaceGlassShouldApply(self, NO);
            return;
        }
        LGStyleSpringBoardMaterial(self, self, radius, LGCurrentGlassLevel > 0.0);
        LGUpdateSystemBackdrop(self, LGHostIdentifierAppLibrary);
    }
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        static dispatch_once_t firstCard;
        dispatch_once(&firstCard, ^{
            os_log(OS_LOG_DEFAULT, "[LiquidGlass16] App Library probe: first category card entered a window");
        });
        [self setNeedsLayout];
    } else {
        LGStopAppLibraryWallpaper(self);
        LGRestoreAppLibraryCardFill(self);
        LGRestoreSingleNativeMaterialFilter(self);
        LGDetachSharedFolderMaterial(self);
        LGRemoveFolderGlass(self);
        LGSurfaceGlassShouldApply(self, NO);
    }
}

%end

static void LGUpdateLockScreenQuickActionGlass(UIView *button);

%hook CSQuickActionsButton

- (void)layoutSubviews {
    %orig;
    LGUpdateLockScreenQuickActionGlass(self);
}

%end

static void LGUpdateNotificationGlass(UIView *owner, UIView *background, CGFloat radius);

@protocol LGNotificationStackReading
- (BOOL)isHiddenBelowStack;
@end

static BOOL LGNotificationIsRearCard(UIView *view) {
    Class listClass = NSClassFromString(@"NCNotificationListView");
    Class cellClass = NSClassFromString(@"NCNotificationListCell");
    for (UIView *node = view.superview; node; node = node.superview) {
        if ([node isKindOfClass:listClass] && [node respondsToSelector:@selector(isHiddenBelowStack)] &&
            [(id<LGNotificationStackReading>)node isHiddenBelowStack]) return YES;
        if ([node isKindOfClass:cellClass] && node.transform.a > 0.0 && node.transform.a < 0.995) return YES;
    }
    return NO;
}

@interface LGNotificationStackMask : NSObject
@property (nonatomic) float originalOpacity;
@property (nonatomic) BOOL suppressed;
@property (nonatomic, strong) CAShapeLayer *trail;
@end
@implementation LGNotificationStackMask
@end
static char LGNotificationStackMaskKey;

static BOOL LGNotificationHasCollapsedGroup(UIView *view) {
    Class listClass = NSClassFromString(@"NCNotificationListView");
    for (UIView *node = view.superview; node; node = node.superview) {
        if (![node isKindOfClass:listClass]) continue;
        Ivar grouped = class_getInstanceVariable(node.class, "_grouped");
        if (!grouped || strcmp(ivar_getTypeEncoding(grouped), @encode(BOOL))) continue;
        BOOL value = NO;
        memcpy(&value, (const uint8_t *)(__bridge const void *)node + ivar_getOffset(grouped), sizeof(value));
        if (value) return YES;
    }
    return NO;
}

static void LGUpdateNotificationStackMask(UIView *view) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(view);
    BOOL enabled = LGCurrentGlassLevel > 0.0 && !UIAccessibilityIsReduceTransparencyEnabled();
    BOOL rear = enabled && LGNotificationIsRearCard(view);
    LGNotificationStackMask *state = objc_getAssociatedObject(view, &LGNotificationStackMaskKey);
    if (!state && enabled) {
        state = [LGNotificationStackMask new];
        objc_setAssociatedObject(view, &LGNotificationStackMaskKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (rear) {
        if (!state.suppressed) state.originalOpacity = view.layer.opacity;
        view.layer.opacity = 0.0;
        state.suppressed = YES;
    } else if (state.suppressed) {
        if (view.layer.opacity == 0.0) view.layer.opacity = state.originalOpacity;
        state.suppressed = NO;
    }
    BOOL trail = enabled && !rear && LGNotificationHasCollapsedGroup(view);
    if (trail) {
        if (!state.trail) {
            state.trail = [CAShapeLayer layer];
            state.trail.fillColor = UIColor.clearColor.CGColor;
            state.trail.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.36].CGColor;
            state.trail.lineWidth = 0.75;
            [view.layer addSublayer:state.trail];
        }
        CGFloat width = CGRectGetWidth(view.bounds);
        CGFloat height = CGRectGetHeight(view.bounds);
        if (!state.trail.path || !CGRectEqualToRect(state.trail.frame, view.bounds)) {
            state.trail.frame = view.bounds;
            state.trail.path = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(12.0, height + 2.0,
                MAX(0.0, width - 24.0), 4.0) cornerRadius:2.0].CGPath;
        }
    }
    state.trail.hidden = !trail;
    [CATransaction commit];
}

static void LGRefreshNotificationStackMasks(UIView *root, NSUInteger depth) {
    if ([root isKindOfClass:NSClassFromString(@"NCNotificationShortLookView")]) {
        LGUpdateNotificationStackMask(root);
        [root setNeedsLayout];
        return;
    }
    if (depth) for (UIView *child in root.subviews) LGRefreshNotificationStackMasks(child, depth - 1);
}

@interface NCNotificationListView : UIScrollView @end
%hook NCNotificationListView
- (void)setHiddenBelowStack:(BOOL)hidden {
    %orig;
    LGRefreshNotificationStackMasks(self, 8);
}
- (void)_updateStackedViewsForGrouping:(BOOL)grouping {
    %orig;
    LGRefreshNotificationStackMasks(self, 8);
}
%end

%hook NCNotificationShortLookView

- (void)layoutSubviews {
    %orig;
    LGUpdateNotificationStackMask(self);
    UIView *platter = LGViewFromIvar(self, "_platterView");
    UIView *background = LGViewFromIvar(platter, "_backgroundView");
    CGFloat radius = background.layer.cornerRadius ?: 24.0;
    LGUpdateNotificationGlass(self, background, radius);
}

- (void)didMoveToWindow {
    %orig;
    LGUpdateNotificationStackMask(self);
    if (self.window) [self setNeedsLayout];
}

- (void)configureStackDimmingForTransform:(CGAffineTransform)transform {
    %orig;
    LGUpdateNotificationStackMask(self);
}

%end

static char LGControlCenterSteppedModuleBackgroundKey;
static char LGControlCenterDiagnosticStateKey;

static void LGLogControlCenterDiagnostic(UIView *view, NSString *state) {
    if (!view || [objc_getAssociatedObject(view, &LGControlCenterDiagnosticStateKey) isEqualToString:state]) return;
    objc_setAssociatedObject(view, &LGControlCenterDiagnosticStateKey, state, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSLog(@"[LiquidGlass16] CC diagnostic %@ %@", NSStringFromClass(view.class), state);
}

static void LGLogSteppedGeometry(UIView *button, UIView *background, LGGlassView *glass) {
    __weak UIView *weakButton = button;
    __weak UIView *weakBackground = background;
    __weak LGGlassView *weakGlass = glass;
    for (NSNumber *delay in @[@0.0, @0.12, @0.30]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *b = weakButton;
            UIView *bg = weakBackground;
            LGGlassView *g = weakGlass;
            if (!b.window || !bg || !g) return;
            UIView *slider = nil;
            Class sliderClass = NSClassFromString(@"CCUISteppedSliderView");
            for (UIView *child in b.superview.subviews) {
                if ([child isKindOfClass:sliderClass]) { slider = child; break; }
            }
            CALayer *bp = bg.layer.presentationLayer ?: bg.layer;
            CALayer *gp = g.layer.presentationLayer ?: g.layer;
            CALayer *sp = slider.layer.presentationLayer ?: slider.layer;
            NSLog(@"[LiquidGlass16] CC geometry t=%.2f bg=%@ glass=%@ slider=%@ sliderHidden=%d",
                  delay.doubleValue, NSStringFromCGRect(bp.bounds), NSStringFromCGRect(gp.frame),
                  NSStringFromCGRect(sp.frame), slider.hidden);
        });
    }
}

static BOOL LGControlCenterSteppedSliderIsFlashlight(UIView *slider) {
    Class flashlightClass = NSClassFromString(@"CCUIFlashlightModuleViewController");
    for (UIResponder *responder = slider; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:flashlightClass]) return YES;
    }
    return NO;
}

static UIView *LGControlCenterSteppedModuleMaterial(UIView *button, BOOL *expanded, BOOL *flashlight) {
    // The device hierarchy places the button and the stepped level slider side by side.
    UIView *content = button.superview;
    Class steppedSliderClass = NSClassFromString(@"CCUISteppedSliderView");
    UIView *steppedSlider = nil;
    for (UIView *child in content.subviews) {
        if ([child isKindOfClass:steppedSliderClass]) {
            steppedSlider = child;
            break;
        }
    }
    if (!steppedSlider) return nil;

    UIView *container = content.superview;
    if (![container isKindOfClass:NSClassFromString(@"CCUIContentModuleContentContainerView")]) return nil;
    UIView *background = LGViewFromIvar(container, "_moduleMaterialView");
    if (![background isKindOfClass:NSClassFromString(@"MTMaterialView")]) {
        for (UIView *child in container.subviews) {
            if ([child isKindOfClass:NSClassFromString(@"MTMaterialView")]) {
                background = child;
                break;
            }
        }
    }
    if (![background isKindOfClass:NSClassFromString(@"MTMaterialView")] || background.superview != container) return nil;

    CGSize size = background.bounds.size;
    CGSize containerSize = container.bounds.size;
    CGSize windowSize = button.window.bounds.size;
    CGFloat compactLimit = MIN(windowSize.width, windowSize.height) * 0.28;
    BOOL compact = size.width <= compactLimit && size.height <= compactLimit &&
        containerSize.width <= compactLimit && containerSize.height <= compactLimit &&
        fabs(size.width - size.height) <= 2.0 && (steppedSlider.hidden || steppedSlider.alpha <= 0.01);
    *expanded = !compact;
    *flashlight = LGControlCenterSteppedSliderIsFlashlight(steppedSlider);
    return background;
}

static void LGDetachControlCenterSteppedModuleGlass(UIView *button) {
    UIView *background = objc_getAssociatedObject(button, &LGControlCenterSteppedModuleBackgroundKey);
    if (!background) return;

    LGLogControlCenterDiagnostic(button, @"stepped detached");
    LGRemoveMaterial(background);

    LGStopAppLibraryWallpaper(background);
    LGRestoreAppLibraryCardFill(background);
    LGRestoreSingleNativeMaterialFilter(background);
    LGDetachSharedFolderMaterial(background);
    LGRemoveFolderGlass(background);
    objc_setAssociatedObject(button, &LGControlCenterSteppedModuleBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LGApplyControlCenterStartupRim(UIView *background, CGFloat radius) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(background);
    if (LGCurrentGlassLevel <= 0.0 || UIAccessibilityIsReduceTransparencyEnabled()) {
        LGRemoveMaterial(background);
        return;
    }
    // Keep the native backdrop and add the glass edge while the live renderer is unavailable.
    LGApplyMaterial(background, background, radius, LGCurrentGlassLevel, YES);
}

static void LGUpdateControlCenterSteppedModuleGlass(UIView *button) {
    // A module can briefly leave its window while Control Center reparents it.
    // didMoveToWindow performs delayed cleanup if it does not come back.
    if (!button.window) return;
    BOOL expanded = NO;
    BOOL flashlight = NO;
    UIView *background = button.window ? LGControlCenterSteppedModuleMaterial(button, &expanded, &flashlight) : nil;
    if (objc_getAssociatedObject(button, &LGControlCenterSteppedModuleBackgroundKey) != background) {
        LGDetachControlCenterSteppedModuleGlass(button);
    }
    if (!background) {
        LGDetachControlCenterSteppedModuleGlass(button);
        return;
    }
    // Hidden and zero-sized states can be transient during expansion/collapse.
    // Keep the installed material so it does not disappear and fade in again.
    if (background.hidden || background.alpha < 0.01 || CGRectIsEmpty(background.bounds)) {
        LGLogControlCenterDiagnostic(button, @"stepped temporarily hidden or empty");
        return;
    }
    [LGGlassViews addObject:button];

    CGFloat shortSide = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds));
    // The expanded radius can outlast the resize. Keep the glass on the tile's corner curve throughout.
    CGFloat maximumRadius = shortSide * LGControlCenterRoundedTileCornerRatio;
    CGFloat radius = background.layer.cornerRadius > 0.0 ? MIN(maximumRadius, background.layer.cornerRadius) : maximumRadius;
    if (!LGApplySharedFolderMaterial(background, radius, LGCurrentGlassLevel, LGFolderSurfacePanel, NO)) {
        LGDetachControlCenterSteppedModuleGlass(button);
        LGApplyControlCenterStartupRim(background, radius);
        objc_setAssociatedObject(button, &LGControlCenterSteppedModuleBackgroundKey, background, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    LGRemoveMaterial(background);
    // The native module already animates its shadow. Avoid a second shadow path.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    glass.layer.shadowOpacity = 0.0;
    glass.suppressWallpaperRevealAnimation = YES;
    [CATransaction commit];
    LGSuppressSingleNativeMaterialFilter(background);
    LGReduceAppLibraryCardFill(background);
    LGTrackAppLibraryWallpaper(background);
    NSString *state = expanded ? @"stepped expanded glass attached" : @"stepped compact glass attached";
    if (![objc_getAssociatedObject(button, &LGControlCenterDiagnosticStateKey) isEqualToString:state]) {
        LGLogSteppedGeometry(button, background, glass);
    }
    LGLogControlCenterDiagnostic(button, state);
    if (!objc_getAssociatedObject(button, &LGControlCenterSteppedModuleBackgroundKey)) {
        objc_setAssociatedObject(button, &LGControlCenterSteppedModuleBackgroundKey, background, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (expanded) {
        static dispatch_once_t firstExpandedSlider;
        dispatch_once(&firstExpandedSlider, ^{
            os_log(OS_LOG_DEFAULT, "[LiquidGlass16] Control Center expanded stepped slider: folder glass attached");
        });
    }
}

%hook CCUIButtonModuleView

- (void)layoutSubviews {
    %orig;
    LGTrackControlCenterShadeFromView(self);
    LGUpdateControlCenterSteppedModuleGlass(self);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        __weak UIView *weakButton = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *button = weakButton;
            if (button && !button.window) {
                LGDetachControlCenterSteppedModuleGlass(button);
            }
        });
    }
}

%end

static void LGUpdateControlCenterModuleGlass(UIView *container);

// A module's material can enter the window after its container's first layout.
// Coalesce a parent refresh when that happens, without styling unrelated materials.
@interface CCUIContentModuleContentContainer : UIView @end

static BOOL LGIsControlCenterContentContainer(UIView *view) {
    return [view isKindOfClass:NSClassFromString(@"CCUIContentModuleContentContainerView")] ||
           [view isMemberOfClass:NSClassFromString(@"CCUIContentModuleContentContainer")];
}

static char LGControlCenterMaterialRefreshPendingKey;
static void LGScheduleControlCenterMaterialRefresh(UIView *material) {
    UIView *container = material.superview;
    while (container && !LGIsControlCenterContentContainer(container)) container = container.superview;
    if (!material.window || !LGIsControlCenterContentContainer(container) ||
        objc_getAssociatedObject(container, &LGControlCenterMaterialRefreshPendingKey)) return;
    objc_setAssociatedObject(container, &LGControlCenterMaterialRefreshPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakContainer = container;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *target = weakContainer;
        if (!target) return;
        objc_setAssociatedObject(target, &LGControlCenterMaterialRefreshPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (target.window) [target setNeedsLayout];
    });
}

%hook MTMaterialView

- (void)didMoveToWindow {
    %orig;
    if (self.window && LGInstallControlCenterSliderHooks()) {
        // Retry layout once the lazily loaded slider class has its hook.
        Class sliderClass = NSClassFromString(@"CCUIContinuousSliderView");
        for (UIView *view = self.superview; view; view = view.superview) {
            if ([view isKindOfClass:sliderClass]) {
                [view setNeedsLayout];
                break;
            }
        }
    }
    LGScheduleControlCenterMaterialRefresh(self);
}

- (void)setHidden:(BOOL)hidden {
    BOOL becameVisible = self.hidden && !hidden;
    %orig;
    LGGlassView *glass = objc_getAssociatedObject(self, &SharedFolderMaterialKey);
    if (glass.superview && glass.superview == self.superview) glass.hidden = hidden;
    if (becameVisible) LGScheduleControlCenterMaterialRefresh(self);
}


%end

%hook CCUIContentModuleContentContainerView

- (void)layoutSubviews {
    %orig;
    if (!self.window) return;
    if (!LGFirstControlCenterLayoutTime) {
        LGFirstControlCenterLayoutTime = CACurrentMediaTime();
        NSLog(@"[LiquidGlass16] CC startup first module layout renderer=%llu",
              (unsigned long long)LGLiveRendererVersion);
    }
    Class buttonClass = NSClassFromString(@"CCUIButtonModuleView");
    BOOL hasSteppedModule = NO;
    Class steppedClass = NSClassFromString(@"CCUISteppedSliderView");
    for (UIView *content in self.subviews) {
        BOOL hasSlider = NO;
        UIView *button = nil;
        for (UIView *child in content.subviews) {
            if ([child isKindOfClass:buttonClass]) button = child;
            if ([child isKindOfClass:steppedClass]) hasSlider = YES;
        }
        if (button && hasSlider) {
            hasSteppedModule = YES;
            LGUpdateControlCenterSteppedModuleGlass(button);
        }
    }
    if (!hasSteppedModule) LGUpdateControlCenterModuleGlass(self);
}

- (void)didMoveToWindow {
    %orig;
    if (!self.window) {
        __weak UIView *weakContainer = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *container = weakContainer;
            if (container && !container.window) LGUpdateControlCenterModuleGlass(container);
        });
        return;
    }
    [self setNeedsLayout];
    __weak UIView *weakContainer = self;
    for (NSNumber *delay in @[@0.15, @0.45]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *container = weakContainer;
            if (container.window) [container setNeedsLayout];
        });
    }
}

%end

%hook CCUIContentModuleContentContainer

- (void)layoutSubviews {
    %orig;
    if ([self isMemberOfClass:NSClassFromString(@"CCUIContentModuleContentContainer")] &&
        self.window && LGMaterialIsInControlCenter(self)) {
        LGUpdateControlCenterModuleGlass(self);
    }
}

- (void)didMoveToWindow {
    %orig;
    if (![self isMemberOfClass:NSClassFromString(@"CCUIContentModuleContentContainer")]) return;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        __weak UIView *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            UIView *container = weakSelf;
            if (container && !container.window) LGUpdateControlCenterModuleGlass(container);
        });
    }
}

%end

static char LGControlCenterModuleGlassKey;

static UIView *LGControlCenterModuleBackground(UIView *container) {
    CGSize size = container.bounds.size;
    BOOL tallCard = size.width >= 220.0 && size.height > size.width * 1.2;
    CGFloat minimumHeight = tallCard ? size.height * 0.85 : 0.0;
    UIView *background = LGViewFromIvar(container, "_moduleMaterialView");
    if (![background isKindOfClass:NSClassFromString(@"MTMaterialView")] ||
        CGRectGetHeight(background.bounds) < minimumHeight) {
        background = nil;
        for (UIView *child in container.subviews) {
            if ([child isKindOfClass:NSClassFromString(@"MTMaterialView")] &&
                CGRectGetHeight(child.bounds) >= minimumHeight) {
                background = child;
                break;
            }
        }
    }

    if (![background isDescendantOfView:container]) {
        // Media and Focus can put their backdrop inside the module's content view.
        CGSize reference = CGSizeMake(size.width, tallCard ? minimumHeight / 0.65 : size.height);
        background = LGMaterialBackground(container, reference, 4);
    }

    return background;
}

static void LGUpdateControlCenterModuleGlass(UIView *container) {
    UIView *background = LGControlCenterModuleBackground(container);
    UIView *previous = objc_getAssociatedObject(container, &LGControlCenterModuleGlassKey);
    // This module callback is also available when MTMaterialView or the media
    // classes were loaded too late for the constructor's default hook group.
    if (LGInstallControlCenterSliderHooks()) {
        Class sliderClass = NSClassFromString(@"CCUIContinuousSliderView");
        for (UIView *surface in @[background ?: container, previous ?: container]) {
            for (UIView *view = surface; view; view = view.superview) {
                if ([view isKindOfClass:sliderClass]) {
                    [view setNeedsLayout];
                    break;
                }
            }
        }
    }
    BOOL attached = container.window && [background isDescendantOfView:container];
    BOOL valid = attached && !background.hidden && background.alpha > 0.01 && !CGRectIsEmpty(background.bounds);
    CGSize windowSize = container.window.bounds.size;
    CGSize size = background.bounds.size;
    if (size.width >= windowSize.width * 0.9 && size.height >= windowSize.height * 0.9) valid = NO;
    if (previous && (previous != background || !attached)) {
        LGGlassView *glass = objc_getAssociatedObject(previous, &SharedFolderMaterialKey);
        BOOL sliderOwnsGlass = [objc_getAssociatedObject(previous, &LGControlCenterSliderTrackKey) boolValue] &&
            previous.window && glass.superview;
        LGLogControlCenterDiagnostic(container, sliderOwnsGlass ? @"module handed glass to slider236" : @"module detached");
        // Volume reparents its track during expansion. The old module must not
        // tear down the same material after the slider has taken ownership.
        if (!sliderOwnsGlass) {
            LGRemoveMaterial(previous);
            LGStopAppLibraryWallpaper(previous);
            LGRestoreAppLibraryCardFill(previous);
            LGRestoreSingleNativeMaterialFilter(previous);
            LGDetachSharedFolderMaterial(previous);
            LGRemoveFolderGlass(previous);
        }
        objc_setAssociatedObject(container, &LGControlCenterModuleGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!valid) {
        LGLogControlCenterDiagnostic(container, attached ? @"module temporarily hidden or empty" : @"module background unavailable");
        return;
    }

    // Include modules whose first attempt precedes renderer readiness.
    [LGGlassViews addObject:container];
    CGFloat shortSide = MIN(size.width, size.height);
    CGFloat radius = background.layer.cornerRadius > 0.0
        ? MIN(shortSide * 0.5, background.layer.cornerRadius) : shortSide * LGControlCenterRoundedTileCornerRatio;
    if (LGApplySharedFolderMaterial(background, radius, LGCurrentGlassLevel, LGFolderSurfacePanel, NO)) {
        objc_setAssociatedObject(background, &LGControlCenterSliderTrackKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        LGRemoveMaterial(background);
        LGSuppressSingleNativeMaterialFilter(background);
        LGReduceAppLibraryCardFill(background);
        LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
        glass.suppressWallpaperRevealAnimation = YES;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        glass.layer.shadowOpacity = 0.0;
        [CATransaction commit];
        LGTrackAppLibraryWallpaper(background);
        LGLogControlCenterDiagnostic(container, @"module glass attached");
        objc_setAssociatedObject(container, &LGControlCenterModuleGlassKey, background, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        LGLogControlCenterDiagnostic(container, @"module glass setup failed");
        LGStopAppLibraryWallpaper(background);
        LGRestoreAppLibraryCardFill(background);
        LGRestoreSingleNativeMaterialFilter(background);
        LGDetachSharedFolderMaterial(background);
        LGRemoveFolderGlass(background);
        LGApplyControlCenterStartupRim(background, radius);
        objc_setAssociatedObject(container, &LGControlCenterModuleGlassKey, background, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

%hook NCExpandedPlatterView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_backgroundView") ?: LGMaterialBackground(self, self.bounds.size, 2);
    LGUpdateNotificationGlass(self, background, background.layer.cornerRadius ?: 24.0);
}

%end

// These views own the expanded Focus rows and continuous slider tracks on iOS 16.
@interface FCUIActivityControl : UIControl @end
@interface FCUIActivityControlMenuItemView : UIView @end
@interface CCUIContinuousSliderView : UIControl @end

static char LGExpandedControlCenterGlassKey;
static char LGControlCenterSliderPlateDiagnosticKey;

static void LGUpdateExpandedControlCenterGlass(UIView *owner, UIView *background, CGFloat radius, BOOL replaceNativeFilter = NO, BOOL sliderTrack = NO, BOOL controlCenterOnly = YES) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(owner);
    UIView *previous = objc_getAssociatedObject(owner, &LGExpandedControlCenterGlassKey);
    BOOL eligible = LGCurrentGlassLevel > 0.0 && !UIAccessibilityIsReduceTransparencyEnabled() &&
        owner.window && (!controlCenterOnly || LGMaterialIsInControlCenter(owner)) &&
        [background isDescendantOfView:owner] && !CGRectIsEmpty(background.bounds);
    if (previous && (!eligible || previous != background)) {
        objc_setAssociatedObject(previous, &LGControlCenterSliderTrackKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        LGRemoveMaterial(previous);
        LGRestoreSingleNativeMaterialFilter(previous);
        LGRestoreAppLibraryCardFill(previous);
        LGStopAppLibraryWallpaper(previous);
        LGDetachSharedFolderMaterial(previous);
        LGRemoveFolderGlass(previous);
    }
    objc_setAssociatedObject(owner, &LGExpandedControlCenterGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!eligible) return;
    [LGGlassViews addObject:owner];
    // Keep the lens outside MTMaterialView's native compositing, like the
    // brightness module plate. Its separate value clipping view stays above it.
    UIView *valueClip = nil;
    if (sliderTrack) {
        for (UIView *view = owner; view; view = view.superview) {
            valueClip = LGViewFromIvar(view, "_valueIndicatorClippingView");
            if (valueClip) break;
        }
    }
    BOOL besideNative = replaceNativeFilter && (!sliderTrack || !valueClip ||
        ![valueClip isDescendantOfView:background]);
    objc_setAssociatedObject(background, &LGControlCenterSliderTrackKey, @(sliderTrack), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!LGApplySharedFolderMaterial(background, radius, LGCurrentGlassLevel, LGFolderSurfacePanel,
                                     NO, nullptr, besideNative)) {
        LGRestoreSingleNativeMaterialFilter(background);
        LGRestoreAppLibraryCardFill(background);
        LGStopAppLibraryWallpaper(background);
        LGRemoveFolderGlass(background);
        LGApplyControlCenterStartupRim(background, radius);
        objc_setAssociatedObject(owner, &LGExpandedControlCenterGlassKey, background, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    LGRemoveMaterial(background);
    if (replaceNativeFilter) LGSuppressSingleNativeMaterialFilter(background, sliderTrack);
    if (replaceNativeFilter || sliderTrack) LGReduceAppLibraryCardFill(background);
    LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    glass.hidden = background.hidden;
    glass.autoresizingMask = sliderTrack && !besideNative
        ? UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight : UIViewAutoresizingNone;
    glass.suppressWallpaperRevealAnimation = YES;
    [glass updateRimIntensity:sliderTrack ? LGFolderRimIntensity : 0.48];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    glass.layer.shadowOpacity = 0.0;
    glass.layer.zPosition = 0.0;
    [CATransaction commit];
    UIView *glassParent = glass.superview;
    if (sliderTrack && valueClip && glassParent && [valueClip isDescendantOfView:glassParent]) {
        UIView *fillBranch = valueClip;
        while (fillBranch.superview && fillBranch.superview != glassParent) fillBranch = fillBranch.superview;
        if (fillBranch.superview == glassParent && fillBranch != background && fillBranch != glass) {
            [glassParent insertSubview:glass belowSubview:fillBranch];
        } else if (glassParent == background && fillBranch != glass) {
            [glassParent insertSubview:glass belowSubview:fillBranch];
        }
    }
    if (sliderTrack) {
        NSString *diagnostic = [NSString stringWithFormat:@"slider plate233 background=%@ parent=%@ sibling=%d valueClip=%@",
            NSStringFromClass(background.class), NSStringFromClass(glass.superview.class), besideNative,
            valueClip ? NSStringFromClass(valueClip.class) : @"missing"];
        if (![objc_getAssociatedObject(owner, &LGControlCenterSliderPlateDiagnosticKey) isEqualToString:diagnostic]) {
            objc_setAssociatedObject(owner, &LGControlCenterSliderPlateDiagnosticKey, diagnostic, OBJC_ASSOCIATION_COPY_NONATOMIC);
            NSLog(@"[LiquidGlass16] CC diagnostic %@ %@", NSStringFromClass(owner.class), diagnostic);
        }
    }
    objc_setAssociatedObject(owner, &LGExpandedControlCenterGlassKey, background, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    LGTrackAppLibraryWallpaper(background);
}

@interface LGNotificationWallpaper : NSObject
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, weak) UIWindow *window;
@property (nonatomic) CGRect sampledRect;
@property (nonatomic) CFTimeInterval capturedAt;
@end
@implementation LGNotificationWallpaper
@end

@interface LGNotificationLayoutCache : NSObject
@property (nonatomic, weak) UIView *background;
@property (nonatomic, weak) UIWindow *window;
@property (nonatomic) CGRect bounds;
@property (nonatomic) CGFloat radius;
@property (nonatomic) CGFloat level;
@property (nonatomic) CGFloat tint;
@property (nonatomic) uint64_t rendererVersion;
@property (nonatomic) UIUserInterfaceStyle style;
@end
@implementation LGNotificationLayoutCache
@end
static char LGNotificationLayoutCacheKey;

static char LGNotificationWallpaperKey;

static void LGUpdateNotificationGlass(UIView *owner, UIView *background, CGFloat radius) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(owner);
    const CGFloat LGGlassTintAmount = LGMaterialTintForView(owner);
    LGNotificationLayoutCache *cache = objc_getAssociatedObject(owner, &LGNotificationLayoutCacheKey);
    LGGlassView *existing = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    LGFolderGlass *nativeState = objc_getAssociatedObject(background, &FolderGlassKey);
    BOOL rear = LGNotificationIsRearCard(owner);
    BOOL enabled = LGCurrentGlassLevel > 0.0 && !UIAccessibilityIsReduceTransparencyEnabled();
    // Parent transforms carry the entire notification during a shade swipe.
    // An unchanged card needs no material setup, filter changes or wallpaper work.
    if (!rear && enabled && owner.window && !background.hidden &&
        cache.background == background && cache.window == owner.window &&
        CGRectEqualToRect(cache.bounds, background.bounds) && cache.radius == radius &&
        cache.level == LGCurrentGlassLevel && cache.tint == LGGlassTintAmount &&
        cache.rendererVersion == LGLiveRendererVersion && cache.style == owner.traitCollection.userInterfaceStyle &&
        existing.superview == background.superview &&
        CGRectEqualToRect(existing.frame, [background convertRect:background.bounds toView:background.superview]) &&
        (!nativeState.nativeBlurLayer || nativeState.nativeBlurLayer.opacity == nativeState.appliedBlurOpacity)) return;
    if (cache) cache.background = nil;
    // Remove the previous banner/notification material before adding the shared lens.
    LGRemoveLiveBackdrop(objc_getAssociatedObject(owner, &LGMaterialLayerKey));
    LGRemoveMaterial(owner);
    objc_setAssociatedObject(owner, &LGMaterialWallpaperKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (LGNotificationIsRearCard(owner)) {
        LGUpdateExpandedControlCenterGlass(owner, nil, 0.0, YES, NO, NO);
        return;
    }
    LGUpdateExpandedControlCenterGlass(owner, background, radius, YES, NO, NO);
    LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    if (!glass.superview) return;
    LGStopAppLibraryWallpaper(background);
    [glass updateRimIntensity:LGFolderRimIntensity];
    [glass updateBackdropLuma:0.50 tintStrength:LGGlassTintAmount];
    BOOL cover = LGMaterialIsOnCoverSheet(owner);
    // The verified native notification background has three filters. Keep its
    // blur at the same reduced strength as a folder, outside the sibling lens.
    LGFolderGlass *state = objc_getAssociatedObject(background, &FolderGlassKey);
    if (state) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (state.nativeBlurLayer != background.layer) {
            LGRestoreFolderBlur(state);
            state.nativeBlurLayer = background.layer;
            state.nativeBlurOpacity = background.layer.opacity;
        } else if (background.layer.opacity != state.appliedBlurOpacity) {
            state.nativeBlurOpacity = background.layer.opacity;
        }
        state.appliedBlurOpacity = state.nativeBlurOpacity * (cover ? (1.0 - LGFolderNativeBlurReduction * LGCurrentGlassLevel) : 1.0);
        background.layer.opacity = state.appliedBlurOpacity;
        [CATransaction commit];
    }
    if (!cache) {
        cache = [LGNotificationLayoutCache new];
        objc_setAssociatedObject(owner, &LGNotificationLayoutCacheKey, cache, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    cache.background = background;
    cache.window = owner.window;
    cache.bounds = background.bounds;
    cache.radius = radius;
    cache.level = LGCurrentGlassLevel;
    cache.tint = LGGlassTintAmount;
    cache.rendererVersion = LGLiveRendererVersion;
    cache.style = owner.traitCollection.userInterfaceStyle;
    CALayer *liveBackdrop = objc_getAssociatedObject(glass.opticalOverlayAnchor.superlayer, &LGBackdropLayerKey);
    if (!cover) {
        // A full-center lens reintroduces sharp app text over the native blur.
        // Refract only the border; the center retains the system's frosted plate.
        CGRect bounds = liveBackdrop.bounds;
        CGFloat inset = MIN(4.0, MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds)) * 0.15);
        if (liveBackdrop && inset > 0.0) {
            UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:radius];
            [path appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, inset, inset) cornerRadius:MAX(0.0, radius - inset)]];
            CAShapeLayer *border = [CAShapeLayer layer];
            border.frame = bounds;
            border.path = path.CGPath;
            border.fillRule = kCAFillRuleEvenOdd;
            liveBackdrop.mask = border;
        }
        [glass setWallpaperCoreImage:nil];
        return;
    }
    liveBackdrop.mask = nil;
    LGNotificationWallpaper *wallpaper = objc_getAssociatedObject(background, &LGNotificationWallpaperKey);
    if (!wallpaper) {
        wallpaper = [LGNotificationWallpaper new];
        objc_setAssociatedObject(background, &LGNotificationWallpaperKey, wallpaper, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGRect rect = CGRectIntegral([background convertRect:background.bounds toView:background.window]);
    BOOL changed = wallpaper.window != background.window || !CGSizeEqualToSize(rect.size, wallpaper.sampledRect.size);
    if ((!wallpaper.image || changed) && (!wallpaper.capturedAt || CACurrentMediaTime() - wallpaper.capturedAt > 1.0)) {
        UIImage *image = LGRenderWallpaper(background, @"Notification glass", 1.0,
            ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
                return LGCreateBlurredWallpaperCore(source, crop, cropScale);
            }, YES, NO);
        wallpaper.capturedAt = CACurrentMediaTime();
        if (image) {
            wallpaper.image = image;
            wallpaper.window = background.window;
            wallpaper.sampledRect = rect;
        }
    }
    // Prepare the core during layout, retaining the previous one during updates.
    [glass setWallpaperCoreImage:wallpaper.image];
}

@interface NCToggleControl : UIControl @end
@interface NCNotificationSummaryPlatterView : UIView @end
@interface NCNotificationListHeaderTitleView : UIView @end

%hook NCToggleControl
- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_backgroundMaterialView");
    CGFloat radius = background.layer.cornerRadius;
    LGUpdateNotificationGlass(self, background, radius);
}
%end

%hook NCNotificationSummaryPlatterView
- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_backgroundView");
    if (!background) for (UIView *child in self.subviews) {
        if ([child isKindOfClass:NSClassFromString(@"MTMaterialView")]) { background = child; break; }
    }
    LGUpdateNotificationGlass(self, background, background.layer.cornerRadius ?: 23.5);
}
%end

@protocol LGNotificationHeaderText
- (NSString *)text;
@end
static char LGNotificationFocusHeaderPlateKey;

%hook NCNotificationListHeaderTitleView
- (void)layoutSubviews {
    %orig;
    id label = LGViewFromIvar(self, "_titleLabel");
    NSString *title = [label respondsToSelector:@selector(text)] ? [(id<LGNotificationHeaderText>)label text] : nil;
    BOOL focus = [title rangeOfString:@"не беспокоить" options:NSCaseInsensitiveSearch].location != NSNotFound && title.length > 0;
    UIView *plate = objc_getAssociatedObject(self, &LGNotificationFocusHeaderPlateKey);
    if (!focus) {
        if (plate) {
            LGUpdateNotificationGlass(self, nil, 0.0);
            [plate removeFromSuperview];
            objc_setAssociatedObject(self, &LGNotificationFocusHeaderPlateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }
    if (!plate) {
        plate = [[UIView alloc] initWithFrame:CGRectZero];
        plate.userInteractionEnabled = NO;
        [self insertSubview:plate atIndex:0];
        objc_setAssociatedObject(self, &LGNotificationFocusHeaderPlateKey, plate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    plate.frame = CGRectInset(self.bounds, -6.0, -4.0);
    CGFloat radius = MIN(16.0, CGRectGetHeight(plate.bounds) * 0.5);
    plate.layer.cornerRadius = radius;
    LGUpdateNotificationGlass(self, plate, radius);
}
%end

static char LGHomeSearchGlassKey;

@interface SBHSearchPillView : UIView @end

%hook SBHSearchPillView
- (void)layoutSubviews {
    %orig;
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(self);
    const CGFloat LGGlassTintAmount = LGMaterialTintForView(self);
    LGGlassView *glass = objc_getAssociatedObject(self, &LGHomeSearchGlassKey);
    if (!self.window || CGRectIsEmpty(self.bounds) || LGCurrentGlassLevel <= 0.0 || UIAccessibilityIsReduceTransparencyEnabled()) {
        [glass removeFromSuperview];
        objc_setAssociatedObject(self, &LGHomeSearchGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    [LGGlassViews addObject:self];
    if (!glass) {
        glass = [[LGGlassView alloc] initWithFrame:self.bounds];
        glass.suppressWallpaperRevealAnimation = YES;
        glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        glass.layer.shadowOpacity = 0.0;
        [glass updateRimIntensity:LGFolderRimIntensity];
        objc_setAssociatedObject(self, &LGHomeSearchGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Both the original and the native transition copy use this same surface.
    // UIKit fades their content containers, so the lens follows each label
    // exactly and the transition never swaps glass for the stock material.
    UIView *content = LGViewFromIvar(self, "_contentContainerView");
    if (!content) return;
    if (glass.superview != content) [content insertSubview:glass atIndex:0];
    glass.frame = content.bounds;
    glass.alpha = LGCurrentGlassLevel;
    [glass updateCornerRadius:MIN(CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds)) * 0.5];
    [glass layoutIfNeeded];
    CALayer *host = glass.opticalOverlayAnchor.superlayer;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    LGUpdateLiveBackdrop(host, glass.opticalOverlayAnchor, self.traitCollection,
        LGHostIdentifierOpenFolder, host.cornerRadius, kCACornerCurveContinuous, 1.0);
    [glass setLiveRefractionActive:YES];
    glass.hidden = NO;
    [glass updateBackdropLuma:0.50 tintStrength:LGGlassTintAmount];
    [CATransaction commit];
}
- (void)didMoveToWindow {
    %orig;
    [self setNeedsLayout];
}
%end

static void LGUpdateLockScreenQuickActionGlass(UIView *button) {
    // The hit target is 86pt, but the native circular plate is only 50pt.
    // Keep the original effect and highlight underneath for selected-state color.
    UIView *background = LGViewFromIvar(button, "_backgroundEffectView");
    UIView *container = LGViewFromIvar(button, "_containerView");
    UIView *glyph = LGViewFromIvar(button, "_contentView");
    BOOL enabled = LGSurfaceGlassShouldApply(button, LGQuickActionsGlassEnabled) &&
        background && container && [background isDescendantOfView:container];
    LGRemoveMaterial(button);
    objc_setAssociatedObject(button, &LGMaterialWallpaperKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * 0.5;
    LGUpdateExpandedControlCenterGlass(button, enabled ? background : nil, radius, YES, NO, NO);
    LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    if (enabled && glass.superview) {
        [glass updateRimIntensity:LGFolderRimIntensity];
        // Read the Lock Screen directly instead of overlaying Home Screen wallpaper.
        LGStopAppLibraryWallpaper(background);
        [glass setWallpaperCoreImage:nil];
        [glass updateBackdropLuma:0.50 tintStrength:LGGlassTintAmount];
        // Remove the native dark plate entirely in the idle state. Retain the
        // selected white plate faintly so the active flashlight remains distinct.
        BOOL selected = [button respondsToSelector:@selector(isSelected)] && [(UIControl *)button isSelected];
        LGFolderGlass *state = objc_getAssociatedObject(background, &FolderGlassKey);
        if (state) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            state.nativeBlurLayer = background.layer;
            state.nativeBlurOpacity = background.layer.opacity;
            state.appliedBlurOpacity = state.nativeBlurOpacity * (1.0 - (selected ? 0.70 : 1.0) * LGCurrentGlassLevel);
            background.layer.opacity = state.appliedBlurOpacity;
            [CATransaction commit];
        }
        // The highlight belongs to the effect view; the glyph stays above our lens.
        if (glyph.superview == glass.superview) [glass.superview insertSubview:glass belowSubview:glyph];
    }
}

static void LGUpdateExpandedFocusRow(UIView *row) {
    if (!row.window || !LGMaterialIsInControlCenter(row)) {
        LGUpdateExpandedControlCenterGlass(row, nil, 0.0);
        return;
    }
    UIView *background = LGViewFromIvar(row, "_backgroundView");
    if (!background || ![background isDescendantOfView:row]) {
        LGUpdateExpandedControlCenterGlass(row, nil, 0.0);
        return;
    }
    CGFloat radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * 0.5;
    // Focus places its colorMatrix on the native material itself. Keep the
    // shared lens as a sibling below the content glyphs, outside that filter.
    LGUpdateExpandedControlCenterGlass(row, background, radius, YES);
    LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    if (glass.superview) [glass updateRimIntensity:LGFolderRimIntensity];
    LGLogControlCenterDiagnostic(row, @"focus row background styled");
}

%hook FCUIActivityControl

- (void)layoutSubviews {
    %orig;
    LGUpdateExpandedFocusRow(self);
}


- (void)setSelected:(BOOL)selected {
    %orig;
    [self setNeedsLayout];
}

- (void)setHighlighted:(BOOL)highlighted {
    %orig;
    [self setNeedsLayout];
}

%end

%hook FCUIActivityControlMenuItemView

- (void)layoutSubviews {
    %orig;
    LGUpdateExpandedFocusRow(self);
}


- (void)setSelected:(BOOL)selected {
    %orig;
    [self setNeedsLayout];
}

- (void)setHighlighted:(BOOL)highlighted {
    %orig;
    [self setNeedsLayout];
}

%end

@interface CCUIRoundButton : UIControl @end

static void LGUpdateControlCenterRoundButtonGlass(UIControl *button) {
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForView(button);
    BOOL requested = NO;
    for (UIResponder *responder = button; responder; responder = responder.nextResponder) {
        NSString *name = NSStringFromClass(responder.class);
        if ([name isEqualToString:@"CCUIDisplayModuleViewController"] ||
            [name isEqualToString:@"CCUIDisplayBackgroundViewController"] ||
            [name isEqualToString:@"RPControlCenterModuleBackgroundViewController"] ||
            [name isEqualToString:@"MTCCTimerViewController"] ||
            [name isEqualToString:@"MTCCTimerBackgroundViewController"]) { requested = YES; break; }
    }
    if (!requested || !button.window || !LGMaterialIsInControlCenter(button)) {
        LGUpdateExpandedControlCenterGlass(button, nil, 0.0);
        return;
    }

    // CCUIRoundButton owns separate backgrounds for normal, selected and
    // alternate selected states. Follow the visible surface, not the glyph.
    const char *names[] = {"_alternateSelectedStateBackgroundView", "_selectedStateBackgroundView", "_normalStateBackgroundView"};
    UIView *background = nil;
    CGFloat highestAlpha = 0.01;
    for (const char *name : names) {
        UIView *candidate = LGViewFromIvar(button, name);
        CGSize size = candidate.bounds.size;
        if (!candidate || candidate.hidden || candidate.alpha < highestAlpha ||
            ![candidate isDescendantOfView:button] || size.width <= 0.0 || size.height <= 0.0) continue;
        if (fabs(size.width - size.height) > MAX(size.width, size.height) * 0.10) continue;
        if (!background || candidate.alpha > highestAlpha) {
            background = candidate;
            highestAlpha = candidate.alpha;
        }
    }
    CGFloat radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * 0.5;
    LGUpdateExpandedControlCenterGlass(button, background, radius, YES);
    LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    if (glass.superview) {
        [glass updateRimIntensity:LGFolderRimIntensity];
        glass.alpha = LGCurrentGlassLevel * background.alpha;
    }
}

%group LGRoundButtonHooks

%hook CCUIRoundButton

- (void)layoutSubviews {
    %orig;
    LGUpdateControlCenterRoundButtonGlass(self);
}

- (void)_updateForStateChange {
    %orig;
    [self setNeedsLayout];
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        [self setNeedsLayout];
    } else {
        __weak CCUIRoundButton *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            CCUIRoundButton *button = weakSelf;
            if (button && !button.window) LGUpdateControlCenterRoundButtonGlass(button);
        });
    }
}

%end

%end

@interface MTCCRoundButton : UIControl @end

%group LGTimerRoundButtonHooks

%hook MTCCRoundButton

- (void)layoutSubviews {
    %orig;
    LGUpdateControlCenterRoundButtonGlass(self);
}

- (void)didMoveToWindow {
    %orig;
    [self setNeedsLayout];
}

%end

%end

@interface _FCUIAddActivityControl : UIControl @end

%group LGFocusAddActivityHooks

%hook _FCUIAddActivityControl

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_backgroundMaterialView");
    CGFloat radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * 0.5;
    LGUpdateExpandedControlCenterGlass(self, background, radius, YES);
    LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    if (glass.superview) [glass updateRimIntensity:LGFolderRimIntensity];
}

%end

%end

// Use the same native material surface for volume and brightness. A wrapper
// itself may carry an additional dark material around its actual base view.
static UIView *LGSliderMaterialInView(UIView *view, CGSize reference, NSUInteger depth) {
    if (!view || [view isKindOfClass:LGGlassView.class]) return nil;
    CGSize size = view.bounds.size;
    if (([view isKindOfClass:NSClassFromString(@"MTMaterialView")] ||
         [view isKindOfClass:UIVisualEffectView.class]) &&
        size.width >= reference.width * 0.70 && size.height >= reference.height * 0.65) return view;
    if (depth) {
        for (UIView *child in view.subviews) {
            UIView *material = LGSliderMaterialInView(child, reference, depth - 1);
            if (material) return material;
        }
    }
    return nil;
}

static UIView *LGSliderMaterialBackground(UIView *wrapper) {
    UIView *base = LGViewFromIvar(wrapper, "_baseMaterialView");
    return LGSliderMaterialInView(base ?: wrapper, wrapper.bounds.size, 4) ?: base;
}

static void LGUpdateElasticSliderGlass(UIView *wrapper) {
    UIView *background = LGSliderMaterialBackground(wrapper);
    CGFloat side = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds));
    CGFloat radius = background.layer.cornerRadius > 0.0
        ? MIN(side * 0.5, background.layer.cornerRadius) : side * LGControlCenterRoundedTileCornerRatio;
    LGUpdateExpandedControlCenterGlass(wrapper, background, radius, YES, YES);
    LGLogControlCenterDiagnostic(wrapper, [NSString stringWithFormat:@"slider material=%@ filters=%lu glass=%d",
        background ? NSStringFromClass(background.class) : @"missing",
        (unsigned long)background.layer.filters.count,
        [objc_getAssociatedObject(background, &SharedFolderMaterialKey) superview] == background && background != nil]);
}

static void LGUpdateContinuousSliderGlass(UIView *slider) {
    if (!LGMaterialIsInControlCenter(slider)) {
        LGUpdateExpandedControlCenterGlass(slider, nil, 0.0);
        return;
    }
    UIView *valueClip = LGViewFromIvar(slider, "_valueIndicatorClippingView");
    UIView *background = LGViewFromIvar(slider, "_backgroundView");
    if ([slider isKindOfClass:NSClassFromString(@"MRUContinuousSliderView")]) {
        // Verified on iOS 16: _backgroundView is the white value material
        // inside valueIndicatorClippingView. _materialView is the full track.
        UIView *track = LGViewFromIvar(slider, "_materialView");
        if ([track isDescendantOfView:slider] &&
            (!valueClip || ![track isDescendantOfView:valueClip])) background = track;
    }
    Class wrapperClass = NSClassFromString(@"SBElasticSliderMaterialWrapperView");
    if ([background isKindOfClass:wrapperClass]) {
        LGUpdateExpandedControlCenterGlass(slider, nil, 0.0);
        LGUpdateElasticSliderGlass(background);
        return;
    }
    if (!background || (valueClip && [background isDescendantOfView:valueClip])) {
        LGUpdateExpandedControlCenterGlass(slider, nil, 0.0);
        return;
    }
    CGFloat shortSide = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds));
    // Prefer the same module backdrop used by brightness when it matches the track.
    BOOL hasModuleGlass = NO;
    if (background && shortSide >= 30.0) {
        for (UIView *view = slider.superview; view; view = view.superview) {
            if (!LGIsControlCenterContentContainer(view)) continue;
            UIView *moduleBackground = LGControlCenterModuleBackground(view);
            if (!moduleBackground || moduleBackground.hidden || moduleBackground.alpha <= 0.01) break;
            CGRect trackRect = [background convertRect:background.bounds toView:view];
            CGRect moduleRect = [moduleBackground convertRect:moduleBackground.bounds toView:view];
            if (CGRectContainsRect(CGRectInset(moduleRect, -1.0, -1.0), trackRect) &&
                CGRectContainsRect(CGRectInset(trackRect, -1.0, -1.0), moduleRect)) {
                if (objc_getAssociatedObject(slider, &LGExpandedControlCenterGlassKey)) {
                    LGUpdateExpandedControlCenterGlass(slider, nil, 0.0);
                }
                LGUpdateControlCenterModuleGlass(view);
                LGGlassView *glass = objc_getAssociatedObject(moduleBackground, &SharedFolderMaterialKey);
                hasModuleGlass = glass.superview == moduleBackground;
            }
            break;
        }
    }
    if (!hasModuleGlass && shortSide >= 30.0 &&
        CGRectGetHeight(background.bounds) > CGRectGetWidth(background.bounds) * 1.5) {
        CGFloat radius = background.layer.cornerRadius > 0.0
            ? MIN(shortSide * 0.5, background.layer.cornerRadius) : shortSide * LGControlCenterRoundedTileCornerRatio;
        LGUpdateExpandedControlCenterGlass(slider, background, radius, YES, YES);
    } else {
        LGUpdateExpandedControlCenterGlass(slider, nil, 0.0);
    }
    LGLogControlCenterDiagnostic(slider, [NSString stringWithFormat:@"continuous track background=%@ bounds=%@ covered=%d styled=%d",
        background ? NSStringFromClass(background.class) : @"missing",
        NSStringFromCGRect(background.bounds), hasModuleGlass,
        objc_getAssociatedObject(slider, &LGExpandedControlCenterGlassKey) != nil]);
}

%group LGContinuousSliderHooks

%hook CCUIContinuousSliderView

- (void)layoutSubviews {
    %orig;
    // MRU lays out its custom material after this superclass returns. Its hook
    // below applies the shared track styling once that final layout is complete.
    if (![self isKindOfClass:NSClassFromString(@"MRUContinuousSliderView")]) {
        LGUpdateContinuousSliderGlass(self);
    }
}

%end

%end

%group LGMediaSliderHooks

%hook MRUContinuousSliderView

- (void)layoutSubviews {
    %orig;
    if (LGMaterialIsInControlCenter(self)) {
        LGUpdateContinuousSliderGlass(self);
    } else {
        LGUpdateExpandedControlCenterGlass(self, nil, 0.0);
        // SBElasticVolumeSliderView inherits this media slider implementation.
        // Its SBHUDWindow is the system volume HUD, not a media-player surface.
        if ([self.window isKindOfClass:NSClassFromString(@"SBHUDWindow")]) {
            LGRemoveLiveBackdrop(objc_getAssociatedObject(self, &LGMaterialLayerKey));
            LGRemoveMaterial(self);
        } else {
            LGStyleControlCenter(self, LGViewFromIvar(self, "_materialView"), LGControlCenterStyle::Slider);
        }
    }
}

%end

%end

// Expanded media can own the full-screen presentation, with the actual card
// nested below it. Select the largest card material, excluding the screen blur
// and the smaller square artwork material.
static UIView *LGExpandedPlayerBackground(UIView *root, CGSize minimum, CGSize screen, NSUInteger depth) {
    if (!root || root.hidden || [root isKindOfClass:LGGlassView.class]) return nil;
    CGSize size = root.bounds.size;
    BOOL material = [root isKindOfClass:NSClassFromString(@"MTMaterialView")] ||
        [root isKindOfClass:UIVisualEffectView.class];
    if (material && size.width >= minimum.width && size.height >= minimum.height &&
        size.height < screen.height * 0.90) return root;
    UIView *best = nil;
    if (depth) {
        for (UIView *child in root.subviews) {
            UIView *candidate = LGExpandedPlayerBackground(child, minimum, screen, depth - 1);
            if (candidate && (!best || CGRectGetWidth(candidate.bounds) * CGRectGetHeight(candidate.bounds) >
                CGRectGetWidth(best.bounds) * CGRectGetHeight(best.bounds))) best = candidate;
        }
    }
    return best;
}

@interface MRUControlCenterView : UIView @end

%hook MRUControlCenterView

- (void)layoutSubviews {
    %orig;
    CGSize size = self.bounds.size;
    CGSize screenSize = self.window.bounds.size;
    if (!self.window || size.width < 220.0 || size.height < size.width * 1.2) {
        LGUpdateExpandedControlCenterGlass(self, nil, 0.0);
        return;
    }
    BOOL fullScreen = size.height >= screenSize.height * 0.90;
    CGSize minimum = CGSizeMake(size.width * 0.70,
        fullScreen ? screenSize.height * 0.45 : size.height * 0.85);
    UIView *background = LGExpandedPlayerBackground(self, minimum, screenSize, 8);
    if (background == self) background = nil;
    CGFloat radius = background.layer.cornerRadius ?: size.width * 0.125;
    LGUpdateExpandedControlCenterGlass(self, background, radius, YES);
    LGLogControlCenterDiagnostic(self, [NSString stringWithFormat:@"expanded player background=%@ styled=%d",
        background ? NSStringFromClass(background.class) : @"missing",
        objc_getAssociatedObject(self, &LGExpandedControlCenterGlassKey) != nil]);
}

%end

static char LGSystemVolumeNativePlateKey;
static char LGSystemVolumeMotionKey;

@interface LGSystemVolumeMotion : NSObject
@property (nonatomic, weak) UIView *wrapper;
@property (nonatomic, weak) UIView *track;
@property (nonatomic, weak) LGGlassView *glass;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic) CFTimeInterval hiddenAt;
@property (nonatomic) BOOL usesHomeWallpaper;
@property (nonatomic, strong) UIImage *wallpaperCore;
- (void)start;
@end

@implementation LGSystemVolumeMotion
- (void)start {
    self.hiddenAt = 0.0;
    if (self.link || !self.wrapper.window) return;
    UIApplication *application = UIApplication.sharedApplication;
    self.usesHomeWallpaper = [application respondsToSelector:@selector(isShowingHomescreen)] &&
        [application isShowingHomescreen];
    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(update:)];
    [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)update:(CADisplayLink *)link {
    UIView *track = self.track;
    LGGlassView *glass = self.glass;
    UIWindow *window = self.wrapper.window;
    CALayer *source = track.layer.presentationLayer ?: track.layer;
    CALayer *root = window.layer.presentationLayer ?: window.layer;
    BOOL visible = track && glass.superview && window && !window.hidden && !self.wrapper.hidden;
    if (visible) {
        CGRect screen = [source convertRect:source.bounds toLayer:root];
        visible = CGRectIntersectsRect(screen, window.bounds);
    }
    if (visible) {
        self.hiddenAt = 0.0;
        // Geometry is inherited from the native track. Only refresh the lens
        // filter for its current radius; never race UIKit with presentation frames.
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        CALayer *host = glass.opticalOverlayAnchor.superlayer;
        LGUpdateLiveBackdrop(host, glass.opticalOverlayAnchor, track.traitCollection,
            LGHostIdentifierOpenFolder, host.cornerRadius, kCACornerCurveContinuous, 1.0);
        [CATransaction commit];
    } else if (!self.hiddenAt) self.hiddenAt = link.timestamp;
    else if (link.timestamp - self.hiddenAt > 0.2) {
        [link invalidate];
        self.link = nil;
    }
}
@end

static void LGSetSystemVolumeNativePlate(UIView *plate, BOOL clear) {
    LGFolderGlass *state = objc_getAssociatedObject(plate, &LGSystemVolumeNativePlateKey);
    if (state) LGRestoreFolderBlur(state);
    if (!clear || !plate) return;
    if (!state) {
        state = [LGFolderGlass new];
        objc_setAssociatedObject(plate, &LGSystemVolumeNativePlateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // These are the two verified native HUD backdrop plates, not its white fill.
    state.nativeBlurLayer = plate.layer;
    state.nativeBlurOpacity = plate.layer.opacity;
    state.appliedBlurOpacity = state.nativeBlurOpacity * (1.0 - LGCurrentGlassLevel);
    plate.layer.opacity = state.appliedBlurOpacity;
}

static void LGUpdateSystemVolumeOverlay(UIView *wrapper) {
    UIView *slider = LGViewFromIvar(wrapper, "_sliderView");
    UIView *track = LGViewFromIvar(slider, "_materialView");
    if (track.superview != slider || ![track isKindOfClass:NSClassFromString(@"MTMaterialView")]) track = nil;
    CGFloat radius = track.layer.cornerRadius;
    LGUpdateExpandedControlCenterGlass(wrapper, track, radius, NO, YES, NO);
    // The verified empty track has one colorMatrix; leave the clipped value
    // material alone and allow our lens to inherit the track's native animation.
    LGGlassView *glass = objc_getAssociatedObject(track, &SharedFolderMaterialKey);
    BOOL active = glass.superview && LGCurrentGlassLevel > 0.0 && !UIAccessibilityIsReduceTransparencyEnabled();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    LGSetSystemVolumeNativePlate(LGViewFromIvar(wrapper, "_baseMaterialView"), active);
    LGSetSystemVolumeNativePlate(LGViewFromIvar(wrapper, "_captureOnlyMaterialView"), active);
    [CATransaction commit];
    LGSystemVolumeMotion *motion = objc_getAssociatedObject(wrapper, &LGSystemVolumeMotionKey);
    if (!active) {
        [motion.link invalidate];
        motion.link = nil;
        return;
    }
    LGSuppressSingleNativeMaterialFilter(track);
    LGStopAppLibraryWallpaper(track);
    [glass updateBackdropLuma:0.50 tintStrength:LGGlassTintAmount];
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if (!motion) {
        motion = [LGSystemVolumeMotion new];
        motion.wrapper = wrapper;
        objc_setAssociatedObject(wrapper, &LGSystemVolumeMotionKey, motion, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    motion.track = track;
    motion.glass = glass;
    [motion start];
    // Prepare the folder core synchronously during native layout, before this
    // expanded HUD frame is committed. Never reveal it later on a timer.
    if (motion.usesHomeWallpaper && CGRectGetWidth(track.bounds) >= 30.0 && !motion.wallpaperCore) {
        motion.wallpaperCore = LGRenderWallpaper(track, @"Volume wallpaper", LGHomeWallpaperScale(track),
            ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
                return LGCreateBlurredWallpaperCore(source, crop, cropScale);
            }, YES);
    }
    [glass setWallpaperCoreImage:motion.usesHomeWallpaper ? motion.wallpaperCore : nil];
}

%group LGElasticSliderHooks

%hook SBElasticSliderMaterialWrapperView

- (void)layoutSubviews {
    %orig;
    if (LGMaterialIsInControlCenter(self)) {
        LGUpdateElasticSliderGlass(self);
    } else {
        LGRemoveLiveBackdrop(objc_getAssociatedObject(self, &LGMaterialLayerKey));
        LGRemoveMaterial(self);
        LGUpdateSystemVolumeOverlay(self);
    }
}

%end

%end

static BOOL LGInstallControlCenterSliderHooks(void) {
    static BOOL continuousInstalled, mediaInstalled, elasticInstalled;
    BOOL changed = LGInstallRequestedButtonHooks();
    if (LGInstallShadePresentationHooks()) changed = YES;
    if (!continuousInstalled && NSClassFromString(@"CCUIContinuousSliderView")) {
        continuousInstalled = YES;
        %init(LGContinuousSliderHooks);
        changed = YES;
        NSLog(@"[LiquidGlass16] slider hooks235 installed CCUIContinuousSliderView");
    }
    if (!mediaInstalled && NSClassFromString(@"MRUContinuousSliderView")) {
        mediaInstalled = YES;
        %init(LGMediaSliderHooks);
        changed = YES;
        NSLog(@"[LiquidGlass16] slider hooks235 installed MRUContinuousSliderView");
    }
    if (!elasticInstalled && NSClassFromString(@"SBElasticSliderMaterialWrapperView")) {
        elasticInstalled = YES;
        %init(LGElasticSliderHooks);
        changed = YES;
        NSLog(@"[LiquidGlass16] slider hooks235 installed SBElasticSliderMaterialWrapperView");
    }
    static unsigned lastStatus = ~0u;
    unsigned status = (continuousInstalled ? 1u : 0u) | (mediaInstalled ? 2u : 0u) | (elasticInstalled ? 4u : 0u);
    if (status != lastStatus) {
        lastStatus = status;
        NSLog(@"[LiquidGlass16] slider hooks236 status continuous=%d media=%d elastic=%d",
              continuousInstalled, mediaInstalled, elasticInstalled);
    }
    return changed;
}

static BOOL LGIsHomeScreenEditingMaterial(UIView *material) {
    for (UIView *view = material.superview; view; view = view.superview) {
        NSString *name = NSStringFromClass(view.class);
        if ([name isEqualToString:@"SBHEditingDoneButton"] ||
            [name isEqualToString:@"SBHEditingWidgetButton"] ||
            [name isEqualToString:@"SBHAddWidgetButton"] ||
            [name isEqualToString:@"SBMinusCloseBoxView"]) return YES;
    }
    return NO;
}

static void LGUpdateHomeScreenEditingMaterialGlass(UIView *material) {
    if (!LGIsHomeScreenEditingMaterial(material)) return;
    UIView *background = nil;
    for (UIView *child in material.subviews) {
        if ([child isKindOfClass:NSClassFromString(@"MTMaterialView")]) { background = child; break; }
    }
    CGFloat radius = MIN(CGRectGetWidth(background.bounds), CGRectGetHeight(background.bounds)) * 0.5;
    LGUpdateExpandedControlCenterGlass(material, background, radius, YES, NO, NO);
    LGGlassView *glass = objc_getAssociatedObject(background, &SharedFolderMaterialKey);
    if (glass.superview) {
        [glass updateRimIntensity:LGFolderRimIntensity];
        // Home Screen materials keep their native tint and two glyph variants
        // as siblings. Put the lens above the tint, below the original glyphs.
        for (UIView *child in material.subviews) {
            if ([child isKindOfClass:UIImageView.class]) {
                [material insertSubview:glass belowSubview:child];
                break;
            }
        }
    }
}

static void LGUpdateHomeScreenEditingButtonGlass(UIView *button) {
    UIView *material = LGViewFromIvar(button, "_materialView");
    if ([material isKindOfClass:NSClassFromString(@"SBHomeScreenMaterialView")]) {
        LGRemoveMaterial(button);
        LGUpdateHomeScreenEditingMaterialGlass(material);
    } else {
        LGStyleSystemChrome(button, LGViewFromIvar(button, "_backgroundView"), 0.0, LGHostIdentifierWidgets);
    }
}

@interface SBHomeScreenMaterialView : UIView @end

%group LGHomeScreenEditingMaterialHooks

%hook SBHomeScreenMaterialView

- (void)layoutSubviews {
    %orig;
    LGUpdateHomeScreenEditingMaterialGlass(self);
}

- (void)didMoveToWindow {
    %orig;
    if (LGIsHomeScreenEditingMaterial(self)) [self setNeedsLayout];
}

%end

%end

%group LGAddWidgetButtonHooks

%hook SBHAddWidgetButton

- (void)layoutSubviews {
    %orig;
    LGUpdateHomeScreenEditingButtonGlass(self);
}

%end

%end

%group LGEditingDoneButtonHooks

%hook SBHEditingDoneButton

- (void)layoutSubviews {
    %orig;
    LGUpdateHomeScreenEditingButtonGlass(self);
}

%end

%end

@interface SBHEditingWidgetButton : UIView @end

%group LGEditingWidgetButtonHooks

%hook SBHEditingWidgetButton

- (void)layoutSubviews {
    %orig;
    LGUpdateHomeScreenEditingButtonGlass(self);
}

%end

%end

static void LGRefreshEditingButtonLayouts(UIView *view) {
    if (!view) return;
    NSString *name = NSStringFromClass(view.class);
    if ([name isEqualToString:@"SBHEditingWidgetButton"] ||
        [name isEqualToString:@"SBHEditingDoneButton"] || [name isEqualToString:@"SBHAddWidgetButton"] ||
        [name isEqualToString:@"SBHomeScreenMaterialView"]) {
        [view setNeedsLayout];
    }
    for (UIView *child in view.subviews) LGRefreshEditingButtonLayouts(child);
}

static BOOL LGInstallRequestedButtonHooks(void) {
    static BOOL roundInstalled, focusInstalled, timerInstalled, addInstalled, doneInstalled, widgetInstalled, materialInstalled;
    BOOL changed = NO;
    if (!roundInstalled && NSClassFromString(@"CCUIRoundButton")) {
        roundInstalled = YES;
        %init(LGRoundButtonHooks);
        changed = YES;
    }
    if (!focusInstalled && NSClassFromString(@"_FCUIAddActivityControl")) {
        focusInstalled = YES;
        %init(LGFocusAddActivityHooks);
        changed = YES;
    }
    if (!timerInstalled && NSClassFromString(@"MTCCRoundButton")) {
        timerInstalled = YES;
        %init(LGTimerRoundButtonHooks);
        changed = YES;
    }
    if (!addInstalled && NSClassFromString(@"SBHAddWidgetButton")) {
        addInstalled = YES;
        %init(LGAddWidgetButtonHooks);
        changed = YES;
    }
    if (!doneInstalled && NSClassFromString(@"SBHEditingDoneButton")) {
        doneInstalled = YES;
        %init(LGEditingDoneButtonHooks);
        changed = YES;
    }
    if (!widgetInstalled && NSClassFromString(@"SBHEditingWidgetButton")) {
        widgetInstalled = YES;
        %init(LGEditingWidgetButtonHooks);
        changed = YES;
    }
    if (!materialInstalled && NSClassFromString(@"SBHomeScreenMaterialView")) {
        materialInstalled = YES;
        %init(LGHomeScreenEditingMaterialHooks);
        changed = YES;
    }
    return changed;
}

%hook SBHWidgetWrapperBackgroundView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGViewFromIvar(self, "_underlyingBackgroundView");
    // Widgets supply their own content; decorate only SpringBoard's background wrapper.
    LGStyleSystemChrome(self, LGMaterialBackground(background, self.bounds.size, 1), 22.0, LGHostIdentifierWidgets);
}

%end

%hook WGWidgetPlatterView

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGViewFromIvar(self, "_backgroundView"), 18.0, LGHostIdentifierWidgets);
}

%end

%hook PLPlatterActionButton

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGViewFromIvar(self, "_backgroundView"), 14.0, LGHostIdentifierNotification);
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
    // Keep the system volume/ringer HUD entirely stock, including its outer plate.
    LGRemoveLiveBackdrop(objc_getAssociatedObject(self, &LGMaterialLayerKey));
    LGRemoveMaterial(self);
}

%end

%hook SBUIPasscodePillButton

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGViewFromIvar(self, "_backdropView"), 0.0, LGHostIdentifierPasscode);
}

%end

%hook _UIContextMenuListView

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGMaterialBackground(self, self.bounds.size, 2), 15.0, LGHostIdentifierContextMenu);
}

%end

%hook _UIEditMenuListView

- (void)layoutSubviews {
    %orig;
    LGStyleSystemChrome(self, LGMaterialBackground(self, self.bounds.size, 2), 15.0, LGHostIdentifierContextMenu);
}

%end

%hook _UIAlertControllerInterfaceActionGroupView

- (void)layoutSubviews {
    %orig;
    if (!LGSurfaceGlassShouldApply(self, LGAlertsGlassEnabled)) {
        return;
    }
    LGStyleSystemChrome(self, LGMaterialBackground(self, self.bounds.size, 2), 14.0, LGHostIdentifierAlerts);
}

%end

#import "LGShadeGlass.h"

@interface CCUIModularControlCenterOverlayViewController : UIViewController @end
@interface SBCoverSheetPanelBackgroundContainerView : UIView @end
@interface CSCoverSheetView : UIView @end

%group LGControlCenterShadeHooks

%hook CCUIModularControlCenterOverlayViewController

- (void)_updatePresentationForTransitionState:(id)transitionState withCompletionHander:(id)completion {
    %orig;
    LGUpdateControlCenterShade(self, transitionState);
}

%end

%end

%group LGNotificationShadeHooks

%hook SBCoverSheetPanelBackgroundContainerView

- (void)setFrame:(CGRect)frame {
    %orig;
    LGTrackNotificationShadeFromView(self);
}

- (void)setCenter:(CGPoint)center {
    %orig;
    LGTrackNotificationShadeFromView(self);
}

- (void)didMoveToWindow {
    %orig;
    LGTrackNotificationShadeFromView(self);
}

%end

%hook CSCoverSheetView

- (void)layoutSubviews {
    %orig;
    LGTrackNotificationShadeFromView(self);
}

%end

%end

static BOOL LGInstallShadePresentationHooks(void) {
    static BOOL controlCenterInstalled, notificationsInstalled;
    BOOL changed = NO;
    Class controllerClass = NSClassFromString(@"CCUIModularControlCenterOverlayViewController");
    if (!controlCenterInstalled && controllerClass &&
        class_getInstanceMethod(controllerClass, @selector(_updatePresentationForTransitionState:withCompletionHander:))) {
        controlCenterInstalled = YES;
        %init(LGControlCenterShadeHooks);
        changed = YES;
    }
    if (!notificationsInstalled && NSClassFromString(@"SBCoverSheetPanelBackgroundContainerView") &&
        NSClassFromString(@"CSCoverSheetView")) {
        notificationsInstalled = YES;
        %init(LGNotificationShadeHooks);
        changed = YES;
    }
    return changed;
}

static void LGTrackControlCenterShadeFromView(UIView *view) {
    LGInstallShadePresentationHooks();
    Class controllerClass = NSClassFromString(@"CCUIModularControlCenterOverlayViewController");
    for (UIResponder *r = view; r; r = r.nextResponder) {
        if ([r isKindOfClass:controllerClass]) {
            LGUpdateControlCenterShade((UIViewController *)r, LGShadeObjectFromIvar(r, "_previousTransitionState"));
            break;
        }
    }
}

static void LGTrackNotificationShadeFromView(UIView *view) {
    LGInstallShadePresentationHooks();
    LGRefreshNotificationShade(view);
}

static void LGReadLiveRendererStatus(int token) {
    uint64_t version = 0;
    if (notify_get_state(token, &version) != NOTIFY_STATUS_OK ||
        version < LGRendererDockAndFoldersVersion || version > LGRendererProtocolVersion) {
        version = 0;
    }
    if (LGLiveRendererVersion != version) {
        LGLiveRendererVersion = version;
        NSLog(@"[LiquidGlass16] Live renderer version: %llu", (unsigned long long)version);
        NSArray<UIView *> *views = LGGlassViews.allObjects;
        for (UIView *view in views) [view setNeedsLayout];
        if (version) {
            for (UIView *view in views) {
                if (view.window) [view layoutIfNeeded];
            }
        }
    }
}

%ctor {
    @autoreleasepool {
        os_log(OS_LOG_DEFAULT, "[LiquidGlass16] App Library probe loaded (built " __DATE__ " " __TIME__ ")");
        CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
        LGCurrentGlassLevel = LGReadGlassPreference(CFSTR("GlassLevel"));
        LGGlassTintAmount = LGReadGlassPreference(CFSTR("GlassTint"));
        LGRefreshSectionMaterialCache();
        LGClockGlassEnabled = LGReadGlassEnabled(LGClockGlassEnabledKey());
        LGLibraryCategoriesGlassEnabled = LGReadGlassEnabled(LGLibraryCategoriesKey());
        LGLibrarySearchGlassEnabled = LGReadGlassEnabled(LGLibrarySearchKey());
        LGQuickActionsGlassEnabled = LGReadGlassEnabled(LGQuickActionsGlassKey());
        LGAlertsGlassEnabled = LGReadGlassEnabled(LGAlertsGlassKey());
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
            BOOL clockEnabled = LGReadGlassEnabled(LGClockGlassEnabledKey());
            BOOL categoriesEnabled = LGReadGlassEnabled(LGLibraryCategoriesKey());
            BOOL searchEnabled = LGReadGlassEnabled(LGLibrarySearchKey());
            BOOL quickActionsEnabled = LGReadGlassEnabled(LGQuickActionsGlassKey());
            BOOL alertsEnabled = LGReadGlassEnabled(LGAlertsGlassKey());
            BOOL sectionsChanged = LGRefreshSectionMaterialCache();
            if (!sectionsChanged && level == LGCurrentGlassLevel && tint == LGGlassTintAmount &&
                clockEnabled == LGClockGlassEnabled &&
                categoriesEnabled == LGLibraryCategoriesGlassEnabled &&
                searchEnabled == LGLibrarySearchGlassEnabled &&
                quickActionsEnabled == LGQuickActionsGlassEnabled &&
                alertsEnabled == LGAlertsGlassEnabled) {
                return;
            }

            LGCurrentGlassLevel = level;
            LGGlassTintAmount = tint;
            LGClockGlassEnabled = clockEnabled;
            LGLibraryCategoriesGlassEnabled = categoriesEnabled;
            LGLibrarySearchGlassEnabled = searchEnabled;
            LGQuickActionsGlassEnabled = quickActionsEnabled;
            LGAlertsGlassEnabled = alertsEnabled;
            NSLog(@"[LiquidGlass16] Glass level: %.0f tint: %.0f", level * 100.0, tint * 100.0);
            [LGGlassViews.allObjects makeObjectsPerformSelector:@selector(setNeedsLayout)];
        });
        [NSNotificationCenter.defaultCenter addObserverForName:UIAccessibilityReduceTransparencyStatusDidChangeNotification
                                                       object:nil queue:NSOperationQueue.mainQueue
                                                   usingBlock:^(__unused NSNotification *note) {
            [LGGlassViews.allObjects makeObjectsPerformSelector:@selector(setNeedsLayout)];
        }];
        %init;
        LGInstallControlCenterSliderHooks();
        Class iconClass = NSClassFromString(@"SBIconView");
        Method iconHighlight = iconClass ? class_getInstanceMethod(iconClass, @selector(setHighlighted:)) : NULL;
        if (iconHighlight && method_getNumberOfArguments(iconHighlight) == 3) {
            char argType[8] = {}, returnType[8] = {};
            method_getArgumentType(iconHighlight, 2, argType, sizeof(argType));
            method_getReturnType(iconHighlight, returnType, sizeof(returnType));
            if (strcmp(argType, @encode(BOOL)) == 0 && strcmp(returnType, @encode(void)) == 0) {
                %init(ClosedFolderHighlight);
            }
        }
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
        NSNotificationCenter *motionNotifications = NSNotificationCenter.defaultCenter;
        [motionNotifications addObserverForName:UIApplicationWillResignActiveNotification
                                        object:nil queue:NSOperationQueue.mainQueue
                                    usingBlock:^(__unused NSNotification *notification) {
            LGStopDockMotionLighting();
        }];
        for (NSNotificationName name in @[UIApplicationDidBecomeActiveNotification,
                                         UIAccessibilityReduceMotionStatusDidChangeNotification]) {
            [motionNotifications addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                                         usingBlock:^(__unused NSNotification *notification) {
                LGInstallControlCenterSliderHooks();
                if (UIAccessibilityIsReduceMotionEnabled()) LGStopDockMotionLighting();
                for (UIView *view in LGGlassViews.allObjects) {
                    if (objc_getAssociatedObject(view, &DockBaseGlassViewKey)) [view setNeedsLayout];
                }
            }];
        }
        Class dockClass = NSClassFromString(@"SBDockView");
        [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeKeyNotification
                                                       object:nil queue:NSOperationQueue.mainQueue
                                                   usingBlock:^(NSNotification *notification) {
            LGInstallControlCenterSliderHooks();
            for (UIView *view in LGGlassViews.allObjects) {
                if ([view isKindOfClass:dockClass] && view.window == notification.object) {
                    // Becoming key does not mean the wallpaper changed. Keep
                    // the ready core instead of replacing it after each unlock.
                    [view setNeedsLayout];
                }
            }
        }];
        NSLog(@"[LiquidGlass16] Loaded build %@ level=%.0f notify=%u",
              LGBuildStamp, LGCurrentGlassLevel * 100.0, status);
    }
}
