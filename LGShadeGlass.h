#pragma once

#import "LGGlassView.h"
#import "LGShadeGeometry.h"

// Included by Tweak.xm after the shared material helpers and preferences.
@interface LGShadeClip : NSObject
@property (nonatomic, weak) CALayer *layer;
@property (nonatomic, strong) CAShapeLayer *mask;
@property (nonatomic) BOOL rounded;
@property (nonatomic) BOOL originalClips;
@property (nonatomic) CGFloat originalRadius;
@property (nonatomic) CACornerMask originalCorners;
@property (nonatomic) CGFloat appliedRadius;
@property (nonatomic) CGRect maskedBounds;
@property (nonatomic) CGFloat maskedHeight;
@property (nonatomic) CGFloat maskedRadius;
- (void)clipHeight:(CGFloat)height radius:(CGFloat)radius;
- (void)restore;
@end

@implementation LGShadeClip
- (void)clipHeight:(CGFloat)height radius:(CGFloat)radius {
    CALayer *layer = self.layer;
    // A native transition may install its own mask. Never replace that mask.
    if (!layer || (layer.mask && layer.mask != self.mask)) return;
    CGRect bounds = layer.bounds;
    height = MAX(0.0, MIN(height, CGRectGetHeight(bounds)));
    radius = MIN(radius, MIN(CGRectGetWidth(bounds), height) * 0.5);
    if (fabs(height - CGRectGetHeight(bounds)) < 0.01) {
        // Notification Center already clips to its bounds. Use the layer's
        // native lower-corner clip, not an extra full-screen shape mask.
        if (layer.mask == self.mask) layer.mask = nil;
        if (!self.rounded) {
            self.originalClips = layer.masksToBounds;
            self.originalRadius = layer.cornerRadius;
            self.originalCorners = layer.maskedCorners;
            self.rounded = YES;
        }
        self.appliedRadius = radius;
        layer.cornerRadius = radius;
        layer.maskedCorners = kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
        layer.masksToBounds = YES;
        return;
    }
    if (self.rounded) [self restore];
    if (!self.mask) self.mask = [CAShapeLayer layer];
    if (layer.mask == self.mask && CGRectEqualToRect(self.maskedBounds, bounds) &&
        self.maskedHeight == height && self.maskedRadius == radius) return;
    self.maskedBounds = bounds;
    self.maskedHeight = height;
    self.maskedRadius = radius;
    self.mask.frame = bounds;
    // Put the top corners above the viewport; only the moving bottom is rounded.
    CGRect rect = CGRectMake(0.0, -radius, CGRectGetWidth(bounds), height + radius);
    self.mask.path = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius].CGPath;
    layer.mask = self.mask;
}
- (void)restore {
    CALayer *layer = self.layer;
    if (self.mask && layer.mask == self.mask) layer.mask = nil;
    if (self.rounded) {
        // UIKit may update the radius independently during the transition.
        // Restore each property we still own instead of leaving our bottom-only
        // corners behind when just one native property has changed.
        if (layer.cornerRadius == self.appliedRadius) layer.cornerRadius = self.originalRadius;
        if (layer.maskedCorners == (kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner))
            layer.maskedCorners = self.originalCorners;
        if (layer.masksToBounds) layer.masksToBounds = self.originalClips;
        self.rounded = NO;
    }
}
@end

@interface LGShadeTransitionState : NSObject
@property (nonatomic, weak) UIView *source;
@property (nonatomic, weak) UIView *content;
@property (nonatomic, weak) UIView *nativeBackground;
@property (nonatomic) BOOL notifications;
@property (nonatomic, strong) LGGlassView *glass;
@property (nonatomic, weak) UIView *motionView;
@property (nonatomic, weak) UIView *settleView;
@property (nonatomic) BOOL settleUsesOpacity;
@property (nonatomic) BOOL settling;
@property (nonatomic) CGFloat settleStartProgress;
@property (nonatomic) CGFloat settleStartValue;
@property (nonatomic) CGFloat settleEndValue;
@property (nonatomic) CGFloat displayProgress;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) LGShadeClip *sourceClip;
@property (nonatomic, strong) LGShadeClip *contentClip;
@property (nonatomic) CGFloat targetProgress;
@property (nonatomic) BOOL hasProgress;
@property (nonatomic) CFTimeInterval settledAt;
- (void)start;
- (void)setControlCenterProgress:(CGFloat)progress interactive:(BOOL)interactive;
- (void)restore;
- (void)bindContent:(UIView *)content;
@end

