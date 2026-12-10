#import <Foundation/Foundation.h>
#include <assert.h>

static NSMutableDictionary *settings;
static BOOL failNextSync;
static CFPropertyListRef LGTestCopy(CFStringRef key, CFStringRef domain) {
    id value = settings[(__bridge NSString *)key];
    return value ? CFRetain((__bridge CFTypeRef)value) : NULL;
}
static Boolean LGTestBoolean(CFStringRef key, CFStringRef domain, Boolean *exists) {
    NSNumber *value = settings[(__bridge NSString *)key];
    if (exists) *exists = value != nil;
    return value.boolValue;
}
static void LGTestSet(CFStringRef key, CFPropertyListRef value, CFStringRef domain) {
    if (value) settings[(__bridge NSString *)key] = (__bridge id)value;
    else [settings removeObjectForKey:(__bridge NSString *)key];
}
static Boolean LGTestSync(CFStringRef domain) {
    if (!failNextSync) return true;
    failNextSync = NO;
    return false;
}
#define CFPreferencesCopyAppValue LGTestCopy
#define CFPreferencesGetAppBooleanValue LGTestBoolean
#define CFPreferencesSetAppValue LGTestSet
#define CFPreferencesAppSynchronize LGTestSync
#import "../LGSettingsReset.h"
#undef CFPreferencesCopyAppValue
#undef CFPreferencesGetAppBooleanValue
#undef CFPreferencesSetAppValue
#undef CFPreferencesAppSynchronize

int main(void) {
    @autoreleasepool {
        settings = [@{@"GlassLevel": @25, @"GlassTint": @90, @"ClockGlassEnabled": @NO,
            @"DockUseCustom": @YES, @"DockGlassLevel": @0, @"DockGlassTint": @80,
            @"unrelated": @"preserve"} mutableCopy];
        NSDictionary *before = [settings copy];
        failNextSync = YES;
        assert(!LGResetGlassSettings());
        assert([settings isEqualToDictionary:before]);
        assert(LGResetGlassSettings());
        assert(settings.count == 1);
        assert([settings[@"unrelated"] isEqualToString:@"preserve"]);
        assert(LGReadGlassPreference(CFSTR("GlassLevel")) == 1.0);
        assert(fabs(LGReadGlassPreference(CFSTR("GlassTint")) - .35) < .00001);
        assert(LGReadGlassEnabled(LGClockGlassEnabledKey()));
        for (LGMaterialSection section = LGMaterialSectionDock; section < LGMaterialSectionCount; ++section) {
            LGSectionMaterialSettings value = LGReadSectionMaterial(section);
            assert(!value.custom && value.level == 1.0 && fabs(value.tint - .35) < .00001);
        }
        // A second reset is harmless and still preserves unrelated values.
        assert(LGResetGlassSettings() && settings.count == 1);
        puts("settings reset: passed");
    }
}
