#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <notify.h>
#import "../LGGlassView.h"
#import "../GlassPreferences.h"
#import "../LiveRenderer/Backdrop.h"

static BOOL LGSpotlightDarkenGlass = YES;
static CGFloat LGSpotlightGlassLevel = 1.0;
static CGFloat LGSpotlightGlassTint = 0.35;
static NSHashTable<UIView *> *LGSpotlightOwners;
static char LGSpotlightGlassKey;

@interface LGSpotlightGlassState : NSObject
@property (nonatomic, weak) UIView *background;
@property (nonatomic, strong) LGGlassView *glass;
@property (nonatomic) float originalOpacity;
@property (nonatomic) float appliedOpacity;
@property (nonatomic) CGRect bounds;
@property (nonatomic) CGFloat radius;
@property (nonatomic) CGFloat level;
@property (nonatomic) CGFloat tint;
@property (nonatomic) uint64_t rendererVersion;
@property (nonatomic) UIUserInterfaceStyle style;
@property (nonatomic) BOOL configured;
@end
@implementation LGSpotlightGlassState
@end

static UIView *LGSpotlightViewIvar(id owner, const char *name) {
    Ivar ivar = owner ? class_getInstanceVariable([owner class], name) : NULL;
    if (!ivar || ivar_getTypeEncoding(ivar)[0] != '@') return nil;
    id value = object_getIvar(owner, ivar);
    return [value isKindOfClass:UIView.class] ? value : nil;
}

static void LGSpotlightRestore(LGSpotlightGlassState *state) {
    if (!state) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (state.background && state.background.layer.opacity == state.appliedOpacity)
        state.background.layer.opacity = state.originalOpacity;
    [state.glass removeFromSuperview];
    LGRemoveLiveBackdrop(state.glass.opticalOverlayAnchor.superlayer);
    [CATransaction commit];
}

