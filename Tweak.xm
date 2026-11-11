#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "DockRefraction.h"

@interface SBDockView : UIView
@end

static char DockRimKey;

@protocol LGWallpaperController
+ (instancetype)sharedInstance;
@end

@interface UIApplication (LGHomeScreenState)
- (BOOL)isShowingHomescreen;
@end

static char DockGlassKey;

static BOOL LGHomeScreenIsVisible(void) {
    UIApplication *application = UIApplication.sharedApplication;
    return [application respondsToSelector:@selector(isShowingHomescreen)] &&
           [application isShowingHomescreen];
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

static UIView *LGWallpaperView(id controller, const char *name) {
    Ivar ivar = class_getInstanceVariable([controller class], name);
    if (!ivar || ivar_getTypeEncoding(ivar)[0] != '@') {
        return nil;
    }

    id view = object_getIvar(controller, ivar);
    return [view isKindOfClass:[UIView class]] ? view : nil;
}

static UIImage *LGRefractWallpaperView(UIView *wallpaper, UIView *background,
                                      CGFloat radius, BOOL usePresentedFrame, CGFloat cropScale,
                                      NSString **diagnostic) {
    UIWindow *wallpaperWindow = wallpaper.window;
    UIWindow *dockWindow = background.window;
    if (!wallpaperWindow || !dockWindow || wallpaperWindow == dockWindow ||
        wallpaperWindow.screen != dockWindow.screen) {
        *diagnostic = @"Окно обоев недоступно";
        return nil;
    }

    CGRect bounds = wallpaper.bounds;
    CGRect dockRect = [background convertRect:background.bounds toView:dockWindow];
    CGRect windowRect = [dockWindow convertRect:dockRect toWindow:wallpaperWindow];
    CGRect crop = [wallpaper convertRect:windowRect fromView:wallpaperWindow];
    CGPoint displayCenter = CGPointMake(CGRectGetMidX(dockWindow.bounds), CGRectGetMidY(dockWindow.bounds));
    CGPoint centerInWallpaperWindow = [dockWindow convertPoint:displayCenter toWindow:wallpaperWindow];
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
    if (CGRectIsEmpty(crop) || !CGRectContainsRect(bounds, crop)) {
        *diagnostic = @"Dock за пределами снимка обоев";
        return nil;
    }

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = NO;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:bounds.size format:format];

    __block BOOL drewWallpaper = NO;
    UIImage *snapshot = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        drewWallpaper = [wallpaper drawViewHierarchyInRect:(CGRect){CGPointZero, bounds.size}
                                       afterScreenUpdates:!usePresentedFrame];
    }];
    if (!drewWallpaper || !snapshot.CGImage) {
        *diagnostic = @"UIKit не смог снять обои";
        return nil;
    }

    CGRect pixels = CGRectIntegral(CGRectOffset(crop, -bounds.origin.x, -bounds.origin.y));
    CGRect imageBounds = CGRectMake(0, 0, CGImageGetWidth(snapshot.CGImage),
                                    CGImageGetHeight(snapshot.CGImage));
    if (!CGRectContainsRect(imageBounds, pixels)) {
        *diagnostic = @"Dock за пределами снимка обоев";
        return nil;
    }

    CGRect sampleRect = CGRectIntersection(CGRectInset(pixels, -7.0, -7.0), imageBounds);
    CGImageRef source = CGImageCreateWithImageInRect(snapshot.CGImage, sampleRect);
    if (!source || !LGWallpaperCropHasCoverage(source)) {
        if (source) {
            CGImageRelease(source);
        }
        sampleRect = pixels;
        source = CGImageCreateWithImageInRect(snapshot.CGImage, sampleRect);
    }

    if (!source) {
        *diagnostic = @"Не удалось вырезать участок обоев";
        return nil;
    }
    if (!LGWallpaperCropHasCoverage(source)) {
        *diagnostic = @"Внутри Dock есть пустоты на снимке";
        CGImageRelease(source);
        return nil;
    }

    CGRect dockInSource = CGRectOffset(pixels, -sampleRect.origin.x, -sampleRect.origin.y);
    CGImageRef refracted = LGCreateRefractedDockImage(source, dockInSource, radius * cropScale);
    CGImageRelease(source);
    if (!refracted) {
        *diagnostic = @"Не удалось отрисовать линзу";
        return nil;
    }

    UIImage *image = [UIImage imageWithCGImage:refracted];
    CGImageRelease(refracted);
    return image;
}

