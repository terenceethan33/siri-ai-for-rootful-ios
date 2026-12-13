THEOS_DEVICE_IP ?= localhost
THEOS_DEVICE_PORT ?= 2222

TARGET := iphone:clang:latest:15.0
ARCHS := arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SiriAI
$(TWEAK_NAME)_FILES = Tweak.xm
$(TWEAK_NAME)_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
$(TWEAK_NAME)_FRAMEWORKS = Foundation UIKit AVFoundation
$(TWEAK_NAME)_PRIVATE_FRAMEWORKS = AssistantServices SiriUI

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += Prefs
include $(THEOS_MAKE_PATH)/aggregate.mk
