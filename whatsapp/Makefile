# whatsapp-native build built on ../common/mk/app.mk.
BUILD ?= build
APP_NAME = WhatsApp Native
BIN_NAME = whatsapp-native
BUNDLE_ID = local.whatsapp-native
DAG_CONFIG = dag.json
XCASSETS = resources/Assets.xcassets

# AudioToolbox is lazy-dlopen'd inside media/audio_ptt.m; UniformTypeIdentifiers, Security, CoreAudio, and zlib are omitted.
FRAMEWORKS = -framework Network -framework UserNotifications

LIBOPUS_A := $(firstword $(wildcard /opt/homebrew/opt/opus/lib/libopus.a /usr/local/opt/opus/lib/libopus.a))
LIBOPUS_DYLIB := $(if $(LIBOPUS_A),,$(firstword $(wildcard /opt/homebrew/opt/opus/lib/libopus.0.dylib /usr/local/opt/opus/lib/libopus.0.dylib)))
EXTRA_CFLAGS = $(if $(LIBOPUS_A),-DWA_HAS_STATIC_OPUS)
EXTRA_LDFLAGS = $(LIBOPUS_A)

HAS_CORE := $(wildcard core/go.mod)
CORE_BIN = $(BUILD)/wa-core
CORE_SOURCES := $(if $(HAS_CORE),$(shell find core -type f \( -name '*.go' -o -name 'go.mod' -o -name 'go.sum' \) | sort))
CORE_DEP := $(if $(HAS_CORE),$(CORE_BIN))
EXTRA_RESOURCES = $(CORE_DEP)

BUNDLE_POST_STAGE = \
	$(if $(LIBOPUS_DYLIB),mkdir -p "$(APP)/Contents/Frameworks" && cp "$(LIBOPUS_DYLIB)" "$(APP)/Contents/Frameworks/libopus.0.dylib" && chmod 755 "$(APP)/Contents/Frameworks/libopus.0.dylib" && install_name_tool -id @rpath/libopus.0.dylib "$(APP)/Contents/Frameworks/libopus.0.dylib" && codesign --force --sign "$(RESOLVED_SIGN_IDENTITY)" "$(APP)/Contents/Frameworks/libopus.0.dylib" &&) \
	$(if $(HAS_CORE),mkdir -p "$(APP)/Contents/Helpers" && cp "$(CORE_BIN)" "$(APP)/Contents/Helpers/wa-core" && chmod +x "$(APP)/Contents/Helpers/wa-core" && codesign --force $(CODESIGN_OPTS) --sign "$(RESOLVED_SIGN_IDENTITY)" --identifier $(BUNDLE_ID).wa-core "$(APP)/Contents/Helpers/wa-core",true)

PRE_TEST_CMD = cd core && CGO_ENABLED=1 CGO_CFLAGS="-mmacosx-version-min=$(MIN_MACOS)" CGO_LDFLAGS="-mmacosx-version-min=$(MIN_MACOS) -L/usr/lib" go test -tags "libsqlite3 sqlite_omit_load_extension" -race ./...

include ../common/mk/app.mk

$(CORE_BIN): $(CORE_SOURCES)
	@mkdir -p $(@D)
	cd core && CGO_ENABLED=1 CGO_CFLAGS="-mmacosx-version-min=$(MIN_MACOS)" CGO_LDFLAGS="-mmacosx-version-min=$(MIN_MACOS) -L/usr/lib" go build -tags "libsqlite3 sqlite_omit_load_extension" -ldflags="-s -w" -o "$(abspath $@)" .

core: $(CORE_DEP)
	$(if $(HAS_CORE),@echo "Built $(CORE_BIN)",@echo "Skipping core build: core/go.mod not present")

.PHONY: core
