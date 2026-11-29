# spotify-native build built on ../common/mk/app.mk (pure Objective-C + C, ARC, zero Swift/SwiftUI).
# `make` builds $(BUILD)/Spotify Native.app (signed; RELEASE=1 strips tests & accepts ICON=<path>).
# `make test` runs DAG verification + headless --selftest (`T="Name ..."` filters by substring).
# `make memory` runs synthetic 5,000-track SQLite startup + open/closed RAM benchmark (--memory).
# `make bench` runs search/favorite/scroll/coalesce latency benchmarks (--bench).
# `make probe` builds tools/fairplay_probe for offline/live FairPlay verification.

BUILD ?= build
APP_NAME = Spotify Native
BIN_NAME = spotify-native
BUNDLE_ID = local.spotify-native
DAG_CONFIG = dag.json
XCASSETS = resources/Assets.xcassets
EXTRA_CFLAGS = -Itests/support

FRAMEWORKS = -framework UniformTypeIdentifiers -framework Security -framework SystemConfiguration \
             -framework Network -framework AVFoundation -framework CoreMedia -framework MediaPlayer -lz

include ../common/mk/app.mk

# tools/fairplay_probe links only non-UI/non-main core sources plus mc_mem.
PROBE_BIN = tools/fairplay_probe
PROBE_CORE_SOURCES := $(shell find src/theme src/model src/store src/auth src/net src/connect src/audio -name '*.m' | sort)
PROBE_OBJECTS := $(BUILD)/obj/common/mc_mem.o $(patsubst src/%.m,$(BUILD)/obj/src/%.o,$(PROBE_CORE_SOURCES)) $(BUILD)/obj/tools/fairplay_probe.o

$(BUILD)/obj/tools/%.o: tools/%.m $(FLAGS_STAMP)
	@mkdir -p $(@D)
	clang $(BUILD_FLAGS) -c $< -o $@

$(PROBE_BIN): $(PROBE_OBJECTS)
	@mkdir -p $(@D)
	clang $(BUILD_FLAGS) $(PROBE_OBJECTS) $(COMMON_FRAMEWORKS) $(FRAMEWORKS) $(EXTRA_LDFLAGS) -Wl,-dead_strip -o $@

probe: $(PROBE_BIN)

.PHONY: probe

-include $(BUILD)/obj/tools/fairplay_probe.d
