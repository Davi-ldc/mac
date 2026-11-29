#!/bin/zsh
# Installs a verified release build of Spotify Native to /Applications/Spotify.app
# (NEVER touches /Applications/Spotify Original.app or com.spotify.client).
# Copies the Spotify icon at install time only; never stores trademarked .icns in the repo.
set -e

ROOT=${0:A:h:h}
APP_NAME="Spotify Native"
BUNDLE_ID="local.spotify-native"
DEFAULT_APP="/Applications/Spotify.app"
LEGACY_APP="/Applications/Spotify Native.app"
ALLOWED_EXISTING_IDS=(rvdh.Spotifly)
FORBIDDEN_IDS=(com.spotify.client)
FORBIDDEN_APP_BASENAMES=("Spotify Original.app")
ICON_CANDIDATES=(
  "/Applications/Spotify Original.app/Contents/Resources/AppIcon.icns"
  "/Applications/Spotify.app/Contents/Resources/AppIcon.icns"
)

source "$ROOT/../common/mk/install-app.sh"
