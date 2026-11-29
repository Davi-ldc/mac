#!/bin/zsh
# Unified verified release installer for native macOS apps sharing ../common.
# Can be sourced (supports zsh arrays and function hooks) or executed with env vars.
#
# Required variables:
#   ROOT                    App repository root directory
#   APP_NAME                Bundle name produced by make (e.g. "WhatsApp Native")
#   BUNDLE_ID               Target CFBundleIdentifier (e.g. "local.whatsapp-native")
#   DEFAULT_APP             Default install path when APP is unset
#
# Optional variables:
#   APP                     Override destination .app path (defaults to DEFAULT_APP)
#   SIGN_IDENTITY           Preferred signing identity (defaults to "Davi Local Code Signing")
#   ALLOWED_EXISTING_IDS    Extra bundle IDs allowed to be replaced (BUNDLE_ID is always allowed)
#   FORBIDDEN_IDS           Bundle IDs strictly refused to overwrite
#   FORBIDDEN_APP_BASENAMES Refused basenames (e.g. "WhatsApp.app") or absolute paths (case-insensitive)
#   ICON_CANDIDATES         Local .icns paths checked in order (copied at install time only)
#   LEGACY_APP              Old .app path removed after install ONLY if its CFBundleIdentifier == BUNDLE_ID
#   SMOKE_ARGS              Optional CLI args run against staged release binary before atomic swap
#   POST_INSTALL_HOOK       Optional zsh function name or shell command run after lsregister

_mc_unpack_list() {
  local var_name="$1"
  local split_mode="$2" # "path" (newline/colon) or "token" (newline/colon/whitespace)
  local -a out
  out=()

  local vtype="${(Pt)var_name}"
  if [[ "$vtype" == array* ]]; then
    out=("${(@P)var_name}")
  else
    local raw="${(P)var_name}"
    if [[ -n "$raw" ]]; then
      if [[ "$raw" == *$'\n'* ]]; then
        out=("${(f)raw}")
      elif [[ "$raw" == *:* ]]; then
        out=("${(s.:.)raw}")
      elif [[ "$split_mode" == "token" ]]; then
        out=("${=raw}")
      else
        out=("$raw")
      fi
    fi
  fi

  local item
  reply=()
  for item in "${out[@]}"; do
    [[ -n "$item" ]] && reply+=("$item")
  done
}

