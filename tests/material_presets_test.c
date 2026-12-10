#include "../LGMaterialPresets.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    // The existing approved default remains custom; opening the menu must not
    // silently identify or replace it with a different preset.
    assert(LGMaterialPresetIndex(100, 35) == -1);
    assert(LGMaterialPresetIndex(100, 0) == 0);
    assert(LGMaterialPresetIndex(65, 35) == 1);
    assert(LGMaterialPresetIndex(35, 80) == 2);
    // Changing either control clears the selection; returning restores it.
    assert(LGMaterialPresetIndex(64.9, 35) == -1);
    assert(LGMaterialPresetIndex(65, 35.1) == -1);
    assert(LGMaterialPresetIndex(65.000001, 34.999999) == 1);
    assert(LGMaterialPresetIndex(NAN, 35) == -1);
    assert(LGMaterialPresetIndex(INFINITY, 0) == -1);
    for (unsigned i = 0; i < LGMaterialPresetCount; ++i) {
        assert(LGMaterialPresets[i].glassPercent >= 0 && LGMaterialPresets[i].glassPercent <= 100);
        assert(LGMaterialPresets[i].tintPercent >= 0 && LGMaterialPresets[i].tintPercent <= 100);
        if (i) {
            assert(LGMaterialPresets[i].glassPercent < LGMaterialPresets[i - 1].glassPercent);
            assert(LGMaterialPresets[i].tintPercent > LGMaterialPresets[i - 1].tintPercent);
        }
    }
    puts("material presets: passed");
}
