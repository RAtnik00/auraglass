// SPDX-License-Identifier: GPL-3.0-only
// Liquid (Gl)ass 0.1.0b by dylv and contributors.
// https://github.com/winaviation-tweaks/liquidass/blob/0.1.0b/Shared/LGHostRegistry.h
// Adapted for LiquidGlass16 on 2026-11-16.

#pragma once

#include <stddef.h>
#include <string.h>

typedef struct {
    const char *identifier;
    const char *filterType;
    const char *preferencePrefix;
    float cornerRadiusRatio;
    float bezelRatio;
    float glassThickness;
    float refractionScale;
    float refractiveIndex;
    float blur;
    float specularOpacity;
    float dispersionStrength;
    const char *lightTintHex;
    const char *darkTintHex;
} LGHostDefinition;

static const float LGFolderRefractionScale = 2.35f;
static const float LGDockLensBezelRatio = 0.16f;
static const float LGDockLensRefractionScale = 2.7f;
static const float LGDockLensDiffusionRadius = 1.4f;

//   name             filter                           pref             radii           bezel                          thick  refr  index  blur  spec   disp  light        dark
// OpenFolder uses the 36 pt bezel from Liquid (Gl)ass by dylv, normalized to the 288 pt panel.
#define LG_HOST_REGISTRY(X) \
    X(Default,        "io.github.ratnik00.liquidglass16.live.refraction",   "Default",       28.0f / 220.0f, (28.0f / 220.0f) * 1.8f,       18.0f, 2.6f, 1.85f, 1.0f, 1.0f,  0.0f, "#FFFFFF1A", "#00000000") \
    X(FolderIcon,     "io.github.ratnik00.liquidglass16.live.folder",       "FolderIcon",    28.0f / 220.0f, 36.0f / 288.0f,                28.0f, LGFolderRefractionScale, 1.80f, 0.0f, 1.0f,  0.0f, "#FFFFFF08", "#00000000") \
    X(OpenFolder,     "io.github.ratnik00.liquidglass16.live.openfolder",   "OpenFolder",    28.0f / 220.0f, 36.0f / 288.0f,                28.0f, LGFolderRefractionScale, 1.80f, 0.0f, 1.0f,  0.0f, "#FFFFFF08", "#00000000") \
    X(Dock,           "io.github.ratnik00.liquidglass16.live.dock",         "Dock",          0.35f,          LGDockLensBezelRatio,         20.0f, LGDockLensRefractionScale, 1.60f, LGDockLensDiffusionRadius, 0.80f,  0.0f, "#FFFFFF0D", "#00000000") \
    X(Banner,         "io.github.ratnik00.liquidglass16.live.banner",       "Banner",        28.0f / 220.0f, 0.25f,                         22.0f, 1.6f, 1.60f, 3.0f, 1.0f,  0.0f, "#FFFFFF99", "#00000080") \
    X(Notification,   "io.github.ratnik00.liquidglass16.live.notification", "Notification",  28.0f / 220.0f, 0.25f,                         22.0f, 1.6f, 1.60f, 3.0f, 1.0f,  0.0f, "#FFFFFF00", "#00000000") \
    X(ControlCenter,  "io.github.ratnik00.liquidglass16.live.cc",           "ControlCenter", 28.0f / 220.0f, 0.17f,                         20.0f, 2.2f, 1.60f, 2.3f, 1.0f,  0.0f, "#FFFFFF00", "#00000000") \
    X(AppLibrary,     "io.github.ratnik00.liquidglass16.live.applibpod",    "AppLibrary",    28.0f / 220.0f, 36.0f / 288.0f,                20.0f, LGFolderRefractionScale, 1.80f, 0.0f, 1.0f,  0.0f, "#FFFFFF08", "#00000000") \
    X(AppLibSearch,   "io.github.ratnik00.liquidglass16.live.applibsearch", "AppLibSearch",  0.50f,          (28.0f / 220.0f) * 1.8f,       18.0f, 1.8f, 1.60f, 0.0f, 1.0f,  0.0f, "#FFFFFF1A", "#00000000") \
    X(Spotlight,      "io.github.ratnik00.liquidglass16.live.spotlight",    "Spotlight",     0.50f,          (28.0f / 220.0f) * 1.8f,       18.0f, 1.8f, 1.60f, 0.0f, 1.0f,  0.0f, "#FFFFFFCC", "#0000004d") \
    X(SearchPill,     "io.github.ratnik00.liquidglass16.live.searchpill",   "SearchPill",    0.50f,          (28.0f / 220.0f) * 1.08f,      18.0f, 1.6f, 1.70f, 1.0f, 1.0f,  0.0f, "#FFFFFF1A", "#00000000") \
    X(Widgets,        "io.github.ratnik00.liquidglass16.live.widget",       "Widgets",       28.0f / 220.0f, (28.0f / 220.0f) * 1.8f,       20.0f, 2.2f, 1.60f, 1.0f, 1.0f,  0.0f, "#FFFFFF0D", "#0000004D") \
    X(ContextMenu,    "io.github.ratnik00.liquidglass16.live.contextmenu",  "ContextMenu",   28.0f / 220.0f, (28.0f / 220.0f) * 1.8f,       20.0f, 1.5f, 1.50f, 8.0f, 1.0f,  0.0f, "#FFFFFF99", "#0000004c") \
    X(Alerts,         "io.github.ratnik00.liquidglass16.live.alerts",       "Alerts",        28.0f / 220.0f, (28.0f / 220.0f) * 1.8f,       20.0f, 1.5f, 1.50f, 3.0f, 1.0f,  0.0f, "#FFFFFF99", "#0000004c") \
    X(QuickActions,   "io.github.ratnik00.liquidglass16.live.quickaction",  "QuickActions",  0.50f,          (28.0f / 220.0f) * 1.8f,       16.0f, 1.6f, 1.40f, 1.0f, 1.0f,  0.0f, "#FFFFFF1A", "#00000000") \
    X(Passcode,       "io.github.ratnik00.liquidglass16.live.passcode",     "Passcode",      0.50f,          (28.0f / 220.0f) * 2.52f,      16.0f, 1.4f, 1.60f, 1.0f, 1.0f,  0.0f, "#FFFFFF1A", "#0000001F") \
    X(Clock,          "io.github.ratnik00.liquidglass16.live.clock",        "Clock",         0.00f,          (28.0f / 220.0f) * 1.8f,       20.0f, 1.5f, 1.50f, 2.0f, 1.0f,  0.0f, "#FFFFFF4C", "#FFFFFF4C") \
    X(PrefsSlider,    "io.github.ratnik00.liquidglass16.live.prefsslider",  "PrefsSlider",   0.50f,          (28.0f / 220.0f) * 2.16f,      18.0f, 2.5f, 1.60f, 1.0f, 1.0f,  0.0f, "#FFFFFF1A", "#00000000") \
    X(PrefsSwitch,    "io.github.ratnik00.liquidglass16.live.prefsswitch",  "PrefsSwitch",   0.50f,          (28.0f / 220.0f) * 1.62f,      18.0f, 2.5f, 1.60f, 1.0f, 1.0f,  0.0f, "#FFFFFF1A", "#00000000") \
    X(PrefsButton,    "io.github.ratnik00.liquidglass16.live.prefsbutton",  "PrefsButton",   0.50f,          (28.0f / 220.0f) * 2.52f,      18.0f, 2.0f, 1.60f, 3.0f, 1.0f,  0.0f, "#FFFFFF1A", "#00000000") \
    X(PrefsSegment,   "io.github.ratnik00.liquidglass16.live.prefssegment", "PrefsSegment",  0.50f,          (28.0f / 220.0f) * 2.52f,      22.0f, 2.5f, 1.60f, 0.0f, 1.0f,  0.0f, "#FFFFFF1A", "#00000000") \
    X(CoverSheet,     "io.github.ratnik00.liquidglass16.live.coversheet",   "CoverSheet",    0.00f,          (28.0f / 220.0f) * 0.72f,      32.0f, 1.5f, 1.50f, 0.0f, 0.00f,  5.0f, "#FFFFFF1A", "#00000000") \
    X(TabBar,         "io.github.ratnik00.liquidglass16.live.tabbar",       "TabBar",        0.50f,          0.50f,                         18.0f, 2.2f, 1.75f, 3.0f, 1.0f,  0.0f, "#FFFFFF1A", "#FFFFFF14") \
    X(TabBarSelection,"io.github.ratnik00.liquidglass16.live.tabbarselect", "TabBarSelection",0.50f,         0.50f,                         18.0f, 2.2f, 1.75f, 0.0f, 1.0f,  0.0f, "#FFFFFF1A", "#FFFFFF14") \
    X(Keyboard,       "io.github.ratnik00.liquidglass16.live.keyboard",     "Keyboard",      0.00f,          (28.0f / 220.0f) * 1.8f,       20.0f, 1.9f, 1.60f, 8.0f, 0.00f,  0.0f, "#FFFFFFCC", "#0000004d") \
    X(AppIcons,       "io.github.ratnik00.liquidglass16.live.appicons",     "AppIcons",      28.0f / 220.0f, (28.0f / 220.0f) * 1.8f,       18.0f, 2.6f, 1.85f, 1.0f, 1.0f,  0.0f, "#FFFFFF1A", "#00000000") \
    X(AppLibraryEdgeTest, "io.github.ratnik00.liquidglass16.live.applibedge", "AppLibraryEdgeTest", 28.0f / 220.0f, 36.0f / 288.0f, 28.0f, LGFolderRefractionScale, 1.80f, 0.0f, 1.0f, 0.0f, "#FFFFFF08", "#00000000")

