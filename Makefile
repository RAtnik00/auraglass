TARGET = iphone:clang:16.5:16.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiquidGlass16

LiquidGlass16_FILES = Tweak.xm LGGlassView.m
LG_DIAGNOSTICS ?= 0
LiquidGlass16_CFLAGS = -fobjc-arc -DLG_ENABLE_DIAGNOSTICS=$(LG_DIAGNOSTICS)
LiquidGlass16_FRAMEWORKS = UIKit QuartzCore CoreImage CoreMotion

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += Preferences LiveRenderer Spotlight
include $(THEOS_MAKE_PATH)/aggregate.mk

.PHONY: test
test:
	./tests/run.sh
