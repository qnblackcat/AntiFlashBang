AFB_VERSION := $(shell awk '/^Version:/ {print $$2}' ../control)

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = AntiFlashBangPrefs

AntiFlashBangPrefs_FILES = AFBRootListController.m ../AFBLog.m
AntiFlashBangPrefs_FRAMEWORKS = UIKit LocalAuthentication
AntiFlashBangPrefs_PRIVATE_FRAMEWORKS = Preferences
AntiFlashBangPrefs_INSTALL_PATH = /Library/PreferenceBundles
AntiFlashBangPrefs_CFLAGS = -fobjc-arc -DAFB_VERSION=\"$(AFB_VERSION)\"

include $(THEOS_MAKE_PATH)/bundle.mk
