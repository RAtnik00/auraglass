#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <notify.h>
#import "../GlassPreferences.h"

@interface LGSettingsController : PSListController
@end

@implementation LGSettingsController

- (NSMutableArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length) {
        return nil;
    }
    CFPreferencesAppSynchronize(LGGlassPreferencesDomain());
    return @(round(LGReadGlassPreference((__bridge CFStringRef)key) * 100.0));
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *property = [specifier propertyForKey:@"key"];
    if (!property.length || ![value isKindOfClass:NSNumber.class]) {
        return;
    }

    CFStringRef key = (__bridge CFStringRef)property;
    NSNumber *percent = @(round(LGNormalizeGlassPreference(key, [value doubleValue]) * 100.0));
    CFStringRef domain = LGGlassPreferencesDomain();
    CFPreferencesSetAppValue(key, (__bridge CFNumberRef)percent, domain);
    if (CFPreferencesAppSynchronize(domain)) {
        notify_post(LGGlassPreferencesChanged);
    }
}

@end
