include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiquidGlass16Renderer

LiquidGlass16Renderer_FILES = Renderer.mm LGSymbolResolver.mm
LiquidGlass16Renderer_CFLAGS = -fobjc-arc -std=c++17 -fno-objc-arc-exceptions -DLIQUIDASS_DEBUG=0
LiquidGlass16Renderer_FRAMEWORKS = Metal QuartzCore CoreFoundation
LiquidGlass16Renderer_LDFLAGS = -lc++

include $(THEOS_MAKE_PATH)/tweak.mk
