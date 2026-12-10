#pragma once
#include <math.h>

typedef struct {
    double glassPercent;
    double tintPercent;
} LGMaterialPreset;

static const LGMaterialPreset LGMaterialPresets[] = {
    {100.0, 0.0},
    {65.0, 35.0},
    {35.0, 80.0},
};
static const unsigned LGMaterialPresetCount = sizeof(LGMaterialPresets) / sizeof(LGMaterialPresets[0]);

// Derive selection from the actual settings, not a separately saved preset ID:
// moving either slider must immediately become a custom combination.
static inline int LGMaterialPresetIndex(double glassPercent, double tintPercent) {
    for (unsigned i = 0; i < LGMaterialPresetCount; ++i) {
        if (fabs(glassPercent - LGMaterialPresets[i].glassPercent) < 0.0001 &&
            fabs(tintPercent - LGMaterialPresets[i].tintPercent) < 0.0001) return (int)i;
    }
    return -1;
}