@implementation LGShadeTransitionState
- (void)prepareSurface {
    UIView *source = self.source;
    if (!source || self.glass) return;
    self.glass = [[LGGlassView alloc] initWithFrame:source.bounds];
    self.glass.suppressWallpaperRevealAnimation = YES;
    self.glass.hidden = YES;
    self.glass.layer.shadowOpacity = 0.0;
    [self.glass updateRimIntensity:LGFolderRimIntensity];
    if (self.notifications) [source addSubview:self.glass];
    else [source insertSubview:self.glass atIndex:0];
    self.sourceClip = [LGShadeClip new];
    self.sourceClip.layer = source.layer;
    if (self.content && self.content != source) {
        self.contentClip = [LGShadeClip new];
        self.contentClip.layer = self.content.layer;
    }
}
- (void)bindContent:(UIView *)content {
    if (self.content == content && (self.contentClip || !content)) return;
    [self.contentClip restore];
    self.content = content;
    self.contentClip = nil;
    if (content && content != self.source) {
        self.contentClip = [LGShadeClip new];
        self.contentClip.layer = content.layer;
    }
}
- (CGFloat)nativeValueForView:(UIView *)view presentation:(BOOL)presentation opacity:(BOOL)opacity {
    CALayer *layer = presentation ? (view.layer.presentationLayer ?: view.layer) : view.layer;
    if (opacity) return layer.opacity;
    CALayer *root = presentation ? (view.window.layer.presentationLayer ?: view.window.layer) : view.window.layer;
    if (!root) return layer.position.y;
    return CGRectGetMinY([layer convertRect:layer.bounds toLayer:root]);
}
- (void)start {
    if (!self.source.window || self.link) return;
    self.settledAt = 0.0;
    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(update:)];
    [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)setControlCenterProgress:(CGFloat)progress interactive:(BOOL)interactive {
    progress = LGShadeClampProgress(progress);
    if (!self.hasProgress || interactive || UIAccessibilityIsReduceMotionEnabled()) {
        self.displayProgress = progress;
        self.settling = NO;
    } else if (fabs(progress - self.targetProgress) > 0.0001) {
        // Follow the system's actual presentation layer after release. A second
        // spring has different timing and can leave a second edge on screen.
        self.settleStartProgress = self.displayProgress;
        self.settleView = self.nativeBackground;
        self.settleUsesOpacity = YES;
        self.settleStartValue = [self nativeValueForView:self.settleView presentation:YES opacity:YES];
        self.settleEndValue = [self nativeValueForView:self.settleView presentation:NO opacity:YES];
        if (!self.settleView || fabs(self.settleEndValue - self.settleStartValue) < 0.0001) {
            self.settleView = self.motionView;
            self.settleUsesOpacity = NO;
            self.settleStartValue = [self nativeValueForView:self.settleView presentation:YES opacity:NO];
            self.settleEndValue = [self nativeValueForView:self.settleView presentation:NO opacity:NO];
        }
        self.settling = self.settleView && fabs(self.settleEndValue - self.settleStartValue) >= 0.0001;
        if (!self.settling) self.displayProgress = progress;
    }
    self.hasProgress = YES;
    self.targetProgress = progress;
    [self start];
}
- (void)renderProgress:(CGFloat)progress {
    LGMaterialSection section = self.notifications ? LGMaterialSectionNotifications : LGMaterialSectionControlCenter;
    const CGFloat LGCurrentGlassLevel = LGMaterialLevelForSection(section);
    const CGFloat LGGlassTintAmount = LGMaterialTintForSection(section);
    UIView *source = self.source;
    CGFloat width = CGRectGetWidth(source.bounds);
    CGFloat height = CGRectGetHeight(source.bounds);
    if (width <= 0.0 || height <= 0.0) return;
    [self prepareSurface];
    CGFloat radius = MIN(39.0, width * 0.12);
    self.glass.keepsLightGlass = !LGSectionMaterialCache[self.notifications
        ? LGMaterialSectionNotifications : LGMaterialSectionControlCenter].darken;
    self.glass.hidden = NO;
    self.glass.frame = CGRectMake(0.0, self.notifications ? 0.0 : (progress - 1.0) * height, width, height);
    self.glass.alpha = LGCurrentGlassLevel * LGShadeEdgeVisibility(progress);
    [self.glass updateCornerRadius:radius];
    [self.glass layoutIfNeeded];
    CALayer *anchor = self.glass.opticalOverlayAnchor;
    CALayer *host = anchor.superlayer;
    // The full-size native surface already supplies its background and blur.
    // Use only our optical overlay here: a folder lens on a window-clipped
    // texture bends the entire wallpaper and can reproduce foreground content.
    LGRemoveLiveBackdrop(host);
    [self.glass setLiveRefractionActive:YES];
    [self.glass updateBackdropLuma:0.65 tintStrength:LGGlassTintAmount];
    [self.sourceClip clipHeight:self.notifications ? height : progress * height radius:radius];
    [self.contentClip clipHeight:CGRectGetHeight(self.content.bounds) radius:radius];
}
- (void)restore {
    [self.sourceClip restore];
    [self.contentClip restore];
    self.glass.hidden = YES;
    LGRemoveLiveBackdrop(self.glass.opticalOverlayAnchor.superlayer);
}
- (void)update:(CADisplayLink *)link {
    UIView *source = self.source;
    UIWindow *window = source.window;
    BOOL visible = window && !window.hidden && !source.hidden && window.alpha > 0.01;
    CGFloat progress = self.targetProgress;
    if (self.notifications && visible) {
        CALayer *layer = source.layer.presentationLayer ?: source.layer;
        CALayer *root = window.layer.presentationLayer ?: window.layer;
        CGRect rect = [layer convertRect:layer.bounds toLayer:root];
        progress = LGShadeProgressForFrame(CGRectGetMinY(rect), CGRectGetHeight(rect),
                                          CGRectGetMinY(window.bounds), CGRectGetHeight(window.bounds));
    } else if (!self.notifications) {
        if (self.settling) {
            CGFloat value = [self nativeValueForView:self.settleView presentation:YES opacity:self.settleUsesOpacity];
            self.displayProgress = LGShadeProgressForNativeTransition(self.settleStartProgress, self.targetProgress,
                self.settleStartValue, self.settleEndValue, value);
            if (fabs(self.displayProgress - self.targetProgress) < 0.0001) self.settling = NO;
        }
        progress = self.displayProgress;
    }
    BOOL active = visible && progress > 0.0005 && progress < 0.9995 &&
        LGMaterialLevelForSection(self.notifications ? LGMaterialSectionNotifications : LGMaterialSectionControlCenter) > 0.0 && !UIAccessibilityIsReduceTransparencyEnabled();
    [UIView performWithoutAnimation:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (active) [self renderProgress:progress];
        else [self restore];
        [CATransaction commit];
    }];
    if (active) self.settledAt = 0.0;
    else if (!self.settledAt) self.settledAt = link.timestamp;
    else if (link.timestamp - self.settledAt >= 0.15) {
        [link invalidate];
        self.link = nil;
    }
}
@end

