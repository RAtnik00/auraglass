#import <CoreFoundation/CoreFoundation.h>
#include <notify.h>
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

static inline void LGPublishGlassLevel(int token, double level) {
    // Zero is reserved by Darwin Notify for a state that has never been published.
    notify_set_state(token, 1 + (uint64_t)lround(level * 100.0));
}

static inline double LGReadSharedGlassLevel(int token) {
    uint64_t state = 0;
    if (notify_get_state(token, &state) == NOTIFY_STATUS_OK && state >= 1 && state <= 101) {
        return (state - 1) / 100.0;
    }
    return LGReadGlassLevel();
}
