#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <notify.h>
#import <objc/runtime.h>
#import "DockRefraction.h"
#import "ClockRefraction.h"
#import "GlassPreferences.h"

static CGFloat LGCurrentGlassLevel = 1.0;
static NSHashTable<UIView *> *LGGlassViews;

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
static char DockGlassLayerKey;
static char DockSolidLayerKey;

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

typedef CGImageRef (^LGWallpaperRenderer)(CGImageRef source, CGRect crop, CGFloat cropScale);

static UIImage *LGRenderWallpaperView(UIView *wallpaper, UIView *target,
                                      BOOL usePresentedFrame, CGFloat cropScale,
                                      LGWallpaperRenderer render, NSString **diagnostic) {
    UIWindow *wallpaperWindow = wallpaper.window;
    UIWindow *targetWindow = target.window;
    if (!wallpaperWindow || !targetWindow || wallpaperWindow == targetWindow ||
        wallpaperWindow.screen != targetWindow.screen) {
        *diagnostic = @"Окно обоев недоступно";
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
    if (CGRectIsEmpty(crop) || !CGRectContainsRect(bounds, crop)) {
        *diagnostic = @"Участок за пределами снимка обоев";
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
        *diagnostic = @"Участок за пределами снимка обоев";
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
        *diagnostic = @"Внутри участка есть пустоты на снимке";
        CGImageRelease(source);
        return nil;
    }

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

static UIImage *LGRenderWallpaper(UIView *target, CGFloat layerCropScale, LGWallpaperRenderer render) {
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
            UIImage *image = LGRenderWallpaperView(wallpaper, target, usePresentedFrame,
                                                   cropScale, render, &failure);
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

static UIImage *LGWallpaperUnderDock(UIView *background, CGFloat radius, CGFloat level) {
    // Measured on the 375 × 812 pt portrait Home Screen with the stock wallpaper.
    CGSize viewport = background.window.bounds.size;
    CGFloat scale = CGSizeEqualToSize(viewport, CGSizeMake(375.0, 812.0)) ? 0.912 : 1.0;
    return LGRenderWallpaper(background, scale, ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
        return LGCreateRefractedDockImage(source, crop, radius * cropScale, level);
    });
}

static void LGUpdateDockFill(UIView *background, CALayer *rim, CGFloat level) {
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
    solid.backgroundColor = [UIColor.secondarySystemBackgroundColor
        resolvedColorWithTraitCollection:background.traitCollection].CGColor;
    solid.opacity = 1.0 - level;
}

static void LGShowDockGlass(UIView *background, CALayer *rim, CGFloat level) {
    CALayer *preview = objc_getAssociatedObject(background, &DockGlassLayerKey);
    if (level <= 0.0) {
        [preview removeFromSuperlayer];
        objc_setAssociatedObject(background, &DockGlassLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(background, &DockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    preview.opacity = 0.72 * level;
    NSNumber *requestedLevel = @(level);
    if (!background.window || [requestedLevel isEqual:objc_getAssociatedObject(background, &DockGlassKey)]) {
        return;
    }

    objc_setAssociatedObject(background, &DockGlassKey, requestedLevel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        if (LGCurrentGlassLevel != level || objc_getAssociatedObject(background, &DockGlassKey) != requestedLevel) {
            return;
        }
        if (!LGHomeScreenIsVisible() || !background.window || rim.superlayer != background.layer) {
            NSLog(@"[LiquidGlass16] Capture postponed: home screen not ready");
            objc_setAssociatedObject(background, &DockGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }

        UIImage *image = LGWallpaperUnderDock(background, rim.cornerRadius, level);
        if (!image.CGImage) {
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
    CGFloat level = LGCurrentGlassLevel;
    rim.opacity = level;
    LGUpdateDockFill(background, rim, level);

    [CATransaction commit];
    LGShowDockGlass(background, rim, level);
}

%end
@interface CSProminentTimeView : UIView
@property (nonatomic, readonly) UILabel *textLabel;
@end

static char ClockGlassViewKey;
static char ClockGlassTextKey;
static char ClockStyledTextKey;
static char ClockStyledLevelKey;
static char ClockRimViewKey;
static char ClockRefractionViewKey;
static char ClockRefractionMaskKey;
static char ClockRefractionLevelKey;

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

static void LGShowClockRefraction(UILabel *label, UIVisualEffectView *glass, CGFloat level) {
    UIImageView *maskView = (UIImageView *)glass.maskView;
    if (!label.window || glass.hidden || !maskView.image.CGImage) {
        return;
    }

    UIImageView *refraction = objc_getAssociatedObject(glass, &ClockRefractionViewKey);
    if (!refraction) {
        refraction = [[UIImageView alloc] initWithFrame:(CGRect){CGPointZero, glass.bounds.size}];
        refraction.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [glass.contentView insertSubview:refraction atIndex:0];
        objc_setAssociatedObject(glass, &ClockRefractionViewKey, refraction, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    UIImage *glyphs = maskView.image;
    NSNumber *requestedLevel = @(level);
    refraction.alpha = 0.72 * level;
    if (objc_getAssociatedObject(refraction, &ClockRefractionMaskKey) == glyphs &&
        [requestedLevel isEqual:objc_getAssociatedObject(refraction, &ClockRefractionLevelKey)]) {
        return;
    }

    refraction.image = nil;
    objc_setAssociatedObject(refraction, &ClockRefractionMaskKey, glyphs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(refraction, &ClockRefractionLevelKey, requestedLevel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        if (LGCurrentGlassLevel != level || ((UIImageView *)glass.maskView).image != glyphs ||
            objc_getAssociatedObject(refraction, &ClockRefractionMaskKey) != glyphs ||
            objc_getAssociatedObject(refraction, &ClockRefractionLevelKey) != requestedLevel) {
            return;
        }
        if (!label.window || !glass.window || glass.hidden) {
            objc_setAssociatedObject(refraction, &ClockRefractionMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }

        refraction.image = LGRenderWallpaper(label, 1.0, ^CGImageRef(CGImageRef source, CGRect crop, CGFloat cropScale) {
            return LGCreateRefractedClockImage(source, crop, glyphs.CGImage, glyphs.scale, level);
        });
    });
}

static NSAttributedString *LGClockTextAtLevel(NSAttributedString *text, CGFloat level) {
    NSMutableAttributedString *styled = [text mutableCopy];
    NSRange characters = NSMakeRange(0, styled.length);
    [styled removeAttribute:NSShadowAttributeName range:characters];
    [styled removeAttribute:NSBackgroundColorAttributeName range:characters];
    for (NSAttributedStringKey attribute in @[NSForegroundColorAttributeName, NSStrokeColorAttributeName]) {
        [text enumerateAttribute:attribute inRange:characters options:0
                     usingBlock:^(id value, NSRange range, BOOL *stop) {
            if (!value && attribute == NSStrokeColorAttributeName) {
                return;
            }
            UIColor *color = [value isKindOfClass:UIColor.class] ? value : UIColor.labelColor;
            CGFloat alpha = CGColorGetAlpha(color.CGColor) * (1.0 - level);
            [styled addAttribute:attribute value:[color colorWithAlphaComponent:alpha] range:range];
        }];
    }
    return styled;
}

static void LGApplyClockGlass(CSProminentTimeView *clock) {
    if (![clock respondsToSelector:@selector(textLabel)]) {
        return;
    }

    UILabel *label = clock.textLabel;
    UIVisualEffectView *glass = objc_getAssociatedObject(clock, &ClockGlassViewKey);
    if (![label isKindOfClass:UILabel.class] || !label.superview || CGRectIsEmpty(label.bounds)) {
        [glass removeFromSuperview];
        return;
    }

    NSAttributedString *currentText = label.attributedText;
    NSAttributedString *styledText = objc_getAssociatedObject(label, &ClockStyledTextKey);
    BOOL alreadyStyled = styledText && [currentText isEqualToAttributedString:styledText];
    NSAttributedString *previous = objc_getAssociatedObject(glass, &ClockGlassTextKey);
    CGFloat level = LGCurrentGlassLevel;
    if (level <= 0.0) {
        [glass removeFromSuperview];
        UIImageView *refraction = objc_getAssociatedObject(glass, &ClockRefractionViewKey);
        refraction.image = nil;
        if (refraction) {
            objc_setAssociatedObject(refraction, &ClockRefractionMaskKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (alreadyStyled && previous.length) {
            objc_setAssociatedObject(label, &ClockStyledTextKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
            label.attributedText = previous;
        }
        return;
    }

    NSAttributedString *text = alreadyStyled ? previous : currentText;
    if (!text.length && label.text.length) {
        text = [[NSAttributedString alloc] initWithString:label.text attributes:@{
            NSFontAttributeName: label.font ?: [UIFont systemFontOfSize:UIFont.labelFontSize],
            NSForegroundColorAttributeName: label.textColor ?: UIColor.labelColor
        }];
    }
    if (!text.length) {
        [glass removeFromSuperview];
        return;
    }

    if (!glass) {
        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
        glass = [[UIVisualEffectView alloc] initWithEffect:blur];
        glass.userInteractionEnabled = NO;
        glass.accessibilityElementsHidden = YES;
        objc_setAssociatedObject(clock, &ClockGlassViewKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    glass.bounds = label.bounds;
    glass.center = label.center;
    glass.transform = label.transform;
    glass.hidden = label.hidden;
    if (glass.superview != label.superview) {
        [label.superview insertSubview:glass belowSubview:label];
    }

    if (!previous || ![text isEqualToAttributedString:previous] ||
        !CGRectEqualToRect(glass.maskView.frame, label.bounds)) {
        UIImage *mask = LGClockMask(label, text);
        UIImage *rim = LGClockRim(mask);
        if (!mask.CGImage || !rim.CGImage) {
            [glass removeFromSuperview];
            if (alreadyStyled) {
                objc_setAssociatedObject(label, &ClockStyledTextKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
                label.attributedText = text;
            }
            return;
        }

        UIImageView *maskView = [[UIImageView alloc] initWithImage:mask];
        maskView.frame = label.bounds;
        glass.maskView = maskView;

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

    UIImageView *rimView = objc_getAssociatedObject(glass, &ClockRimViewKey);
    rimView.alpha = level;
    NSNumber *styledLevel = objc_getAssociatedObject(label, &ClockStyledLevelKey);
    if (!alreadyStyled || styledLevel.doubleValue != level) {
        label.attributedText = LGClockTextAtLevel(text, level);
        objc_setAssociatedObject(label, &ClockStyledTextKey, label.attributedText, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(label, &ClockStyledLevelKey, @(level), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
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

%end

%ctor {
    @autoreleasepool {
        LGCurrentGlassLevel = LGReadGlassLevel();
        LGGlassViews = [NSHashTable weakObjectsHashTable];
        int token;
        notify_register_dispatch(LGGlassPreferencesChanged, &token, dispatch_get_main_queue(), ^(int changedToken) {
            CGFloat level = LGReadGlassLevel();
            if (level == LGCurrentGlassLevel) {
                return;
            }

            LGCurrentGlassLevel = level;
            for (UIView *view in LGGlassViews.allObjects) {
                [view setNeedsLayout];
            }
        });
        %init;
    }
}
