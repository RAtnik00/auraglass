#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static char LGMaterialLayerKey;

static UIColor *LGMaterialTint(UIView *owner, CGFloat level) {
    UIColor *tint = [UIColor.systemBackgroundColor resolvedColorWithTraitCollection:owner.traitCollection];
    return [tint colorWithAlphaComponent:0.12 + 0.32 * (1.0 - level)];
}

static UIView *LGMaterialBackground(UIView *view, CGSize reference, NSUInteger depth) {
    Class materialClass = NSClassFromString(@"MTMaterialView");
    CGSize size = view.bounds.size;
    if (([view isKindOfClass:UIVisualEffectView.class] || [view isKindOfClass:materialClass]) &&
        size.width >= reference.width * 0.70 && size.height >= reference.height * 0.65 && !view.hidden) {
        return view;
    }
    if (depth > 0 && !view.hidden) {
        for (UIView *child in view.subviews) {
            UIView *background = LGMaterialBackground(child, reference, depth - 1);
            if (background) {
                return background;
            }
        }
    }
    return nil;
}

static void LGRemoveMaterial(UIView *owner) {
    CALayer *layer = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    if (layer) {
        [layer removeFromSuperlayer];
        objc_setAssociatedObject(owner, &LGMaterialLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void LGApplyMaterial(UIView *owner, UIView *background, CGFloat radius, CGFloat level) {
    if (!background || !owner.window || owner.hidden || background.hidden || CGRectIsEmpty(background.bounds) ||
        (background != owner && ![background isDescendantOfView:owner])) {
        LGRemoveMaterial(owner);
        return;
    }

    UIView *host = [background isKindOfClass:UIVisualEffectView.class]
        ? ((UIVisualEffectView *)background).contentView : background;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    CALayer *surface = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    if (!surface) {
        surface = [CALayer layer];
        surface.masksToBounds = YES;
        surface.borderColor = [UIColor colorWithWhite:0.0 alpha:0.34].CGColor;
        [surface addSublayer:[CALayer layer]];

        CAGradientLayer *highlight = [CAGradientLayer layer];
        highlight.startPoint = CGPointMake(0.16, 0.0);
        highlight.endPoint = CGPointMake(0.84, 1.0);
        highlight.colors = @[
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.59].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.08].CGColor,
            (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.34].CGColor,
        ];
        highlight.locations = @[@0.0, @0.55, @1.0];
        highlight.mask = [CALayer layer];
        highlight.mask.borderColor = UIColor.whiteColor.CGColor;
        highlight.mask.borderWidth = 0.75;
        [surface addSublayer:highlight];
        objc_setAssociatedObject(owner, &LGMaterialLayerKey, surface, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (surface.superlayer != host.layer) {
        [host.layer insertSublayer:surface atIndex:0];
    }
    surface.frame = host.bounds;
    surface.cornerRadius = MIN(radius, MIN(CGRectGetWidth(host.bounds), CGRectGetHeight(host.bounds)) * 0.5);
    surface.cornerCurve = kCACornerCurveContinuous;
    surface.backgroundColor = LGMaterialTint(owner, level).CGColor;
    surface.borderWidth = radius > 0.0 ? 1.5 : 0.5;

    CALayer *refraction = surface.sublayers.firstObject;
    refraction.frame = surface.bounds;
    refraction.opacity = 0.72 * level;

    CAGradientLayer *highlight = (CAGradientLayer *)surface.sublayers.lastObject;
    highlight.frame = CGRectInset(surface.bounds, 0.5, 0.5);
    highlight.opacity = (radius > 0.0 ? 1.0 : 0.45) * (0.25 + 0.75 * level);
    highlight.mask.frame = highlight.bounds;
    highlight.mask.cornerRadius = MAX(0.0, surface.cornerRadius - 0.5);
    highlight.mask.cornerCurve = surface.cornerCurve;
    [CATransaction commit];
}

static inline void LGSetMaterialRefraction(UIView *owner, CGImageRef image) {
    CALayer *surface = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    surface.sublayers.firstObject.contents = (__bridge id)image;
    [CATransaction commit];
}
