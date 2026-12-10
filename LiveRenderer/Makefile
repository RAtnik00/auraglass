include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiquidGlass16Renderer

LiquidGlass16Renderer_FILES = Renderer.mm LGSymbolResolver.mm
LiquidGlass16Renderer_CFLAGS = -fobjc-arc -std=c++17 -fno-objc-arc-exceptions -DLIQUIDASS_DEBUG=0
LiquidGlass16Renderer_FRAMEWORKS = Metal QuartzCore CoreFoundation

include $(THEOS_MAKE_PATH)/tweak.mk