static UIImage *LGWallpaperUnderDock(UIView *background, CGFloat radius) {
    Class<LGWallpaperController> controllerClass =
        (Class<LGWallpaperController>)NSClassFromString(@"SBWallpaperController");
    if (!class_getClassMethod(controllerClass, @selector(sharedInstance))) {
        NSLog(@"[LiquidGlass16] Wallpaper controller unavailable");
        return nil;
    }

    id controller = [controllerClass sharedInstance];
    UIView *sources[] = {
        LGWallpaperView(controller, "_wallpaperWindow"),
        LGWallpaperView(controller, "_wallpaperContainerView"),
    };
    NSString *sourceNames[] = {@"окно", @"слой"};
    // Measured on the 375 × 812 pt portrait Home Screen with the stock wallpaper.
    CGSize viewport = background.window.bounds.size;
    const CGFloat layerCropScale = CGSizeEqualToSize(viewport, CGSizeMake(375.0, 812.0)) ? 0.912 : 1.0;
    const CGFloat cropScales[] = {1.0, layerCropScale};
    const BOOL captureModes[] = {YES, NO};

    for (BOOL usePresentedFrame : captureModes) {
        for (NSUInteger index = 0; index < 2; ++index) {
            UIView *wallpaper = sources[index];
            if (!wallpaper) {
                continue;
            }

            NSString *failure = nil;
            CGFloat cropScale = cropScales[index];
            UIImage *image = LGRefractWallpaperView(wallpaper, background, radius, usePresentedFrame,
                                                   cropScale, &failure);
            if (image) {
                NSLog(@"[LiquidGlass16] Wallpaper captured (%@, presented=%d, scale=%.3f)",
                      sourceNames[index], usePresentedFrame, cropScale);
                return image;
            }

            NSLog(@"[LiquidGlass16] Wallpaper capture failed (%@, presented=%d): %@",
                  sourceNames[index], usePresentedFrame, failure);
        }
    }
    return nil;
}

static void LGShowDockGlass(UIView *background, CALayer *rim) {
    if (!background.window || objc_getAssociatedObject(background, &DockGlassKey)) {
        return;
    }

    objc_setAssociatedObject(background, &DockGlassKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        if (!LGHomeScreenIsVisible() || !background.window || rim.superlayer != background.layer) {
            NSLog(@"[LiquidGlass16] Capture postponed: home screen not ready");
            objc_setAssociatedObject(background, &DockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }

        UIImage *image = LGWallpaperUnderDock(background, rim.cornerRadius);
        if (!image.CGImage) {
            return;
        }

        CALayer *preview = [CALayer layer];
        preview.frame = rim.frame;
        preview.cornerRadius = rim.cornerRadius;
        preview.cornerCurve = rim.cornerCurve;
        preview.masksToBounds = YES;
        preview.opacity = 0.72;
        preview.contents = (__bridge id)image.CGImage;
        [background.layer insertSublayer:preview below:rim];
        NSLog(@"[LiquidGlass16] Dock glass installed");
    });
}

%hook SBDockView

- (void)layoutSubviews {
    %orig;

    Ivar backgroundIvar = class_getInstanceVariable([self class], "_backgroundView");
    if (!backgroundIvar || ivar_getTypeEncoding(backgroundIvar)[0] != '@') {
        return;
    }

    UIView *background = object_getIvar(self, backgroundIvar);
    if (![background isKindOfClass:[UIView class]] ||
        ![background isDescendantOfView:self] ||
        CGRectIsEmpty(background.bounds)) {
        return;
    }

    CAGradientLayer *rim = objc_getAssociatedObject(background, &DockRimKey);
    if (!rim) {
        rim = [CAGradientLayer layer];
        rim.startPoint = CGPointMake(0.15, 0.0);
        rim.endPoint = CGPointMake(0.85, 1.0);
        rim.colors = @[
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.28].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.06].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.18].CGColor
        ];
        rim.locations = @[@0.0, @0.52, @1.0];

        CALayer *outline = [CALayer layer];
        outline.borderWidth = 0.75;
        outline.borderColor = UIColor.whiteColor.CGColor;
        rim.mask = outline;
        objc_setAssociatedObject(background, &DockRimKey, rim, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    if (rim.superlayer != background.layer) {
        [background.layer addSublayer:rim];
    }

    rim.frame = background.bounds;
    CGFloat radius = background.layer.cornerRadius;
    if (radius > 0.0) {
        rim.cornerRadius = radius;
        rim.cornerCurve = background.layer.cornerCurve;
    } else {
        rim.cornerRadius = MIN(CGRectGetWidth(rim.bounds), CGRectGetHeight(rim.bounds)) * 0.32;
        rim.cornerCurve = kCACornerCurveContinuous;
    }

    rim.mask.frame = rim.bounds;
    rim.mask.cornerRadius = rim.cornerRadius;
    rim.mask.cornerCurve = rim.cornerCurve;

    [CATransaction commit];
    LGShowDockGlass(background, rim);
}

%end
