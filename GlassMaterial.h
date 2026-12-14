#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "GlassPreferences.h"
#import "LGGlassView.h"

static char LGMaterialLayerKey;
static CGFloat LGGlassTintAmount = LGDefaultGlassTintPercent / 100.0;

static CGFloat LGGlassTintOpacity(CGFloat level, CGFloat tint = LGGlassTintAmount) {
    CGFloat blend = tint * tint * (3.0 - 2.0 * tint);
    return level * (0.025 + 0.42 * blend);
}

static UIColor *LGGlassTintForAppearance(UIView *view, CGFloat opacity, CGFloat level) {
    UIUserInterfaceStyle style = view.window.screen.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) style = view.traitCollection.userInterfaceStyle;
    BOOL dark = style == UIUserInterfaceStyleDark && LGDarkenGlassForView(view);
    CGFloat shade = dark ? LGDarkGlassShadeOpacity * level : 0.0;
    CGFloat alpha = shade + opacity * (1.0 - shade);
    CGFloat white = alpha > 0.0 ? opacity * (1.0 - shade) / alpha : 1.0;
    return [UIColor colorWithWhite:white alpha:alpha];
}

static UIColor *LGGlassTintColor(UIView *view, CGFloat level) {
    return LGGlassTintForAppearance(view, LGGlassTintOpacity(level, LGMaterialTintForView(view)), level);
}

@interface LGGlassEdge : CALayer
@property (nonatomic, strong, readonly) CAGradientLayer *bevel;
@property (nonatomic, strong, readonly) CAGradientLayer *highlight;
- (void)updateForBounds:(CGRect)bounds radius:(CGFloat)radius
           cornerCurve:(CALayerCornerCurve)cornerCurve level:(CGFloat)level;
- (void)setMaterialTint:(UIColor *)color;
@end

@implementation LGGlassEdge {
    CALayer *_materialTint;
}

- (instancetype)init {
    self = [super init];
    if (!self) {
        return nil;
    }

    _materialTint = [CALayer layer];
    [self addSublayer:_materialTint];

    _bevel = [CAGradientLayer layer];
    _bevel.startPoint = CGPointMake(0.03, 0.0);
    _bevel.endPoint = CGPointMake(0.97, 1.0);
    _bevel.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.36].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.05].CGColor,
        (__bridge id)[UIColor colorWithWhite:0.0 alpha:0.26].CGColor,
        (__bridge id)[UIColor colorWithWhite:0.0 alpha:0.57].CGColor,
        (__bridge id)[UIColor colorWithWhite:0.0 alpha:0.08].CGColor,
    ];
    _bevel.locations = @[@0.0, @0.30, @0.54, @0.77, @1.0];
    _bevel.mask = [CALayer layer];
    // Nested strokes give the bevel a soft falloff into the clear center.
    const float bandOpacities[] = {0.10, 0.18, 0.27, 0.42};
    for (float opacity : bandOpacities) {
        CALayer *band = [CALayer layer];
        band.borderColor = UIColor.whiteColor.CGColor;
        band.opacity = opacity;
        [_bevel.mask addSublayer:band];
    }
    [self addSublayer:_bevel];

    _highlight = [CAGradientLayer layer];
    _highlight.startPoint = CGPointMake(0.02, 0.10);
    _highlight.endPoint = CGPointMake(0.96, 0.94);
    _highlight.colors = @[
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.88].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.29].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.09].CGColor,
        (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.70].CGColor,
    ];
    _highlight.locations = @[@0.0, @0.22, @0.56, @1.0];
    _highlight.mask = [CALayer layer];
    _highlight.mask.borderColor = UIColor.whiteColor.CGColor;
    [self addSublayer:_highlight];
    return self;
}

