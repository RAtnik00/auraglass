#pragma once
#import "DockRefraction.h"
#include <stdlib.h>
#include <algorithm>

static unsigned LGClockDistanceAt(const uint8_t *distances, size_t width, size_t height,
                                  ptrdiff_t x, ptrdiff_t y) {
    if (x < 0 || y < 0 || (size_t)x >= width || (size_t)y >= height) {
        return 0;
    }
    return distances[(size_t)y * width + (size_t)x];
}

static void LGClockGlyphDistances(uint8_t *distances, const uint8_t *coverage,
                                  size_t stride, size_t width, size_t height, unsigned limit) {
    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            distances[y * width + x] = coverage[y * stride + x] >= 128 ? (uint8_t)limit : 0;
        }
    }

    const bool directions[] = {false, true};
    for (bool backwards : directions) {
        ptrdiff_t step = backwards ? -1 : 1;
        for (size_t row = 0; row < height; ++row) {
            ptrdiff_t y = (ptrdiff_t)(backwards ? height - row - 1 : row);
            for (size_t column = 0; column < width; ++column) {
                ptrdiff_t x = (ptrdiff_t)(backwards ? width - column - 1 : column);
                uint8_t *distance = &distances[(size_t)y * width + (size_t)x];
                if (!*distance) {
                    continue;
                }

                unsigned alongRow = LGClockDistanceAt(distances, width, height, x - step, y) + 3;
                unsigned alongColumn = LGClockDistanceAt(distances, width, height, x, y - step) + 3;
                unsigned diagonalA = LGClockDistanceAt(distances, width, height, x - step, y - step) + 4;
                unsigned diagonalB = LGClockDistanceAt(distances, width, height, x + step, y - step) + 4;
                unsigned nearest = std::min(std::min(alongRow, alongColumn), std::min(diagonalA, diagonalB));
                *distance = (uint8_t)std::min<unsigned>(*distance, nearest);
            }
        }
    }
}

static CGImageRef LGCreateRefractedClockImage(CGImageRef source, CGRect crop,
                                            CGImageRef glyphs, CGFloat displayScale, CGFloat level) {
    if (!glyphs || !LGImageCropIsValid(source, crop) || !isfinite(displayScale) ||
        displayScale <= 0.0 || !isfinite(level)) return NULL;
    level = fmax(0.0, fmin(1.0, level));
    size_t width = CGImageGetWidth(glyphs);
    size_t height = CGImageGetHeight(glyphs);
    size_t sourceWidth = CGImageGetWidth(source);
    size_t sourceHeight = CGImageGetHeight(source);
    if (!width || !height || height > SIZE_MAX / width || displayScale <= 0.0) {
        return NULL;
    }

    CGContextRef mask = CGBitmapContextCreate(NULL, width, height, 8, 0, NULL, kCGImageAlphaOnly);
    CGContextRef input = LGCreatePixelContext(sourceWidth, sourceHeight);
    CGContextRef output = LGCreatePixelContext(width, height);
    uint8_t *distances = (uint8_t *)calloc(width * height, sizeof(uint8_t));
    if (!mask || !input || !output || !distances) {
        CGContextRelease(mask);
        CGContextRelease(input);
        CGContextRelease(output);
        free(distances);
        return NULL;
    }

    CGContextDrawImage(mask, CGRectMake(0, 0, width, height), glyphs);
    CGContextDrawImage(input, CGRectMake(0, 0, sourceWidth, sourceHeight), source);
    const uint8_t *coverage = (const uint8_t *)CGBitmapContextGetData(mask);
    const uint8_t *sourcePixels = (const uint8_t *)CGBitmapContextGetData(input);
    uint8_t *pixels = (uint8_t *)CGBitmapContextGetData(output);
    size_t maskStride = CGBitmapContextGetBytesPerRow(mask);
    size_t sourceStride = CGBitmapContextGetBytesPerRow(input);
    size_t outputStride = CGBitmapContextGetBytesPerRow(output);

    CGFloat edgeWidth = 3.5 * displayScale;
    CGFloat strength = 3.0 * displayScale * level;
    unsigned limit = (unsigned)std::min(255.0, ceil(3.0 * edgeWidth) + 3.0);
    LGClockGlyphDistances(distances, coverage, maskStride, width, height, limit);

    CGFloat scaleX = CGRectGetWidth(crop) / width;
    CGFloat scaleY = CGRectGetHeight(crop) / height;
    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            if (!coverage[y * maskStride + x]) {
                continue;
            }

            CGFloat t = fmin(distances[y * width + x] / (3.0 * edgeWidth), 1.0);
            CGFloat nx = (CGFloat)LGClockDistanceAt(distances, width, height, (ptrdiff_t)x - 1, y) -
                         LGClockDistanceAt(distances, width, height, (ptrdiff_t)x + 1, y);
            CGFloat ny = (CGFloat)LGClockDistanceAt(distances, width, height, x, (ptrdiff_t)y - 1) -
                         LGClockDistanceAt(distances, width, height, x, (ptrdiff_t)y + 1);
            CGFloat length = hypot(nx, ny);
            CGFloat shift = length > 0.0 ? strength * (1.0 - t * t * (3.0 - 2.0 * t)) / length : 0.0;
            CGPoint sample = CGPointMake(crop.origin.x + (x + 0.5 + nx * shift) * scaleX,
                                         crop.origin.y + (y + 0.5 + ny * shift) * scaleY);
            LGSamplePixel(sourcePixels, sourceStride, sourceWidth, sourceHeight, sample,
                          pixels + y * outputStride + x * 4);
        }
    }

    CGImageRef image = CGBitmapContextCreateImage(output);
    CGContextRelease(output);
    CGContextRelease(input);
    CGContextRelease(mask);
    free(distances);
    return image;
}
