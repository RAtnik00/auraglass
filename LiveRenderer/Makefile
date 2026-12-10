include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AuraGlassRenderer

AuraGlassRenderer_FILES = Renderer.mm LGSymbolResolver.mm
AuraGlassRenderer_CFLAGS = -fobjc-arc -std=c++17 -fno-objc-arc-exceptions -DAURAGLASS_RENDERER_DEBUG=0
AuraGlassRenderer_FRAMEWORKS = Metal QuartzCore CoreFoundation

include $(THEOS_MAKE_PATH)/tweak.mk
