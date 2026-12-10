include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = AuraGlassPrefs

AuraGlassPrefs_FILES = LGSettingsController.m ../LGGlassView.m
AuraGlassPrefs_FRAMEWORKS = UIKit QuartzCore
AuraGlassPrefs_PRIVATE_FRAMEWORKS = Preferences SpringBoardServices FrontBoardServices
AuraGlassPrefs_INSTALL_PATH = /Library/PreferenceBundles
AuraGlassPrefs_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/bundle.mk
