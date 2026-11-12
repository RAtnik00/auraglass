#import <CoreGraphics/CoreGraphics.h>
#include <math.h>
#include <stdint.h>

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

static CGPoint LGRefractedPoint(CGPoint point, CGRect dock, CGFloat cornerRadius, CGFloat level) {
    const CGFloat edgeWidth = 11.0;
    CGFloat strength = 5.0 * level;
    CGFloat halfWidth = CGRectGetWidth(dock) / 2.0;
    CGFloat halfHeight = CGRectGetHeight(dock) / 2.0;
    CGFloat radius = fmin(fmax(cornerRadius, 0.0), fmin(halfWidth, halfHeight));
    CGFloat x = point.x - CGRectGetMidX(dock);
    CGFloat y = point.y - CGRectGetMidY(dock);
    CGFloat qx = fabs(x) - (halfWidth - radius);
    CGFloat qy = fabs(y) - (halfHeight - radius);
    CGFloat ox = fmax(qx, 0.0);
    CGFloat oy = fmax(qy, 0.0);
    CGFloat outside = hypot(ox, oy);
    CGFloat distance = outside + fmin(fmax(qx, qy), 0.0) - radius;
    if (distance <= -edgeWidth) {
        return point;
    }

    CGFloat t = fmax(-distance / edgeWidth, 0.0);
    CGFloat displacement = strength * (1.0 - t * t * (3.0 - 2.0 * t));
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

static CGImageRef LGCreateRefractedDockImage(CGImageRef source, CGRect dock, CGFloat cornerRadius, CGFloat level) {
    size_t sourceWidth = CGImageGetWidth(source);
    size_t sourceHeight = CGImageGetHeight(source);
    size_t width = (size_t)CGRectGetWidth(dock);
    size_t height = (size_t)CGRectGetHeight(dock);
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

    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            CGPoint point = CGPointMake(dock.origin.x + x + 0.5, dock.origin.y + y + 0.5);
            CGPoint sample = LGRefractedPoint(point, dock, cornerRadius, level);
            LGSamplePixel(sourcePixels, inputStride, sourceWidth, sourceHeight, sample,
                          pixels + y * outputStride + x * 4);
        }
    }

    CGImageRef image = CGBitmapContextCreateImage(output);
    CGContextRelease(output);
    CGContextRelease(input);
    return image;
}
