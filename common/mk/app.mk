# Shared Makefile for native macOS Objective-C + C apps built on ../common.
# Required app variables before including this file:
#   APP_NAME    Display/bundle name (produces $(BUILD)/$(APP_NAME).app)
#   BIN_NAME    Executable name in $(BUILD)/$(BIN_NAME)
#   BUNDLE_ID   CFBundleIdentifier used for codesign --identifier
#
# Optional app variables:
#   COMMON_DIR, BUILD, MIN_MACOS, SIGN_IDENTITY, HARDENED_RUNTIME,
#   COMMON_FRAMEWORKS, FRAMEWORKS, EXTRA_CFLAGS, EXTRA_LDFLAGS,
#   XCASSETS, ACCENT_COLOR, EXTRA_RESOURCES, BUNDLE_POST_STAGE,
#   DAG_CONFIG, PRE_TEST_CMD, TEST_ARGS, MEMORY_ARGS, BENCH_ARGS

ifeq ($(strip $(APP_NAME)),)
$(error APP_NAME must be set before including common/mk/app.mk)
endif
ifeq ($(strip $(BIN_NAME)),)
$(error BIN_NAME must be set before including common/mk/app.mk)
endif
ifeq ($(strip $(BUNDLE_ID)),)
$(error BUNDLE_ID must be set before including common/mk/app.mk)
endif

COMMON_DIR ?= ../common
BUILD ?= build
MIN_MACOS ?= 14.4
SIGN_IDENTITY ?= Davi Local Code Signing
HARDENED_RUNTIME ?= 1
ACCENT_COLOR ?= AccentColor
COMMON_FRAMEWORKS ?= -framework Foundation -framework CoreFoundation -framework CoreGraphics -framework CoreText \
                     -framework QuartzCore -framework ImageIO -framework AppKit -lsqlite3

COMMON_ROOT := $(patsubst %/,%,$(COMMON_DIR))
COMMON_SRC := $(COMMON_ROOT)/src
COMMON_MK := $(COMMON_ROOT)/mk

APP := $(BUILD)/$(APP_NAME).app
BIN := $(BUILD)/$(BIN_NAME)
STAMP := $(BUILD)/bundle.stamp

RESOLVED_SIGN_IDENTITY := $(shell if [ "$(SIGN_IDENTITY)" = "-" ]; then echo "-"; elif security find-identity -v -p codesigning 2>/dev/null | grep -qF '"$(SIGN_IDENTITY)"'; then echo "$(SIGN_IDENTITY)"; else echo "-"; fi)
CODESIGN_OPTS := $(if $(filter -,$(RESOLVED_SIGN_IDENTITY)),,$(if $(filter 1 true YES yes,$(HARDENED_RUNTIME)),--options runtime))

ACTOOL := $(shell if [ -x /Applications/Xcode.app/Contents/Developer/usr/bin/actool ]; then echo /Applications/Xcode.app/Contents/Developer/usr/bin/actool; else xcrun --find actool 2>/dev/null || true; fi)

BUILD_FLAGS := -Os -flto=thin -fobjc-arc -Wall -Wextra -Wno-unused-parameter -Werror \
               -mmacosx-version-min=$(MIN_MACOS) -Isrc -I$(COMMON_SRC) -MMD -MP \
               $(EXTRA_CFLAGS) $(if $(RELEASE),-DMC_RELEASE)

