#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

static const char LGGlassPreferencesChanged[] = "io.github.ratnik00.liquidglass16/preferences.changed";
static const double LGDefaultGlassTintPercent = 35.0;

static inline CFStringRef LGGlassPreferencesDomain(void) {
    return CFSTR("io.github.ratnik00.liquidglass16");
}

static inline CFStringRef LGClockGlassEnabledKey(void) {
    return CFSTR("ClockGlassEnabled");
}

static inline CFStringRef LGLibraryCategoriesKey(void) {
    return CFSTR("LibraryCategoriesGlassEnabled");
}

static inline CFStringRef LGLibrarySearchKey(void) {
    return CFSTR("LibrarySearchGlassEnabled");
}

static inline CFStringRef LGQuickActionsGlassKey(void) {
    return CFSTR("QuickActionsGlassEnabled");
}

static inline CFStringRef LGAlertsGlassKey(void) {
    return CFSTR("AlertsGlassEnabled");
}

static inline Boolean LGReadGlassEnabled(CFStringRef key) {
    Boolean exists = 0;
    Boolean enabled = CFPreferencesGetAppBooleanValue(key, LGGlassPreferencesDomain(), &exists);
    return exists ? enabled : 1;
}

static inline double LGGlassPreferenceDefault(CFStringRef key) {
    return CFEqual(key, CFSTR("GlassTint")) ? LGDefaultGlassTintPercent : 100.0;
}

static inline double LGNormalizeGlassPreference(CFStringRef key, double percent) {
    return isfinite(percent) ? fmax(0.0, fmin(percent, 100.0)) / 100.0 : LGGlassPreferenceDefault(key) / 100.0;
}

static inline double LGReadGlassPreference(CFStringRef key) {
    CFPropertyListRef preference = CFPreferencesCopyAppValue(key, LGGlassPreferencesDomain());
    double percent = LGGlassPreferenceDefault(key);
    if (preference) {
        if (CFGetTypeID(preference) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)preference, kCFNumberDoubleType, &percent);
        }
        CFRelease(preference);
    }
    return LGNormalizeGlassPreference(key, percent);
}
