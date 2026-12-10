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

// A section inherits both global values unless its own settings are enabled.
typedef enum {
    LGMaterialSectionGlobal = 0,
    LGMaterialSectionDock,
    LGMaterialSectionFolders,
    LGMaterialSectionNotifications,
    LGMaterialSectionControlCenter,
    LGMaterialSectionSearch,
    LGMaterialSectionCount
} LGMaterialSection;

typedef struct {
    Boolean custom;
    double level;
    double tint;
} LGSectionMaterialSettings;

static inline CFStringRef LGSectionPreferenceKey(LGMaterialSection section, CFStringRef key) {
    if (section <= LGMaterialSectionGlobal || section >= LGMaterialSectionCount) return key;
    static CFStringRef const enabled[] = {CFSTR(""), CFSTR("DockUseCustom"), CFSTR("FoldersUseCustom"), CFSTR("NotificationsUseCustom"), CFSTR("ControlCenterUseCustom"), CFSTR("SearchUseCustom")};
    static CFStringRef const levels[] = {CFSTR("GlassLevel"), CFSTR("DockGlassLevel"), CFSTR("FoldersGlassLevel"), CFSTR("NotificationsGlassLevel"), CFSTR("ControlCenterGlassLevel"), CFSTR("SearchGlassLevel")};
    static CFStringRef const tints[] = {CFSTR("GlassTint"), CFSTR("DockGlassTint"), CFSTR("FoldersGlassTint"), CFSTR("NotificationsGlassTint"), CFSTR("ControlCenterGlassTint"), CFSTR("SearchGlassTint")};
    if (CFEqual(key, CFSTR("UseCustom"))) return enabled[section];
    return CFEqual(key, CFSTR("GlassTint")) ? tints[section] : levels[section];
}

static inline Boolean LGSectionUsesCustomMaterial(LGMaterialSection section) {
    if (section == LGMaterialSectionGlobal) return false;
    return CFPreferencesGetAppBooleanValue(LGSectionPreferenceKey(section, CFSTR("UseCustom")), LGGlassPreferencesDomain(), NULL);
}

static inline double LGReadSectionSlider(LGMaterialSection section, CFStringRef key) {
    double percent = LGReadGlassPreference(key) * 100.0;
    if (section != LGMaterialSectionGlobal) {
        CFPropertyListRef value = CFPreferencesCopyAppValue(LGSectionPreferenceKey(section, key), LGGlassPreferencesDomain());
        if (value) {
            if (CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &percent);
            CFRelease(value);
        }
    }
    return LGNormalizeGlassPreference(key, percent);
}

static inline LGSectionMaterialSettings LGReadSectionMaterial(LGMaterialSection section) {
    Boolean custom = LGSectionUsesCustomMaterial(section);
    LGMaterialSection source = custom ? section : LGMaterialSectionGlobal;
    LGSectionMaterialSettings settings = {custom, LGReadSectionSlider(source, CFSTR("GlassLevel")), LGReadSectionSlider(source, CFSTR("GlassTint"))};
    return settings;
}
