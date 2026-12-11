#pragma once
#import <Foundation/Foundation.h>
#import "GlassPreferences.h"

static inline NSArray<NSString *> *LGResettableGlassKeys(void) {
    NSMutableArray *keys = [@[@"GlassLevel", @"GlassTint", @"DarkenGlass", @"ClockGlassEnabled",
        @"LibraryCategoriesGlassEnabled", @"LibrarySearchGlassEnabled",
        @"QuickActionsGlassEnabled", @"AlertsGlassEnabled"] mutableCopy];
    for (LGMaterialSection section = LGMaterialSectionDock; section < LGMaterialSectionCount; ++section) {
        for (NSString *name in @[@"UseCustom", @"GlassLevel", @"GlassTint", @"DarkenGlass"])
            [keys addObject:(__bridge NSString *)LGSectionPreferenceKey(section, (__bridge CFStringRef)name)];
    }
    return keys;
}

static inline BOOL LGResetGlassSettings(void) {
    NSArray<NSString *> *keys = LGResettableGlassKeys();
    NSMutableDictionary *previous = [NSMutableDictionary dictionary];
    for (NSString *key in keys) {
        CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key, LGGlassPreferencesDomain());
        if (value) {
            previous[key] = (__bridge id)value;
            CFRelease(value);
        }
        CFPreferencesSetAppValue((__bridge CFStringRef)key, NULL, LGGlassPreferencesDomain());
    }
    // Removing only our known keys restores the shared defaults, including
    // section inheritance, without clearing unrelated preferences in the domain.
    if (CFPreferencesAppSynchronize(LGGlassPreferencesDomain())) return YES;
    for (NSString *key in keys)
        CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)previous[key], LGGlassPreferencesDomain());
    CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
    return NO;
}
