#pragma once
#import <CoreGraphics/CoreGraphics.h>
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdint.h>

static const CGFloat LGMaximumRefractionShift = 9.0;

static CGContextRef LGCreatePixelContext(size_t width, size_t height) {
    if (!width || !height || width > SIZE_MAX / 4 || height > SIZE_MAX / (width * 4)) return NULL;
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!colorSpace) {
        return NULL;
    }

    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, 0, colorSpace,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    return context;
}

static bool LGImageCropIsValid(CGImageRef source, CGRect rect) {
    if (!source || !isfinite(rect.origin.x) || !isfinite(rect.origin.y) ||
        !isfinite(rect.size.width) || !isfinite(rect.size.height) || CGRectIsEmpty(rect)) return false;
    CGRect bounds = CGRectMake(0, 0, CGImageGetWidth(source), CGImageGetHeight(source));
    return CGRectContainsRect(bounds, rect);
}

struct LGRoundedLens {
    CGPoint center;
    CGFloat innerHalfWidth;
    CGFloat innerHalfHeight;
    CGFloat radius;
    CGFloat edgeWidth;
    CGFloat maxShift;
};

static LGRoundedLens LGMakeRoundedLens(CGRect rect, CGFloat cornerRadius, CGFloat level) {
    CGFloat halfWidth = CGRectGetWidth(rect) * 0.5;
    CGFloat halfHeight = CGRectGetHeight(rect) * 0.5;
    CGFloat radius = fmin(fmax(cornerRadius, 0.0), fmin(halfWidth, halfHeight));
    CGFloat edgeWidth = fmin(20.0, 0.48 * fmin(halfWidth, halfHeight));
    return {
        CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect)),
        halfWidth - radius, halfHeight - radius, radius, edgeWidth,
        fmin(LGMaximumRefractionShift, 0.50 * edgeWidth) * level,
    };
}

static CGFloat LGSmoothStep(CGFloat t) {
    return t * t * (3.0 - 2.0 * t);
}

// The convex bevel profile, normalized ray displacement, and Fresnel falloff
// are adapted from dylv and contributors' Liquid (Gl)ass 0.1.0b (GPL-3.0).
// https://github.com/winaviation-tweaks/liquidass/blob/0.1.0b/LiquidAssBackboardd/Tweak.mm
struct LGBevelSample {
    CGFloat displacement;
    CGFloat reflection;
};

static constexpr size_t LGBevelIntervals = 64;
static constexpr CGFloat LGGlassRefractiveIndex = 1.62;

static CGFloat LGConvexBevelHeight(CGFloat depth) {
    CGFloat inverse = 1.0 - depth;
    return pow(1.0 - inverse * inverse * inverse * inverse, 0.25);
}

static CGFloat LGTraceBevelRay(CGFloat depth) {
    CGFloat clamped = fmin(fmax(depth, 0.05), 0.95);
    CGFloat height = LGConvexBevelHeight(clamped);
    CGFloat slope = (LGConvexBevelHeight(clamped + 0.001) - height) / 0.001;
    CGFloat cosine = 1.0 / hypot(1.0, slope);
    CGFloat eta = 1.0 / LGGlassRefractiveIndex;
    CGFloat bend = eta * cosine + sqrt(1.0 - eta * eta * (1.0 - cosine * cosine));
    return bend * slope * cosine * (height + 0.28) / (eta + bend * cosine);
}

static const LGBevelSample *LGBevelProfile() {
    static LGBevelSample profile[LGBevelIntervals + 1];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGFloat peak = LGTraceBevelRay(0.05);
        CGFloat reflectance = (LGGlassRefractiveIndex - 1.0) / (LGGlassRefractiveIndex + 1.0);
        reflectance *= reflectance;
        for (size_t index = 0; index <= LGBevelIntervals; ++index) {
            CGFloat depth = (CGFloat)index / LGBevelIntervals;
            CGFloat clamped = fmin(fmax(depth, 0.02), 0.98);
            CGFloat slope = (LGConvexBevelHeight(clamped + 0.001) - LGConvexBevelHeight(clamped - 0.001)) / 0.002;
            CGFloat cosine = 1.0 / hypot(1.0, slope);
            CGFloat fresnel = reflectance + (1.0 - reflectance) * pow(1.0 - cosine, 5.0);
            CGFloat fade = 1.0 - LGSmoothStep(depth);
            profile[index] = {fmin(LGTraceBevelRay(depth) / peak, 1.0) * fade, fresnel * fade};
        }
    });
    return profile;
}

static CGPoint LGRefractedPoint(CGPoint point, const LGRoundedLens &lens, const LGBevelSample *profile,
                                CGFloat *edgeWeight, CGFloat *reflection) {
    CGFloat x = point.x - lens.center.x;
    CGFloat y = point.y - lens.center.y;
    CGFloat qx = fabs(x) - lens.innerHalfWidth;
    CGFloat qy = fabs(y) - lens.innerHalfHeight;
    CGFloat ox = fmax(qx, 0.0);
    CGFloat oy = fmax(qy, 0.0);
    CGFloat outside = hypot(ox, oy);
    CGFloat distance = outside + fmin(fmax(qx, qy), 0.0) - lens.radius;
    if (distance <= -lens.edgeWidth) {
        *edgeWeight = 0.0;
        *reflection = 0.0;
        return point;
    }

    CGFloat depth = fmax(-distance / lens.edgeWidth, 0.0);
    *edgeWeight = 1.0 - LGSmoothStep(depth);
    CGFloat position = depth * LGBevelIntervals;
    size_t index = position < LGBevelIntervals ? (size_t)position : LGBevelIntervals - 1;
    CGFloat blend = position - index;
    const LGBevelSample first = profile[index];
    const LGBevelSample second = profile[index + 1];
    CGFloat displacement = lens.maxShift * (first.displacement + (second.displacement - first.displacement) * blend);
    *reflection = first.reflection + (second.reflection - first.reflection) * blend;
    CGFloat nx = outside > 0.0 ? ox / outside : (qx > qy ? 1.0 : 0.0);
    CGFloat ny = outside > 0.0 ? oy / outside : (qx > qy ? 0.0 : 1.0);
    return CGPointMake(point.x + copysign(nx, x) * displacement,
                       point.y + copysign(ny, y) * displacement);
}

