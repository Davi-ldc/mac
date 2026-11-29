#!/bin/zsh
# Safely removes WhatsApp Native without ever touching official WhatsApp.app.
set -e

APP="${APP:-/Applications/WhatsApp Native.app}"
BUNDLE_ID="local.whatsapp-native"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

RESOLVED_APP="${APP:A}"
if [[ "${RESOLVED_APP:l}" == "/applications/whatsapp.app" || "${APP:t:l}" == "whatsapp.app" ]]; then
  echo "Refusing to uninstall protected official WhatsApp.app ($APP)" >&2
  exit 1
fi

if [[ -e "$APP" ]]; then
  EXISTING_ID=$(defaults read "$APP/Contents/Info" CFBundleIdentifier 2>/dev/null || true)
  if [[ "$EXISTING_ID" != "$BUNDLE_ID" ]]; then
    echo "$APP has bundle identifier '$EXISTING_ID' (expected '$BUNDLE_ID'); nothing removed" >&2
    exit 1
  fi

  for pid in $(pgrep -f "^$APP/Contents/MacOS/" 2>/dev/null || true); do
    osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid).terminate" >/dev/null 2>&1 || true
  done
  for i in {1..30}; do
    pgrep -f "^$APP/Contents/MacOS/" >/dev/null 2>&1 || break
    sleep 0.1
  done

  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
  rm -rf "$APP"
  echo "Removed $APP"
else
  echo "$APP not installed"
fi

if [[ "$1" == "--forget" ]]; then
  rm -rf "$HOME/Library/Application Support/WhatsApp Native"
  echo "Removed WhatsApp Native application data"
fi