enum LGHostIdentifier {
#define LG_HOST_ENUM(identifier, ...) LGHostIdentifier##identifier,
    LG_HOST_REGISTRY(LG_HOST_ENUM)
#undef LG_HOST_ENUM
    LGHostIdentifierCount
};

static inline bool LGIsDockOrFolderHost(enum LGHostIdentifier host) {
    return host == LGHostIdentifierDock || host == LGHostIdentifierOpenFolder ||
        host == LGHostIdentifierFolderIcon;
}

static inline bool LGIsLiveSystemHost(enum LGHostIdentifier host) {
    switch (host) {
        case LGHostIdentifierBanner:
        case LGHostIdentifierNotification:
        case LGHostIdentifierControlCenter:
        case LGHostIdentifierAppLibrary:
        case LGHostIdentifierAppLibraryEdgeTest:
        case LGHostIdentifierAppLibSearch:
        case LGHostIdentifierWidgets:
        case LGHostIdentifierContextMenu:
        case LGHostIdentifierAlerts:
        case LGHostIdentifierQuickActions:
        case LGHostIdentifierPasscode:
            return true;
        default:
            return false;
    }
}

static const LGHostDefinition kLGHostRegistry[LGHostIdentifierCount] = {
#define LG_HOST_ENTRY(identifier, filter, prefix, radius, bezel, thickness, refraction, index, blurValue, specular, dispersion, lightTint, darkTint) \
    { #identifier, filter, prefix, radius, bezel, thickness, refraction, index, blurValue, specular, dispersion, lightTint, darkTint },
    LG_HOST_REGISTRY(LG_HOST_ENTRY)
#undef LG_HOST_ENTRY
};

static inline enum LGHostIdentifier LGHostIdentifierForDefinition(const LGHostDefinition *host) {
    return host ? (enum LGHostIdentifier)(host - kLGHostRegistry) : LGHostIdentifierCount;
}

static inline const LGHostDefinition *LGHostDefinitionForPreferencePrefix(const char *prefix) {
    if (!prefix) return NULL;
    for (size_t i = 0; i < LGHostIdentifierCount; ++i)
        if (strcmp(kLGHostRegistry[i].preferencePrefix, prefix) == 0) return &kLGHostRegistry[i];
    return NULL;
}

static inline const LGHostDefinition *LGHostDefinitionForFilterType(const char *filterType) {
    if (!filterType) return NULL;
    for (size_t i = 0; i < LGHostIdentifierCount; ++i) {
        const char *base = kLGHostRegistry[i].filterType;
        size_t length = strlen(base);

        if (strncmp(filterType, base, length) == 0 &&
            (filterType[length] == '\0' || filterType[length] == '.')) return &kLGHostRegistry[i];
    }
    return NULL;
}

static inline enum LGHostIdentifier LGHostIdentifierForFilterType(const char *filterType) {
    return LGHostIdentifierForDefinition(LGHostDefinitionForFilterType(filterType));
}
