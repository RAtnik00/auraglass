#pragma once

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "LGHostRegistry.h"
#import "RendererStatus.h"

// Backdrop configuration adapted from Liquid (Gl)ass 0.1.0b by dylv and contributors (GPL-3.0).
// https://github.com/winaviation-tweaks/liquidass/blob/0.1.0b/Shared/LGLiveBackdropView.m
@protocol LGBackdropFilter
+ (id)filterWithType:(NSString *)type;
@end

static uint64_t LGLiveRendererVersion;
static char LGBackdropLayerKey;
static char LGBackdropFilterKey;

static void LGRemoveLiveBackdrop(CALayer *host) {
    CALayer *backdrop = objc_getAssociatedObject(host, &LGBackdropLayerKey);
    if (backdrop) {
        [backdrop removeFromSuperlayer];
        objc_setAssociatedObject(host, &LGBackdropLayerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL LGUpdateLiveBackdrop(CALayer *host, CALayer *outline, UITraitCollection *traits,
                                 enum LGHostIdentifier surface, CGFloat radius,
                                 CALayerCornerCurve curve, CGFloat level) {
    CGRect bounds = host.bounds;
    BOOL originalHost = LGIsDockOrFolderHost(surface);
    BOOL supported = (LGLiveRendererVersion >= LGRendererSystemHostsVersion &&
                      (originalHost || LGIsLiveSystemHost(surface))) ||
        (LGLiveRendererVersion == LGRendererDockAndFoldersVersion && originalHost);
    if (!supported || outline.superlayer != host || level <= 0.0 || CGRectIsEmpty(bounds) ||
        UIAccessibilityIsReduceTransparencyEnabled()) {
        LGRemoveLiveBackdrop(host);
        return NO;
    }

    Class backdropClass = NSClassFromString(@"CABackdropLayer");
    Class<LGBackdropFilter> filterClass = (Class<LGBackdropFilter>)NSClassFromString(@"CAFilter");
    if (!backdropClass || !class_getClassMethod(filterClass, @selector(filterWithType:))) {
        LGRemoveLiveBackdrop(host);
        return NO;
    }

    CGSize size = bounds.size;
    CGFloat radiusRatio = MIN(0.5, radius / MIN(size.width, size.height));
    NSUInteger radiusBucket = (NSUInteger)lround(radiusRatio * 32.0);
    BOOL dark = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    NSNumber *filterKey = @(surface * 66 + radiusBucket * 2 + dark);
    CALayer *backdrop = objc_getAssociatedObject(host, &LGBackdropLayerKey);
    @try {
        if (!backdrop) {
            static NSUInteger nextGroup;
            backdrop = [backdropClass layer];
            NSString *group = [NSString stringWithFormat:@"LiquidGlass16.%lu", (unsigned long)++nextGroup];
            [backdrop setValue:@NO forKey:@"layerUsesCoreImageFilters"];
            [backdrop setValue:@YES forKey:@"windowServerAware"];
            [backdrop setValue:group forKey:@"groupName"];
            [backdrop setValue:@"io.github.ratnik00.liquidglass16.live" forKey:@"groupNamespace"];
            backdrop.masksToBounds = YES;
        }
        if (![filterKey isEqual:objc_getAssociatedObject(backdrop, &LGBackdropFilterKey)]) {
            NSString *filterName = [NSString stringWithFormat:@"%s.r%lu%@", kLGHostRegistry[surface].filterType,
                (unsigned long)radiusBucket, dark ? @".dark" : @""];
            id filter = [filterClass filterWithType:filterName];
            if (!filter) {
                LGRemoveLiveBackdrop(host);
                return NO;
            }
            backdrop.filters = @[filter];
            objc_setAssociatedObject(backdrop, &LGBackdropFilterKey, filterKey, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (backdrop.superlayer != host || !CGSizeEqualToSize(backdrop.bounds.size, size)) {
            CGFloat scale = MIN(0.75, MAX(0.25, sqrt(8000.0 / (size.width * size.height))));
            [backdrop setValue:@(scale) forKey:@"scale"];
        }
    } @catch (__unused NSException *exception) {
        LGRemoveLiveBackdrop(host);
        return NO;
    }

    backdrop.frame = bounds;
    backdrop.cornerRadius = radius;
    backdrop.cornerCurve = curve;
    backdrop.opacity = level;
    if (backdrop.superlayer != host) {
        [host insertSublayer:backdrop below:outline];
        objc_setAssociatedObject(host, &LGBackdropLayerKey, backdrop, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return YES;
}
