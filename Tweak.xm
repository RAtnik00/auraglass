#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

@interface SBDockView : UIView
@end

static char DockRimKey;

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

    CALayer *rim = objc_getAssociatedObject(background, &DockRimKey);
    if (!rim) {
        rim = [CALayer layer];
        rim.borderWidth = 1.0;
        rim.borderColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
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

    [CATransaction commit];
}

%end