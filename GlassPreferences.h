#pragma once
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

static const char LGGlassPreferencesChanged[] = "io.github.ratnik00.auraglass/preferences.changed";
static const double LGDefaultGlassTintPercent = 35.0;

static inline CFStringRef LGGlassPreferencesDomain(void) {
    return CFSTR("io.github.ratnik00.auraglass");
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
    return key && CFEqual(key, CFSTR("GlassTint")) ? LGDefaultGlassTintPercent : 100.0;
}

static inline double LGNormalizeGlassPreference(CFStringRef key, double percent) {
    return isfinite(percent) ? fmax(0.0, fmin(percent, 100.0)) / 100.0 : LGGlassPreferenceDefault(key) / 100.0;
}

static inline double LGReadGlassPreference(CFStringRef key) {
    if (!key) return 1.0;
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
    LGMaterialSectionAlerts,
    LGMaterialSectionCount
} LGMaterialSection;

typedef struct {
    Boolean custom;
    double level;
    double tint;
    Boolean darken;
} LGSectionMaterialSettings;

static inline CFStringRef LGSectionPreferenceKey(LGMaterialSection section, CFStringRef key) {
    if (!key || section < LGMaterialSectionGlobal || section >= LGMaterialSectionCount) return NULL;
    if (CFEqual(key, CFSTR("DarkenGlass"))) {
        static CFStringRef const keys[] = {CFSTR("DarkenGlass"), CFSTR("DockDarkenGlass"),
            CFSTR("FoldersDarkenGlass"), CFSTR("NotificationsDarkenGlass"),
            CFSTR("ControlCenterDarkenGlass"), CFSTR("SearchDarkenGlass"), CFSTR("AlertsDarkenGlass")};
        return keys[section];
    }
    Boolean slider = CFEqual(key, CFSTR("GlassLevel")) || CFEqual(key, CFSTR("GlassTint"));
    if (section == LGMaterialSectionGlobal) return slider ? key : NULL;
    if (!slider && !CFEqual(key, CFSTR("UseCustom"))) return NULL;
    static CFStringRef const enabled[] = {CFSTR(""), CFSTR("DockUseCustom"), CFSTR("FoldersUseCustom"), CFSTR("NotificationsUseCustom"), CFSTR("ControlCenterUseCustom"), CFSTR("SearchUseCustom"), CFSTR("AlertsUseCustom")};
    static CFStringRef const levels[] = {CFSTR("GlassLevel"), CFSTR("DockGlassLevel"), CFSTR("FoldersGlassLevel"), CFSTR("NotificationsGlassLevel"), CFSTR("ControlCenterGlassLevel"), CFSTR("SearchGlassLevel"), CFSTR("AlertsGlassLevel")};
    static CFStringRef const tints[] = {CFSTR("GlassTint"), CFSTR("DockGlassTint"), CFSTR("FoldersGlassTint"), CFSTR("NotificationsGlassTint"), CFSTR("ControlCenterGlassTint"), CFSTR("SearchGlassTint"), CFSTR("AlertsGlassTint")};
    if (CFEqual(key, CFSTR("UseCustom"))) return enabled[section];
    return CFEqual(key, CFSTR("GlassTint")) ? tints[section] : levels[section];
}

static inline Boolean LGSectionUsesCustomMaterial(LGMaterialSection section) {
    if (section <= LGMaterialSectionGlobal || section >= LGMaterialSectionCount) return false;
    return CFPreferencesGetAppBooleanValue(LGSectionPreferenceKey(section, CFSTR("UseCustom")), LGGlassPreferencesDomain(), NULL);
}

static inline double LGReadSectionSlider(LGMaterialSection section, CFStringRef key) {
    double percent = LGReadGlassPreference(key) * 100.0;
    CFStringRef storedKey = LGSectionPreferenceKey(section, key);
    if (storedKey && section != LGMaterialSectionGlobal) {
        CFPropertyListRef value = CFPreferencesCopyAppValue(storedKey, LGGlassPreferencesDomain());
        if (value) {
            double candidate = percent;
            if (CFGetTypeID(value) == CFNumberGetTypeID() &&
                CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &candidate) && isfinite(candidate)) percent = candidate;
            CFRelease(value);
        }
    }
    return LGNormalizeGlassPreference(key, percent);
}

static inline LGSectionMaterialSettings LGReadSectionMaterial(LGMaterialSection section) {
    Boolean custom = LGSectionUsesCustomMaterial(section);
    LGMaterialSection source = custom ? section : LGMaterialSectionGlobal;
    Boolean darken = LGReadGlassEnabled(CFSTR("DarkenGlass")) &&
        (section == LGMaterialSectionGlobal || LGReadGlassEnabled(LGSectionPreferenceKey(section, CFSTR("DarkenGlass"))));
    LGSectionMaterialSettings settings = {custom, LGReadSectionSlider(source, CFSTR("GlassLevel")), LGReadSectionSlider(source, CFSTR("GlassTint")), darken};
    return settings;
}
