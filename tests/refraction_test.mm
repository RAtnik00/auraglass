#import "../ClockRefraction.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    assert(!LGCreatePixelContext(0, 8));
    assert(!LGCreatePixelContext(SIZE_MAX, 8));
    assert(!LGCreatePixelContext(8, SIZE_MAX));
    CGContextRef context = LGCreatePixelContext(8, 8);
    assert(context);
    CGContextSetRGBFillColor(context, .2, .4, .6, 1);
    CGContextFillRect(context, CGRectMake(0, 0, 8, 8));
    CGImageRef source = CGBitmapContextCreateImage(context);
    assert(source);
    CGRect crop = CGRectMake(0, 0, 8, 8);
    assert(!LGCreateRefractedRoundedImage(NULL, crop, 2, 1));
    assert(!LGCreateRefractedRoundedImage(source, CGRectMake(0, 0, -1, 8), 2, 1));
    assert(!LGCreateRefractedRoundedImage(source, CGRectMake(NAN, 0, 8, 8), 2, 1));
    assert(!LGCreateRefractedRoundedImage(source, CGRectMake(0, 0, INFINITY, 8), 2, 1));
    assert(!LGCreateRefractedRoundedImage(source, CGRectMake(7, 7, 8, 8), 2, 1));
    assert(!LGCreateRefractedRoundedImage(source, crop, 2, NAN));
    assert(!LGCreateRefractedClockImage(source, crop, NULL, 3, 1));
    assert(!LGCreateRefractedClockImage(source, crop, source, NAN, 1));
    assert(!LGCreateRefractedClockImage(source, crop, source, 0, 1));
    const double levels[] = {0.0, .5, 1.0};
    for (double level : levels) {
        CGImageRef rounded = LGCreateRefractedRoundedImage(source, crop, 2, level);
        CGImageRef clock = LGCreateRefractedClockImage(source, crop, source, 3, level);
        assert(rounded && clock);
        assert(CGImageGetWidth(rounded) == 8 && CGImageGetHeight(rounded) == 8);
        assert(CGImageGetWidth(clock) == 8 && CGImageGetHeight(clock) == 8);
        CGImageRelease(rounded);
        CGImageRelease(clock);
    }
    CGImageRelease(source);
    CGContextRelease(context);
    puts("refraction: passed");
}
