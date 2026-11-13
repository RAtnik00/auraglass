TARGET = iphone:clang:16.5:16.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiquidGlass16 LiquidGlass16UIKit

LiquidGlass16_FILES = Tweak.xm
LiquidGlass16_CFLAGS = -fobjc-arc
LiquidGlass16_FRAMEWORKS = UIKit QuartzCore CoreImage

LiquidGlass16UIKit_FILES = AppGlass.xm
LiquidGlass16UIKit_CFLAGS = -fobjc-arc
LiquidGlass16UIKit_FRAMEWORKS = UIKit QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += Preferences
include $(THEOS_MAKE_PATH)/aggregate.mk
