#import <UIKit/UIKit.h>
#import <notify.h>
#import "GlassMaterial.h"
#import "GlassPreferences.h"

static CGFloat LGAppGlassLevel = 1.0;
static NSHashTable<UIView *> *LGAppGlassViews;

@interface _UIBarBackground : UIView @end
@interface _UIContextMenuListView : UIView @end
@interface _UIAlertControllerInterfaceActionGroupView : UIView @end
@interface _UISearchBarSearchFieldBackgroundView : UIView @end

static void LGStyleAppGlass(UIView *owner, UIView *background, CGFloat radius) {
    if (owner.window) {
        [LGAppGlassViews addObject:owner];
    }
    LGApplyMaterial(owner, background, radius, LGAppGlassLevel);
}

%hook _UIBarBackground

- (void)layoutSubviews {
    %orig;
    UIView *bar = self.superview;
    if ([bar isKindOfClass:UINavigationBar.class] || [bar isKindOfClass:UITabBar.class] ||
        [bar isKindOfClass:UIToolbar.class]) {
        // Preserve application-provided backgrounds and scroll-edge appearance.
        LGStyleAppGlass(self, LGMaterialBackground(self, self.bounds.size, 2), 0.0);
    } else {
        LGRemoveMaterial(self);
    }
}

%end

%hook _UISearchBarSearchFieldBackgroundView

- (void)layoutSubviews {
    %orig;
    CGFloat radius = CGRectGetHeight(self.bounds) * 0.5;
    LGStyleAppGlass(self, self, radius);
}

%end

%hook _UIContextMenuListView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGMaterialBackground(self, self.bounds.size, 2);
    LGStyleAppGlass(self, background, background.layer.cornerRadius ?: 24.0);
}

%end

%hook _UIAlertControllerInterfaceActionGroupView

- (void)layoutSubviews {
    %orig;
    UIView *background = LGMaterialBackground(self, self.bounds.size, 2);
    LGStyleAppGlass(self, background, background.layer.cornerRadius ?: 24.0);
}

%end

%ctor {
    @autoreleasepool {
        LGAppGlassViews = [NSHashTable weakObjectsHashTable];
        int token;
        if (notify_register_dispatch(LGGlassPreferencesChanged, &token, dispatch_get_main_queue(), ^(int changedToken) {
            LGAppGlassLevel = LGReadSharedGlassLevel(changedToken);
            for (UIView *view in LGAppGlassViews.allObjects) {
                [view setNeedsLayout];
            }
        }) == NOTIFY_STATUS_OK) {
            LGAppGlassLevel = LGReadSharedGlassLevel(token);
        } else {
            LGAppGlassLevel = LGReadGlassLevel();
        }
        %init;
    }
}