_mc_install_main() {
  set -e

  if [[ -z "$ROOT" || -z "$APP_NAME" || -z "$BUNDLE_ID" || -z "$DEFAULT_APP" ]]; then
    echo "install-app.sh requires ROOT, APP_NAME, BUNDLE_ID, and DEFAULT_APP" >&2
    return 1
  fi

  APP="${APP:-$DEFAULT_APP}"
  local build_rel="build/release"
  local test_build_rel="build/test"
  BUILD="$ROOT/$build_rel"
  STAGED="$BUILD/$APP_NAME.app"
  IDENTITY="${SIGN_IDENTITY:-Davi Local Code Signing}"
  local lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

  local -a allowed_ids forbidden_ids forbidden_names icon_candidates smoke_args reply
  _mc_unpack_list ALLOWED_EXISTING_IDS token; allowed_ids=("${reply[@]}")
  _mc_unpack_list FORBIDDEN_IDS token; forbidden_ids=("${reply[@]}")
  _mc_unpack_list FORBIDDEN_APP_BASENAMES path; forbidden_names=("${reply[@]}")
  _mc_unpack_list ICON_CANDIDATES path; icon_candidates=("${reply[@]}")
  _mc_unpack_list SMOKE_ARGS token; smoke_args=("${reply[@]}")

  # Safety guard 1: never target forbidden app basenames or absolute paths (case-insensitive for APFS).
  local resolved_app="${APP:A}"
  local resolved_lower="${resolved_app:l}"
  local app_base_lower="${APP:t:l}"
  local resolved_base_lower="${resolved_app:t:l}"
  local fb fb_lower
  for fb in "${forbidden_names[@]}"; do
    fb_lower="${fb:l}"
    if [[ "$fb" == /* ]]; then
      if [[ "$resolved_lower" == "$fb_lower" ]]; then
        echo "Refusing to install over protected target $APP" >&2
        return 1
      fi
    else
      if [[ "$app_base_lower" == "$fb_lower" || "$resolved_base_lower" == "$fb_lower" || "$resolved_lower" == "/applications/$fb_lower" ]]; then
        echo "Refusing to install over protected app basename '$fb' ($APP)" >&2
        return 1
      fi
    fi
  done

  # Safety guard 2: only replace an existing bundle with an explicitly allowed bundle identifier.
  if [[ -e "$APP" ]]; then
    local existing_id
    existing_id=$(defaults read "$APP/Contents/Info" CFBundleIdentifier 2>/dev/null || true)

    local fid
    for fid in "${forbidden_ids[@]}"; do
      if [[ "$existing_id" == "$fid" ]]; then
        echo "$APP has forbidden bundle identifier '$existing_id' (refusing to overwrite)" >&2
        return 1
      fi
    done

    local ok=0
    if [[ -n "$existing_id" ]]; then
      if [[ "$existing_id" == "$BUNDLE_ID" ]]; then
        ok=1
      else
        local aid
        for aid in "${allowed_ids[@]}"; do
          if [[ "$existing_id" == "$aid" ]]; then
            ok=1
            break
          fi
        done
      fi
    fi
    if (( ! ok )); then
      echo "$APP has bundle identifier '$existing_id' (refusing to overwrite unrelated or official app)" >&2
      return 1
    fi
  fi

  # Optional local icon extraction at install time (never committed to the repo).
  ICON=""
  local candidate
  for candidate in "${icon_candidates[@]}"; do
    if [[ -f "$candidate" ]]; then
      mkdir -p "$BUILD"
      cp "$candidate" "$BUILD/app-icon.icns"
      ICON="$BUILD/app-icon.icns"
      break
    fi
  done

  # Signing certificate lookup with automatic fallback to ad-hoc signing.
  if [[ "$IDENTITY" != "-" ]]; then
    if ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$IDENTITY\""; then
      echo "Certificate \"$IDENTITY\" not found; falling back to ad-hoc signing (-)"
      IDENTITY="-"
    fi
  fi

  local jobs
  jobs=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)

  # Run full DAG check + self-tests in an isolated build directory before building release.
  mkdir -p "$ROOT/build"
  if ! make -C "$ROOT" -j"$jobs" "BUILD=$test_build_rel" "SIGN_IDENTITY=$IDENTITY" test >"$ROOT/build/test.log" 2>&1; then
    grep -E '(FAIL|DAG VIOLATION|error:)' "$ROOT/build/test.log" >&2 || tail -n 20 "$ROOT/build/test.log" >&2
    echo "make test failed (see $ROOT/build/test.log): aborting install" >&2
    return 1
  fi
  tail -n 2 "$ROOT/build/test.log"

  # Build stripped release bundle.
  rm -f "$BUILD/bundle.stamp"
  make -C "$ROOT" -j"$jobs" "BUILD=$build_rel" RELEASE=1 "SIGN_IDENTITY=$IDENTITY" "ICON=$ICON"
  codesign --verify --deep --strict "$STAGED"

  # Optional headless smoke run against the staged release binary before swapping.
  if (( ${#smoke_args[@]} > 0 )); then
    "$STAGED/Contents/MacOS/$APP_NAME" "${smoke_args[@]}" >/dev/null
  fi

  # Atomic swap via mv (never cp in-place, so the kernel code-signature cache stays valid).
  mkdir -p "${APP:h}"
  local replaced=0
  rm -rf "$BUILD/replaced.app"
  if [[ -e "$APP" ]]; then
    mv "$APP" "$BUILD/replaced.app"
    replaced=1
  fi
  if ! mv "$STAGED" "$APP"; then
    if (( replaced )); then mv "$BUILD/replaced.app" "$APP" || true; fi
    return 1
  fi
  rm -rf "$BUILD/replaced.app"

  "$lsregister" -f "$APP"

  # Optional legacy bundle cleanup (ONLY when its CFBundleIdentifier matches ours).
  if [[ -n "$LEGACY_APP" && "${LEGACY_APP:A:l}" != "${APP:A:l}" && -e "$LEGACY_APP" ]]; then
    local legacy_id
    legacy_id=$(defaults read "$LEGACY_APP/Contents/Info" CFBundleIdentifier 2>/dev/null || true)
    if [[ "$legacy_id" == "$BUNDLE_ID" ]]; then
      "$lsregister" -u "$LEGACY_APP" >/dev/null 2>&1 || true
      rm -rf "$LEGACY_APP"
    fi
  fi

  # Optional post-install hook (function name, POST_INSTALL_HOOK function, or shell command).
  if [[ -n "$POST_INSTALL_HOOK" ]]; then
    if typeset -f "$POST_INSTALL_HOOK" >/dev/null 2>&1; then
      "$POST_INSTALL_HOOK"
    else
      eval "$POST_INSTALL_HOOK"
    fi
  elif typeset -f POST_INSTALL_HOOK >/dev/null 2>&1; then
    POST_INSTALL_HOOK
  fi

  echo "Installed verified release at $APP"
}

_mc_install_main "$@"
