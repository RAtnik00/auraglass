#pragma once

#import <UIKit/UIKit.h>

@interface LGGlassView : UIView
@property (nonatomic, readonly, getter=isUsingBackdropFilters) BOOL usingBackdropFilters;
- (void)updateCornerRadius:(CGFloat)radius;
- (void)beginPressAtPoint:(CGPoint)point;
- (void)movePressToPoint:(CGPoint)point;
- (void)endPress;
- (void)updateBackdropLuma:(CGFloat)luma tintStrength:(CGFloat)strength;
@end