static UIView *LGShadeFindView(UIView *root, Class cls, NSUInteger depth) {
    if (!root || !cls) return nil;
    if ([root isKindOfClass:cls]) return root;
    if (depth) for (UIView *child in root.subviews) {
        UIView *found = LGShadeFindView(child, cls, depth - 1);
        if (found) return found;
    }
    return nil;
}

@protocol LGShadeProgressReading
- (double)clampedPresentationProgress;
- (double)presentationProgress;
- (BOOL)isInteractive;
@end

static BOOL LGShadeReadProgress(id transition, CGFloat *progress, BOOL *interactive) {
    if (!transition) return NO;
    SEL selector = @selector(clampedPresentationProgress);
    Method getter = class_getInstanceMethod([transition class], selector);
    if (!getter) {
        selector = @selector(presentationProgress);
        getter = class_getInstanceMethod([transition class], selector);
    }
    char type[8] = {};
    if (getter) method_getReturnType(getter, type, sizeof(type));
    if (!getter || strcmp(type, "d") || method_getNumberOfArguments(getter) != 2) return NO;
    *progress = selector == @selector(clampedPresentationProgress)
        ? [(id<LGShadeProgressReading>)transition clampedPresentationProgress]
        : [(id<LGShadeProgressReading>)transition presentationProgress];
    *interactive = [transition respondsToSelector:@selector(isInteractive)] &&
        [(id<LGShadeProgressReading>)transition isInteractive];
    return YES;
}

static id LGShadeObjectFromIvar(id owner, const char *name) {
    Ivar ivar = owner ? class_getInstanceVariable([owner class], name) : NULL;
    return ivar && ivar_getTypeEncoding(ivar)[0] == '@' ? object_getIvar(owner, ivar) : nil;
}

static char LGShadeStateKey;
static void LGUpdateControlCenterShade(UIViewController *controller, id transition) {
    CGFloat progress = 0.0;
    BOOL interactive = NO;
    if (!LGShadeReadProgress(transition, &progress, &interactive)) return;
    LGShadeTransitionState *state = objc_getAssociatedObject(controller, &LGShadeStateKey);
    if (!state) {
        state = [LGShadeTransitionState new];
        state.source = controller.view;
        state.nativeBackground = LGViewFromIvar(controller, "_backgroundView");
        state.motionView = LGShadeFindView(controller.view, NSClassFromString(@"CCUIStatusBar"), 12);
        objc_setAssociatedObject(controller, &LGShadeStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [state setControlCenterProgress:progress interactive:interactive];
}

static char LGShadeWindowStateKey;
static void LGRefreshNotificationShade(UIView *view) {
    UIWindow *window = view.window;
    if (!window) return;
    LGShadeTransitionState *state = objc_getAssociatedObject(window, &LGShadeWindowStateKey);
    if (!state || state.source.window != window) {
        UIView *background = LGShadeFindView(window, NSClassFromString(@"SBCoverSheetPanelBackgroundContainerView"), 8);
        if (!background) return;
        state = objc_getAssociatedObject(background, &LGShadeStateKey);
        if (!state) {
            state = [LGShadeTransitionState new];
            state.notifications = YES;
            state.source = background;
            objc_setAssociatedObject(background, &LGShadeStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        objc_setAssociatedObject(window, &LGShadeWindowStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!state.content || state.content.window != window)
        [state bindContent:LGShadeFindView(window, NSClassFromString(@"CSCoverSheetView"), 12)];
    [state start];
}
