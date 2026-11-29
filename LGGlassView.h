#pragma once

#import <UIKit/UIKit.h>

@interface LGGlassView : UIView
@property (nonatomic, readonly, getter=isUsingBackdropFilters) BOOL usingBackdropFilters;
// A live backdrop can be inserted immediately below this layer.
@property (nonatomic, readonly) CALayer *opticalOverlayAnchor;
- (void)setLiveRefractionActive:(BOOL)active;
- (void)updateRimWidth:(CGFloat)width;
- (void)updateRimIntensity:(CGFloat)intensity;
- (void)updateCornerRadius:(CGFloat)radius;
- (void)beginPressAtPoint:(CGPoint)point;
- (void)movePressToPoint:(CGPoint)point;
- (void)endPress;
- (void)updateRimLightingOffset:(CGPoint)offset;
- (void)updateBackdropLuma:(CGFloat)luma tintStrength:(CGFloat)strength;
@end
