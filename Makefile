TARGET = iphone:clang:16.5:14.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = backboardd SpringBoard PassbookUIService PassbookUISceneService Passbook Preferences

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AntiFlashBang
AntiFlashBang_FILES = Tweak.x AFBPresent.x AFBLog.m
AntiFlashBang_FRAMEWORKS = CoreMotion
AntiFlashBang_CFLAGS = -fobjc-arc

SUBPROJECTS = prefs

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/aggregate.mk
