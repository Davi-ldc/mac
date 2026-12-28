DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
XCODEBUILD := DEVELOPER_DIR="$(DEVELOPER_DIR)" xcodebuild
XCRUN := DEVELOPER_DIR="$(DEVELOPER_DIR)" xcrun

BUILD ?= build
BUNDLE_ID ?= local.davi.tempo
TEAM ?=
INSTALL_TEAM ?= $(if $(TEAM),$(TEAM),BW6ZL2357B)
DEVICE ?=

SIM_APP := $(BUILD)/sim/Build/Products/Release-iphonesimulator/Tempo.app
DEV_APP := $(BUILD)/device/Build/Products/Release-iphoneos/Tempo.app
TEST_BIN := $(BUILD)/tempo-tests

TEST_SRCS := \
	tests/main.m \
	src/filter/TPNavigationPolicy.m \
	src/filter/TPFilterScripts.m \
	src/tracker/TPUsageStore.m \
	src/pause/TPPauseController.m

TEST_CFLAGS := -Os -fobjc-arc -Wall -Wextra -Wno-unused-parameter -Werror -Isrc

.PHONY: all test sim device size install clean

all: test sim device size

$(TEST_BIN): $(TEST_SRCS) src/filter/TPNavigationPolicy.h src/filter/TPFilterScripts.h src/tracker/TPUsageStore.h src/pause/TPPauseController.h
	@mkdir -p "$(BUILD)"
	clang $(TEST_CFLAGS) $(TEST_SRCS) -framework Foundation -framework WebKit -framework JavaScriptCore -lsqlite3 -o "$@"

test: $(TEST_BIN)
	"$(TEST_BIN)"

sim:
	$(XCODEBUILD) \
		-project Tempo.xcodeproj \
		-scheme Tempo \
		-configuration Release \
		-sdk iphonesimulator \
		-destination 'generic/platform=iOS Simulator' \
		ARCHS=arm64 \
		ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO \
		CODE_SIGNING_REQUIRED=NO \
		CODE_SIGN_IDENTITY= \
		PRODUCT_BUNDLE_IDENTIFIER="$(BUNDLE_ID)" \
		-derivedDataPath "$(BUILD)/sim" \
		build

device:
	$(XCODEBUILD) \
		-project Tempo.xcodeproj \
		-scheme Tempo \
		-configuration Release \
		-sdk iphoneos \
		-destination $(if $(DEVICE),'id=$(DEVICE)','generic/platform=iOS') \
		ARCHS=arm64 \
		PRODUCT_BUNDLE_IDENTIFIER="$(BUNDLE_ID)" \
		$(if $(TEAM),DEVELOPMENT_TEAM="$(TEAM)" -allowProvisioningUpdates -allowProvisioningDeviceRegistration,CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=) \
		-derivedDataPath "$(BUILD)/device" \
		build

size: device
	@set -euo pipefail; \
	BIN_BYTES=$$(stat -f%z "$(DEV_APP)/Tempo"); \
	BIN_KB=$$(awk -v b="$$BIN_BYTES" 'BEGIN {printf "%.1f", b / 1024}'); \
	APP_KB=$$(du -sk "$(DEV_APP)" | awk '{print $$1}'); \
	printf "Release arm64 Mach-O binary: %s bytes (%s KB)\n" "$$BIN_BYTES" "$$BIN_KB"; \
	printf "Release arm64 Tempo.app:     %s KB\n" "$$APP_KB"; \
	test "$$BIN_BYTES" -le 256000 || { echo "FAIL: binary exceeds 250 KB cap"; exit 1; }; \
	test "$$APP_KB" -le 512 || { echo "FAIL: Tempo.app exceeds 512 KB cap"; exit 1; }; \
	test ! -d "$(DEV_APP)/Base.lproj/LaunchScreen.storyboardc" || { echo "FAIL: storyboard leaked"; exit 1; }; \
	echo "Size & bundle invariants OK"

# Weekly renewals change only the provisioning profile: xcodebuild swaps it into the bundle without
# re-signing, which breaks the seal, so the bundle is rebuilt from scratch.
install: test
	@set -euo pipefail; \
	test -n "$(INSTALL_TEAM)" || { echo "Usage: make install TEAM=<AppleTeamID> [BUNDLE_ID=<id>] [DEVICE=<UDID>]"; exit 1; }; \
	DEV_ID="$(DEVICE)"; \
	if [ -z "$$DEV_ID" ]; then \
		DEV_ID=$$($(XCRUN) devicectl list devices --json-output - 2>/dev/null | python3 -I -c 'import json, sys; data = json.load(sys.stdin); devs = [d for d in data.get("result", {}).get("devices", []) if d.get("hardwareProperties", {}).get("reality") == "physical" and d.get("hardwareProperties", {}).get("deviceType") == "iPhone" and d.get("connectionProperties", {}).get("pairingState") == "paired" and d.get("connectionProperties", {}).get("tunnelState") != "unavailable"]; sys.exit(2) if len(devs) == 0 else (sys.exit(3) if len(devs) > 1 else print(devs[0]["hardwareProperties"]["udid"]))'); \
	fi; \
	test -n "$$DEV_ID" || { echo "No single connected paired physical iPhone found; pass DEVICE=<UDID>"; exit 1; }; \
	echo "Building signed Release app for $$DEV_ID (TEAM=$(INSTALL_TEAM), BUNDLE_ID=$(BUNDLE_ID))..."; \
	rm -rf "$(DEV_APP)"; \
	$(MAKE) device TEAM="$(INSTALL_TEAM)" DEVICE="$$DEV_ID" BUNDLE_ID="$(BUNDLE_ID)" BUILD="$(BUILD)"; \
	codesign --verify --strict "$(DEV_APP)"; \
	echo "Installing $(DEV_APP) onto $$DEV_ID..."; \
	$(XCRUN) devicectl device install app --device "$$DEV_ID" "$(DEV_APP)" && \
	$(XCRUN) devicectl device process launch --device "$$DEV_ID" "$(BUNDLE_ID)"

clean:
	rm -rf "$(BUILD)"