COMMON_SOURCES := $(sort $(wildcard $(COMMON_SRC)/*.m))
ifneq ($(RELEASE),)
COMMON_SOURCES := $(filter-out %/mc_test.m,$(COMMON_SOURCES))
endif
COMMON_OBJECTS := $(patsubst $(COMMON_SRC)/%.m,$(BUILD)/obj/common/%.o,$(COMMON_SOURCES))

SRC_SOURCES := $(shell test -d src && find src -name '*.m' 2>/dev/null | sort)
SRC_OBJECTS := $(patsubst src/%.m,$(BUILD)/obj/src/%.o,$(SRC_SOURCES))

TEST_SOURCES := $(if $(RELEASE),,$(shell test -d tests && find tests -name '*.m' 2>/dev/null | sort))
TEST_OBJECTS := $(patsubst tests/%.m,$(BUILD)/obj/tests/%.o,$(TEST_SOURCES))

APP_OBJECTS := $(COMMON_OBJECTS) $(SRC_OBJECTS) $(TEST_OBJECTS)

XCASSETS_FILES := $(if $(XCASSETS),$(shell test -d "$(XCASSETS)" && find "$(XCASSETS)" -type f 2>/dev/null | sort))
BUNDLE_RESOURCES := resources/Info.plist $(XCASSETS_FILES) $(ICON) $(EXTRA_RESOURCES)

# Rebuild all objects when compiler flags, RELEASE mode, or BUILD path spelling change
# (prevents stale .o reuse when .d target paths differ between relative and absolute BUILD).
FLAGS_STAMP := $(BUILD)/obj/flags.stamp
$(shell mkdir -p "$(BUILD)/obj"; printf '%s\n' '$(BUILD_FLAGS) | $(RELEASE) | $(BUILD)' > "$(FLAGS_STAMP).tmp"; cmp -s "$(FLAGS_STAMP).tmp" "$(FLAGS_STAMP)" 2>/dev/null || mv "$(FLAGS_STAMP).tmp" "$(FLAGS_STAMP)"; rm -f "$(FLAGS_STAMP).tmp")

all: $(STAMP)

$(BUILD)/obj/common/%.o: $(COMMON_SRC)/%.m $(FLAGS_STAMP)
	@mkdir -p $(@D)
	clang $(BUILD_FLAGS) -c $< -o $@

$(BUILD)/obj/src/%.o: src/%.m $(FLAGS_STAMP)
	@mkdir -p $(@D)
	clang $(BUILD_FLAGS) -c $< -o $@

$(BUILD)/obj/tests/%.o: tests/%.m $(FLAGS_STAMP)
	@mkdir -p $(@D)
	clang $(BUILD_FLAGS) -c $< -o $@

$(BIN): $(APP_OBJECTS)
	@mkdir -p $(@D)
	clang $(BUILD_FLAGS) $(APP_OBJECTS) $(COMMON_FRAMEWORKS) $(FRAMEWORKS) $(EXTRA_LDFLAGS) -Wl,-dead_strip -o $@
	strip -x $@

$(STAMP): $(BIN) $(BUNDLE_RESOURCES)
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp resources/Info.plist "$(APP)/Contents/Info.plist"
	cp "$(BIN)" "$(APP)/Contents/MacOS/$(APP_NAME)"
	$(if $(and $(XCASSETS),$(ACTOOL)),"$(ACTOOL)" --compile "$(APP)/Contents/Resources" --platform macosx --minimum-deployment-target $(MIN_MACOS) --accent-color $(ACCENT_COLOR) "$(XCASSETS)" >/dev/null 2>&1 || true)
	$(if $(ICON),cp "$(ICON)" "$(APP)/Contents/Resources/AppIcon.icns" && plutil -replace CFBundleIconFile -string AppIcon "$(APP)/Contents/Info.plist")
	$(if $(BUNDLE_POST_STAGE),$(BUNDLE_POST_STAGE))
	codesign --force $(CODESIGN_OPTS) --sign "$(RESOLVED_SIGN_IDENTITY)" --identifier $(BUNDLE_ID) "$(APP)"
	touch $@

check-dag:
	python3 "$(COMMON_MK)/check-dag.py" --check-common "$(COMMON_SRC)"
	$(if $(DAG_CONFIG),python3 "$(COMMON_MK)/check-dag.py" src "$(DAG_CONFIG)")

test: check-dag $(STAMP)
	$(if $(PRE_TEST_CMD),$(PRE_TEST_CMD))
	"$(APP)/Contents/MacOS/$(APP_NAME)" --selftest "$(CURDIR)" $(TEST_ARGS) $(T)

memory: $(STAMP)
	"$(APP)/Contents/MacOS/$(APP_NAME)" --memory $(MEMORY_ARGS)

bench: $(STAMP)
	"$(APP)/Contents/MacOS/$(APP_NAME)" --bench $(BENCH_ARGS)

clean:
	rm -rf "$(BUILD)"

.PHONY: all check-dag test memory bench clean

-include $(APP_OBJECTS:.o=.d)
