#pragma once

#import <UIKit/UIKit.h>

static const CGFloat LGDarkGlassShadeOpacity = 0.24;

@interface LGGlassView : UIView
@property (nonatomic) BOOL suppressWallpaperRevealAnimation;
@property (nonatomic) BOOL keepsLightGlass;
@property (nonatomic) BOOL suppressAdaptiveTintAnimation;
@property (nonatomic, readonly, getter=isUsingBackdropFilters) BOOL usingBackdropFilters;
// A live backdrop can be inserted immediately below this layer.
@property (nonatomic, readonly, nonnull) CALayer *opticalOverlayAnchor;
- (void)setLiveRefractionActive:(BOOL)active;
@property (nonatomic) CGFloat wallpaperCoreFeatherWidth;
- (void)setWallpaperCoreImage:(nullable UIImage *)image;
- (void)setWallpaperCoreImage:(nonnull UIImage *)image contentsRect:(CGRect)rect;
- (void)updateRimWidth:(CGFloat)width;
- (void)updateRimIntensity:(CGFloat)intensity;
- (void)refreshAppearanceTint;
- (void)updateCornerRadius:(CGFloat)radius;
- (void)beginPressAtPoint:(CGPoint)point;
- (void)movePressToPoint:(CGPoint)point;
- (void)endPress;
- (void)updateRimLightingOffset:(CGPoint)offset;
- (void)updateBackdropLuma:(CGFloat)luma tintStrength:(CGFloat)strength;
@end
