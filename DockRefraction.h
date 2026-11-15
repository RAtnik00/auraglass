#import <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdint.h>

static const CGFloat LGMaximumRefractionShift = 9.0;

static CGContextRef LGCreatePixelContext(size_t width, size_t height) {
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!colorSpace) {
        return NULL;
    }

    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, 0, colorSpace,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    return context;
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

static CGPoint LGRefractedPoint(CGPoint point, const LGRoundedLens &lens, CGFloat *edgeWeight) {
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
        return point;
    }

    CGFloat depth = fmax(-distance / lens.edgeWidth, 0.0);
    *edgeWeight = 1.0 - LGSmoothStep(depth);
    // The strongest bend is inside the bevel, where bright background contours remain visible.
    CGFloat surfaceSlope = 0.64 + 0.36 * LGSmoothStep(fmin(depth / 0.28, 1.0));
    CGFloat displacement = lens.maxShift * surfaceSlope * *edgeWeight;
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

    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            CGPoint point = CGPointMake(rect.origin.x + x + 0.5, rect.origin.y + y + 0.5);
            CGFloat edgeWeight;
            CGPoint sample = LGRefractedPoint(point, lens, &edgeWeight);
            uint8_t *pixel = pixels + y * outputStride + x * 4;
            LGSamplePixel(sourcePixels, inputStride, sourceWidth, sourceHeight, sample, pixel);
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