static void LGSpotlightApplyGlass(UIView *owner, UIView *background, CGFloat radius, BOOL subtle) {
    [LGSpotlightOwners addObject:owner];
    LGSpotlightGlassState *state = objc_getAssociatedObject(owner, &LGSpotlightGlassKey);
    BOOL enabled = owner.window && background.superview && !background.hidden &&
        !CGRectIsEmpty(background.bounds) && LGSpotlightGlassLevel > 0.0 && !UIAccessibilityIsReduceTransparencyEnabled();
    if (!enabled || (state && state.background != background)) {
        LGSpotlightRestore(state);
        objc_setAssociatedObject(owner, &LGSpotlightGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        state = nil;
    }
    if (!enabled) return;
    state.glass.keepsLightGlass = !LGSpotlightDarkenGlass;
    if (state.configured && state.background == background && state.glass.superview == background.superview &&
        CGRectEqualToRect(state.bounds, background.bounds) && state.radius == radius &&
        state.level == LGSpotlightGlassLevel && state.tint == LGSpotlightGlassTint &&
        state.rendererVersion == LGLiveRendererVersion && state.style == owner.traitCollection.userInterfaceStyle &&
        background.layer.opacity == state.appliedOpacity &&
        CGRectEqualToRect(state.glass.frame, [background convertRect:background.bounds toView:background.superview])) return;
    if (!state) {
        state = [LGSpotlightGlassState new];
        state.background = background;
        state.originalOpacity = background.layer.opacity;
        state.glass = [[LGGlassView alloc] initWithFrame:background.bounds];
        state.glass.suppressWallpaperRevealAnimation = YES;
        state.glass.layer.shadowOpacity = 0.0;
        [state.glass updateRimIntensity:subtle ? 0.45 : 0.76];
        [state.glass setLiveRefractionActive:YES];
        objc_setAssociatedObject(owner, &LGSpotlightGlassKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (background.layer.opacity != state.appliedOpacity) state.originalOpacity = background.layer.opacity;
    LGGlassView *glass = state.glass;
    glass.keepsLightGlass = !LGSpotlightDarkenGlass;
    UIView *parent = background.superview;
    if (glass.superview != parent) [parent insertSubview:glass aboveSubview:background];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    state.appliedOpacity = state.originalOpacity * (1.0 - 0.58 * LGSpotlightGlassLevel);
    background.layer.opacity = state.appliedOpacity;
    glass.frame = [background convertRect:background.bounds toView:parent];
    glass.alpha = LGSpotlightGlassLevel;
    [glass updateCornerRadius:radius];
    [glass updateBackdropLuma:0.50 tintStrength:LGSpotlightGlassTint];
    [glass layoutIfNeeded];
    CALayer *host = glass.opticalOverlayAnchor.superlayer;
    LGUpdateLiveBackdrop(host, glass.opticalOverlayAnchor, owner.traitCollection,
        LGHostIdentifierOpenFolder, host.cornerRadius, kCACornerCurveContinuous, subtle ? 0.18 : 1.0);
    [CATransaction commit];
    state.bounds = background.bounds;
    state.radius = radius;
    state.level = LGSpotlightGlassLevel;
    state.tint = LGSpotlightGlassTint;
    state.rendererVersion = LGLiveRendererVersion;
    state.style = owner.traitCollection.userInterfaceStyle;
    state.configured = YES;
}

%group LGSpotlightSearchField

@interface SPUITextField : UITextField @end
%hook SPUITextField
- (void)layoutSubviews {
    %orig;
    UIView *background = LGSpotlightViewIvar(self, "_blurView");
    if (!background || background.hidden) background = LGSpotlightViewIvar(self, "_materialView");
    LGSpotlightApplyGlass(self, background, 16.0, NO);
}
- (void)didMoveToWindow {
    %orig;
    [self setNeedsLayout];
}
%end

%end

static void LGSpotlightStyleCard(UIView *cell) {
    UIView *background = LGSpotlightViewIvar(cell, "_platterView");
    if (!background || background.superview != cell) background = LGSpotlightViewIvar(cell, "_backgroundView");
    if (background && ![background isDescendantOfView:cell]) background = nil;
    CGFloat radius = cell.layer.cornerRadius;
    if (radius <= 0.0) radius = 13.5;
    LGSpotlightApplyGlass(cell, background, radius, NO);
}

@interface SearchUICollectionViewCell : UICollectionViewCell @end
%hook SearchUICollectionViewCell
- (void)layoutSubviews {
    %orig;
    LGSpotlightStyleCard(self);
}
- (void)didMoveToWindow {
    %orig;
    [self setNeedsLayout];
}
- (void)prepareForReuse {
    %orig;
    LGSpotlightRestore(objc_getAssociatedObject(self, &LGSpotlightGlassKey));
    objc_setAssociatedObject(self, &LGSpotlightGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
%end

@interface SearchUITableViewCell : UITableViewCell @end
%hook SearchUITableViewCell
- (void)layoutSubviews {
    %orig;
    LGSpotlightStyleCard(self);
}
- (void)prepareForReuse {
    %orig;
    LGSpotlightRestore(objc_getAssociatedObject(self, &LGSpotlightGlassKey));
    objc_setAssociatedObject(self, &LGSpotlightGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
%end

static char LGSpotlightHeaderButtonPlateKey;
@interface SearchUITableHeaderView : UIView @end
%hook SearchUITableHeaderView
- (void)layoutSubviews {
    %orig;
    UIView *button = LGSpotlightViewIvar(self, "_headerOptionButton");
    if (!button || button.hidden || CGRectIsEmpty(button.bounds)) return;
    UIView *plate = objc_getAssociatedObject(button, &LGSpotlightHeaderButtonPlateKey);
    if (!plate) {
        plate = [[UIView alloc] initWithFrame:CGRectZero];
        plate.userInteractionEnabled = NO;
        [button insertSubview:plate atIndex:0];
        objc_setAssociatedObject(button, &LGSpotlightHeaderButtonPlateKey, plate, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    plate.frame = CGRectInset(button.bounds, -4.0, -1.0);
    LGSpotlightApplyGlass(self, plate, CGRectGetHeight(plate.bounds) * 0.5, YES);
}
%end

static void LGSpotlightReadRenderer(int token) {
    uint64_t version = 0;
    if (notify_get_state(token, &version) != NOTIFY_STATUS_OK) version = 0;
    LGLiveRendererVersion = LGValidRendererVersion(version);
    for (UIView *owner in LGSpotlightOwners.allObjects) [owner setNeedsLayout];
}

%ctor {
    @autoreleasepool {
        LGSpotlightOwners = [NSHashTable weakObjectsHashTable];
        CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
        LGSectionMaterialSettings search = LGReadSectionMaterial(LGMaterialSectionSearch);
        LGSpotlightGlassLevel = search.level;
        LGSpotlightGlassTint = search.tint;
        LGSpotlightDarkenGlass = search.darken;
        int rendererToken;
        if (notify_register_dispatch(LGRendererStatusNotification, &rendererToken, dispatch_get_main_queue(), ^(int token) {
            LGSpotlightReadRenderer(token);
        }) == NOTIFY_STATUS_OK) LGSpotlightReadRenderer(rendererToken);
        int preferencesToken;
        notify_register_dispatch(LGGlassPreferencesChanged, &preferencesToken, dispatch_get_main_queue(), ^(int token) {
            CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
            LGSectionMaterialSettings search = LGReadSectionMaterial(LGMaterialSectionSearch);
            LGSpotlightGlassLevel = search.level;
            LGSpotlightGlassTint = search.tint;
            LGSpotlightDarkenGlass = search.darken;
            for (UIView *owner in LGSpotlightOwners.allObjects) [owner setNeedsLayout];
        });
        [NSNotificationCenter.defaultCenter addObserverForName:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            for (UIView *owner in LGSpotlightOwners.allObjects) [owner setNeedsLayout];
        }];
        %init;
        // iOS 18 animates the text field alongside the keyboard with its own geometry.
        if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 18) {
            %init(LGSpotlightSearchField);
        }
    }
}