- (void)updateForBounds:(CGRect)bounds radius:(CGFloat)radius
           cornerCurve:(CALayerCornerCurve)cornerCurve level:(CGFloat)level {
    self.frame = bounds;
    _materialTint.frame = self.bounds;
    _materialTint.cornerRadius = radius;
    _materialTint.cornerCurve = cornerCurve;
    self.bevel.opacity = level;
    self.highlight.opacity = level;

    CGFloat shortSide = MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    CGFloat inset = MIN(0.65, shortSide * 0.04);
    CGFloat width = MIN(8.0, MIN(shortSide * 0.11, radius * 0.34));
    self.bevel.frame = CGRectInset(self.bounds, inset, inset);
    self.bevel.mask.frame = self.bevel.bounds;
    CGFloat bandWidth = width;
    for (CALayer *band in self.bevel.mask.sublayers) {
        band.frame = self.bevel.mask.bounds;
        band.cornerRadius = MAX(0.0, radius - inset);
        band.cornerCurve = cornerCurve;
        band.borderWidth = bandWidth;
        bandWidth *= 0.55;
    }

    self.highlight.frame = self.bounds;
    self.highlight.mask.frame = self.highlight.bounds;
    self.highlight.mask.cornerRadius = radius;
    self.highlight.mask.cornerCurve = cornerCurve;
    self.highlight.mask.borderWidth = MIN(0.84, shortSide * 0.10);
}

- (void)setMaterialTint:(UIColor *)color {
    _materialTint.backgroundColor = color.CGColor;
}

@end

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

static void LGApplyMaterial(UIView *owner, UIView *background, CGFloat radius, CGFloat level,
                            BOOL outlineOnly = NO, BOOL aboveNativeFill = NO, BOOL outsideBackground = NO) {
    level = LGMaterialLevelForView(background ?: owner);
    if (level <= 0.0 || !background || !owner.window || owner.hidden || background.hidden || CGRectIsEmpty(background.bounds) ||
        (background != owner && ![background isDescendantOfView:owner])) {
        LGRemoveMaterial(owner);
        return;
    }

    UIView *host = [background isKindOfClass:UIVisualEffectView.class]
        ? ((UIVisualEffectView *)background).contentView : background;
    UIView *parent = outsideBackground ? background.superview : nil;
    CALayer *hostLayer = parent ? parent.layer : host.layer;
    CGRect frame = parent ? [background convertRect:background.bounds toView:parent] : host.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    CALayer *surface = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    if (!surface) {
        surface = [CALayer layer];
        surface.masksToBounds = YES;
        surface.borderColor = [UIColor colorWithWhite:0.0 alpha:0.34].CGColor;
        [surface addSublayer:[CALayer layer]];

        [surface addSublayer:[LGGlassEdge layer]];
        objc_setAssociatedObject(owner, &LGMaterialLayerKey, surface, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (surface.superlayer != hostLayer) {
        [hostLayer insertSublayer:surface atIndex:0];
    }
    surface.frame = frame;
    surface.cornerRadius = MIN(radius, MIN(CGRectGetWidth(frame), CGRectGetHeight(frame)) * 0.5);
    surface.cornerCurve = kCACornerCurveContinuous;
    surface.zPosition = outlineOnly || aboveNativeFill ? 1.0 : 0.0;
    surface.backgroundColor = nil;
    surface.borderWidth = outlineOnly ? 0.0 : (radius > 0.0 ? 0.65 : 0.5) * level;

    CALayer *refraction = surface.sublayers.firstObject;
    refraction.frame = surface.bounds;
    refraction.opacity = 0.72 * level;

    LGGlassEdge *edge = (LGGlassEdge *)surface.sublayers.lastObject;
    CGFloat edgeLevel = outlineOnly ? 0.78 * level : (radius > 0.0 ? 1.0 : 0.45) * level;
    [edge updateForBounds:surface.bounds radius:surface.cornerRadius cornerCurve:surface.cornerCurve level:edgeLevel];
    [edge setMaterialTint:outlineOnly ? nil : LGGlassTintColor(owner, level)];
    [CATransaction commit];
}

static inline void LGSetMaterialRefraction(UIView *owner, CGImageRef image) {
    CALayer *surface = objc_getAssociatedObject(owner, &LGMaterialLayerKey);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    surface.sublayers.firstObject.contents = (__bridge id)image;
    [CATransaction commit];
}
