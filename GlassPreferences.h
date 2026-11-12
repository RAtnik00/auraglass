#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

static const char LGGlassPreferencesChanged[] = "io.github.ratnik00.liquidglass16/preferences.changed";

static inline double LGNormalizeGlassLevel(double percent) {
    return isfinite(percent) ? fmax(0.0, fmin(percent, 100.0)) / 100.0 : 1.0;
}

static inline double LGReadGlassLevel(void) {
    CFStringRef domain = CFSTR("io.github.ratnik00.liquidglass16");
    CFPreferencesAppSynchronize(domain);
    CFPropertyListRef preference = CFPreferencesCopyAppValue(CFSTR("GlassLevel"), domain);
    double percent = 100.0;
    if (preference) {
        if (CFGetTypeID(preference) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)preference, kCFNumberDoubleType, &percent);
        }
        CFRelease(preference);
    }
    return LGNormalizeGlassLevel(percent);
}
