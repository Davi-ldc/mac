#!/bin/zsh
# Installs a verified release build of WhatsApp Native to /Applications/WhatsApp Native.app.
# NEVER touches /Applications/WhatsApp.app or net.whatsapp.WhatsApp.
set -e

ROOT=${0:A:h:h}
APP_NAME="WhatsApp Native"
BUNDLE_ID="local.whatsapp-native"
DEFAULT_APP="/Applications/WhatsApp Native.app"
FORBIDDEN_IDS="net.whatsapp.WhatsApp"
FORBIDDEN_APP_BASENAMES="whatsapp.app"
ICON_CANDIDATES="/Applications/WhatsApp.app/Contents/Resources/AppIcon.icns"

source "$ROOT/../common/mk/install-app.sh"
