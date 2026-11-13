#import <UIKit/UIKit.h>
#import <Preferences/PSListController.h>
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
    return @(round(LGReadGlassLevel() * 100.0));
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    if (![value isKindOfClass:NSNumber.class]) {
        return;
    }

    NSNumber *percent = @(round(LGNormalizeGlassLevel([value doubleValue]) * 100.0));
    CFStringRef domain = CFSTR("io.github.ratnik00.liquidglass16");
    CFPreferencesSetAppValue(CFSTR("GlassLevel"), (__bridge CFNumberRef)percent, domain);
    if (CFPreferencesAppSynchronize(domain)) {
        int token;
        if (notify_register_check(LGGlassPreferencesChanged, &token) == NOTIFY_STATUS_OK) {
            LGPublishGlassLevel(token, percent.doubleValue / 100.0);
            notify_cancel(token);
        }
        notify_post(LGGlassPreferencesChanged);
    }
}

@end