static void LGSamplePixel(const uint8_t *source, size_t stride, size_t width, size_t height,
                          CGPoint point, uint8_t *destination) {
    CGFloat x = fmin(fmax(point.x - 0.5, 0.0), width - 1);
    CGFloat y = fmin(fmax(point.y - 0.5, 0.0), height - 1);
    size_t x0 = (size_t)x;
    size_t y0 = (size_t)y;
    size_t x1 = x0 + (x0 + 1 < width);
    size_t y1 = y0 + (y0 + 1 < height);
    CGFloat fx = x - x0;
    CGFloat fy = y - y0;

    const uint8_t *top = source + y0 * stride;
    const uint8_t *bottom = source + y1 * stride;
    for (size_t channel = 0; channel < 4; ++channel) {
        CGFloat a = top[x0 * 4 + channel] * (1.0 - fx) + top[x1 * 4 + channel] * fx;
        CGFloat b = bottom[x0 * 4 + channel] * (1.0 - fx) + bottom[x1 * 4 + channel] * fx;
        destination[channel] = (uint8_t)lround(a * (1.0 - fy) + b * fy);
    }
}

static CGImageRef LGCreateRefractedRoundedImage(CGImageRef source, CGRect rect, CGFloat cornerRadius,
                                                CGFloat level, CGFloat centerOpacity = 1.0) {
    if (!LGImageCropIsValid(source, rect) || !isfinite(cornerRadius) ||
        !isfinite(level) || !isfinite(centerOpacity)) return NULL;
    level = fmax(0.0, fmin(1.0, level));
    centerOpacity = fmax(0.0, fmin(1.0, centerOpacity));
    size_t sourceWidth = CGImageGetWidth(source);
    size_t sourceHeight = CGImageGetHeight(source);
    size_t width = (size_t)CGRectGetWidth(rect);
    size_t height = (size_t)CGRectGetHeight(rect);
    CGContextRef input = LGCreatePixelContext(sourceWidth, sourceHeight);
    if (!input) {
        return NULL;
    }
    CGContextRef output = LGCreatePixelContext(width, height);
    if (!output) {
        CGContextRelease(input);
        return NULL;
    }

    CGContextDrawImage(input, CGRectMake(0, 0, sourceWidth, sourceHeight), source);
    const uint8_t *sourcePixels = (const uint8_t *)CGBitmapContextGetData(input);
    uint8_t *pixels = (uint8_t *)CGBitmapContextGetData(output);
    size_t inputStride = CGBitmapContextGetBytesPerRow(input);
    size_t outputStride = CGBitmapContextGetBytesPerRow(output);
    LGRoundedLens lens = LGMakeRoundedLens(rect, cornerRadius, level);
    const LGBevelSample *profile = LGBevelProfile();

    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            CGPoint point = CGPointMake(rect.origin.x + x + 0.5, rect.origin.y + y + 0.5);
            CGFloat edgeWeight;
            CGFloat reflection;
            CGPoint sample = LGRefractedPoint(point, lens, profile, &edgeWeight, &reflection);
            uint8_t *pixel = pixels + y * outputStride + x * 4;
            LGSamplePixel(sourcePixels, inputStride, sourceWidth, sourceHeight, sample, pixel);
            if (edgeWeight > 0.0 && level > 0.0 && pixel[3] == UINT8_MAX) {
                // Separate the red and blue samples only near the bevel, where the ray bends.
                CGFloat spread = 0.09 * level;
                CGPoint delta = CGPointMake((sample.x - point.x) * spread, (sample.y - point.y) * spread);
                if (fabs(delta.x) + fabs(delta.y) >= 0.035) {
                    uint8_t channelSample[4];
                    LGSamplePixel(sourcePixels, inputStride, sourceWidth, sourceHeight,
                                  CGPointMake(sample.x + delta.x, sample.y + delta.y), channelSample);
                    if (channelSample[3] == UINT8_MAX) {
                        pixel[0] = channelSample[0];
                    }
                    LGSamplePixel(sourcePixels, inputStride, sourceWidth, sourceHeight,
                                  CGPointMake(sample.x - delta.x, sample.y - delta.y), channelSample);
                    if (channelSample[3] == UINT8_MAX) {
                        pixel[2] = channelSample[2];
                    }
                }
                CGFloat glare = 0.34 * level * reflection;
                for (size_t channel = 0; channel < 3; ++channel) {
                    pixel[channel] = (uint8_t)lround(pixel[channel] + (UINT8_MAX - pixel[channel]) * glare);
                }
            }
            if (centerOpacity < 1.0) {
                // Fade the wallpaper into the native blur toward the center.
                CGFloat opacity = centerOpacity + (1.0 - centerOpacity) * edgeWeight;
                for (size_t channel = 0; channel < 4; ++channel) {
                    pixel[channel] = (uint8_t)lround(pixel[channel] * opacity);
                }
            }
        }
    }

    CGImageRef image = CGBitmapContextCreateImage(output);
    CGContextRelease(output);
    CGContextRelease(input);
    return image;
}
