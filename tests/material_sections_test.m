#import <Foundation/Foundation.h>
#include <assert.h>

static NSMutableDictionary *settings;
static CFPropertyListRef LGTestCopy(CFStringRef key, CFStringRef domain) {
    id value = settings[(__bridge NSString *)key];
    return value ? CFRetain((__bridge CFTypeRef)value) : NULL;
}
static Boolean LGTestBoolean(CFStringRef key, CFStringRef domain, Boolean *exists) {
    NSNumber *value = settings[(__bridge NSString *)key];
    if (exists) *exists = value != nil;
    return value.boolValue;
}
// Test the production preference reader without touching any user's defaults.
#define CFPreferencesCopyAppValue LGTestCopy
#define CFPreferencesGetAppBooleanValue LGTestBoolean
#import "../GlassPreferences.h"
#undef CFPreferencesCopyAppValue
#undef CFPreferencesGetAppBooleanValue

static NSString *key(LGMaterialSection section, NSString *name) {
    return (__bridge NSString *)LGSectionPreferenceKey(section, (__bridge CFStringRef)name);
}
static void near(double actual, double expected) { assert(fabs(actual - expected) < 0.00001); }

int main(void) {
    @autoreleasepool {
        settings = [@{@"GlassLevel": @65, @"GlassTint": @35} mutableCopy];
        NSMutableSet *keys = [NSMutableSet set];
        for (LGMaterialSection section = LGMaterialSectionDock; section < LGMaterialSectionCount; ++section) {
            for (NSString *name in @[@"UseCustom", @"GlassLevel", @"GlassTint"]) {
                NSString *stored = key(section, name);
                assert(![keys containsObject:stored]);
                [keys addObject:stored];
            }
            LGSectionMaterialSettings inherited = LGReadSectionMaterial(section);
            assert(!inherited.custom);
            near(inherited.level, .65); near(inherited.tint, .35);
        }
        // A section can keep its light appearance while inheriting intensity and tint.
        assert(LGReadSectionMaterial(LGMaterialSectionDock).darken);
        settings[key(LGMaterialSectionDock, @"DarkenGlass")] = @NO;
        assert(!LGReadSectionMaterial(LGMaterialSectionDock).darken);
        assert(!LGReadSectionMaterial(LGMaterialSectionDock).custom);
        assert(LGReadSectionMaterial(LGMaterialSectionFolders).darken);
        settings[@"DarkenGlass"] = @NO;
        for (LGMaterialSection section = LGMaterialSectionGlobal; section < LGMaterialSectionCount; ++section)
            assert(!LGReadSectionMaterial(section).darken);
        settings[@"DarkenGlass"] = @YES;
        assert(LGReadSectionMaterial(LGMaterialSectionFolders).darken);
        assert(!LGReadSectionMaterial(LGMaterialSectionDock).darken);

        settings[key(LGMaterialSectionDock, @"UseCustom")] = @YES;
        settings[key(LGMaterialSectionDock, @"GlassLevel")] = @0;
        settings[key(LGMaterialSectionDock, @"GlassTint")] = @80;
        LGSectionMaterialSettings dock = LGReadSectionMaterial(LGMaterialSectionDock);
        assert(dock.custom); near(dock.level, 0); near(dock.tint, .8);
        // Global presets affect inherited sections, leaving an overridden Dock intact.
        settings[@"GlassLevel"] = @100; settings[@"GlassTint"] = @0;
        near(LGReadSectionMaterial(LGMaterialSectionFolders).level, 1);
        near(LGReadSectionMaterial(LGMaterialSectionDock).level, 0);
        near(LGReadSectionMaterial(LGMaterialSectionDock).tint, .8);
        // Disabling an override restores inheritance without deleting its saved values.
        settings[key(LGMaterialSectionDock, @"UseCustom")] = @NO;
        near(LGReadSectionMaterial(LGMaterialSectionDock).level, 1);
        near(LGReadSectionSlider(LGMaterialSectionDock, CFSTR("GlassLevel")), 0);
        // Missing and malformed local values safely fall back to the global values.
        settings[key(LGMaterialSectionSearch, @"UseCustom")] = @YES;
        settings[key(LGMaterialSectionSearch, @"GlassTint")] = @"invalid";
        near(LGReadSectionMaterial(LGMaterialSectionSearch).level, 1);
        near(LGReadSectionMaterial(LGMaterialSectionSearch).tint, 0);
        settings[@"GlassLevel"] = @65; settings[@"GlassTint"] = @20;
        settings[key(LGMaterialSectionSearch, @"GlassLevel")] = @(NAN);
        settings[key(LGMaterialSectionSearch, @"GlassTint")] = @(INFINITY);
        near(LGReadSectionMaterial(LGMaterialSectionSearch).level, .65);
        near(LGReadSectionMaterial(LGMaterialSectionSearch).tint, .20);
        // Unknown keys and invalid sections must never route to global writes.
        assert(LGSectionPreferenceKey(LGMaterialSectionDock, CFSTR("typo")) == NULL);
        assert(LGSectionPreferenceKey(LGMaterialSectionGlobal, CFSTR("UseCustom")) == NULL);
        assert(LGSectionPreferenceKey(LGMaterialSectionDock, NULL) == NULL);
        assert(LGSectionPreferenceKey((LGMaterialSection)-1, CFSTR("GlassLevel")) == NULL);
        assert(LGSectionPreferenceKey(LGMaterialSectionCount, CFSTR("GlassTint")) == NULL);
        assert(!LGSectionUsesCustomMaterial((LGMaterialSection)-1));
        assert(!LGSectionUsesCustomMaterial(LGMaterialSectionCount));
        near(LGReadSectionMaterial(LGMaterialSectionCount).level, .65);
        puts("material sections: passed");
    }
}
