#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
RELEASE_VERSION="${RELEASE_VERSION:-$VERSION}"
REL_DIR="$ROOT_DIR/build/release-v${RELEASE_VERSION}"

if [ -f "$ROOT_DIR/.env.local" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$ROOT_DIR/.env.local"
  set +a
fi

for required in \
  "$ROOT_DIR/build/OpenUU.app" \
  "$ROOT_DIR/build/OpenUU-x86_64.app" \
  "$ROOT_DIR/build/OpenUU-Android.apk" \
  "$ROOT_DIR/build/OpenUUMobile-iOS.app"
do
  if [ ! -e "$required" ]; then
    echo "ERROR: Missing build output: $required" >&2
    echo "Run build-macos.sh, ANDROID_ABIS=arm64-v8a build-android.sh, and build-ios.sh first." >&2
    exit 1
  fi
done

rm -rf "$REL_DIR"
mkdir -p "$REL_DIR"

WORK_STAGE="$(mktemp -d "/tmp/openuu-release-stage.XXXXXX")"
trap 'rm -rf "$WORK_STAGE"' EXIT

prepare_signed_macos_app() {
  local ARCH="$1"
  local SRC_APP="$2"
  local DST_APP="$3"

  local CS_INFO
  CS_INFO="$(codesign -dvvv "$SRC_APP" 2>&1 || true)"

  if printf '%s\n' "$CS_INFO" | grep -q '^Authority=Developer ID Application:' \
    && printf '%s\n' "$CS_INFO" | grep -q 'flags=.*(runtime)'; then
    ditto "$SRC_APP" "$DST_APP"
  else
    local LOCAL_DEV_ID="${OPENUU_CODESIGN_IDENTITY:-}"
    if [[ "$LOCAL_DEV_ID" != "Developer ID Application:"* ]]; then
      LOCAL_DEV_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1 || true)"
    fi

    if [ -n "$LOCAL_DEV_ID" ]; then
      echo "    -> Signing ${ARCH} with local certificate: $LOCAL_DEV_ID"
      ditto "$SRC_APP" "$DST_APP"
      codesign --force --deep --options runtime --timestamp --sign "$LOCAL_DEV_ID" "$DST_APP"
      if [ "${OPENUU_MACOS_NOTARIZE:-0}" = "1" ]; then
        if [ -z "${OPENUU_NOTARY_PROFILE:-}" ]; then
          echo "ERROR: OPENUU_MACOS_NOTARIZE=1 with local Developer ID requires OPENUU_NOTARY_PROFILE in .env.local." >&2
          exit 1
        fi
        local ZIP_PATH="$WORK_STAGE/OpenUU-${ARCH}-notary.zip"
        ditto -c -k --keepParent "$DST_APP" "$ZIP_PATH"
        xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$OPENUU_NOTARY_PROFILE" --wait
        xcrun stapler staple "$DST_APP"
        xcrun stapler validate "$DST_APP"
      fi
    elif [ -n "${APPLE_TEAM_ID:-}" ]; then
      echo "    -> Signing ${ARCH} with Xcode cloud-managed Developer ID (team ${APPLE_TEAM_ID})..."
      local ARCH_WORK="$WORK_STAGE/xcode-${ARCH}"
      local ARCHIVE="$ARCH_WORK/OpenUU-macOS-${ARCH}.xcarchive"
      mkdir -p "$ARCHIVE/Products/Applications"
      ditto "$SRC_APP" "$ARCHIVE/Products/Applications/OpenUU.app"

      local STAGE_SIGN
      STAGE_SIGN="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n 1 || true)"
      if [ -z "$STAGE_SIGN" ]; then STAGE_SIGN="-"; fi
      codesign --force --deep --options runtime --timestamp --sign "$STAGE_SIGN" "$ARCHIVE/Products/Applications/OpenUU.app"

      local BUNDLE_ID SHORT_VER BUILD_VER NOW_ISO
      BUNDLE_ID="$(defaults read "$SRC_APP/Contents/Info.plist" CFBundleIdentifier)"
      SHORT_VER="$(defaults read "$SRC_APP/Contents/Info.plist" CFBundleShortVersionString)"
      BUILD_VER="$(defaults read "$SRC_APP/Contents/Info.plist" CFBundleVersion)"
      NOW_ISO="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

      cat > "$ARCHIVE/Info.plist" << PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>ApplicationProperties</key>
	<dict>
		<key>ApplicationPath</key>
		<string>Applications/OpenUU.app</string>
		<key>Architectures</key>
		<array>
			<string>${ARCH}</string>
		</array>
		<key>CFBundleIdentifier</key>
		<string>${BUNDLE_ID}</string>
		<key>CFBundleShortVersionString</key>
		<string>${SHORT_VER}</string>
		<key>CFBundleVersion</key>
		<string>${BUILD_VER}</string>
		<key>Team</key>
		<string>${APPLE_TEAM_ID}</string>
	</dict>
	<key>ArchiveVersion</key>
	<integer>2</integer>
	<key>CreationDate</key>
	<date>${NOW_ISO}</date>
	<key>Name</key>
	<string>OpenUU</string>
	<key>SchemeName</key>
	<string>OpenUU</string>
</dict>
</plist>
PLISTEOF

      if [ "${OPENUU_MACOS_NOTARIZE:-0}" = "1" ]; then
        cat > "$ARCH_WORK/upload.plist" << UPEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key>
	<string>upload</string>
	<key>method</key>
	<string>developer-id</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${APPLE_TEAM_ID}</string>
</dict>
</plist>
UPEOF
        echo "    -> Submitting ${ARCH} to Apple Notary Service..."
        xcodebuild -exportArchive \
          -archivePath "$ARCHIVE" \
          -exportOptionsPlist "$ARCH_WORK/upload.plist" \
          -exportPath "$ARCH_WORK/upload" \
          -allowProvisioningUpdates >/dev/null

        local EXPORTED=0
        for _ in $(seq 1 60); do
          rm -rf "$ARCH_WORK/notarized"
          local EXP_OUT
          if EXP_OUT="$(xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$ARCH_WORK/notarized" 2>&1)"; then
            EXPORTED=1
            break
          fi
          if printf '%s\n' "$EXP_OUT" | grep -qi "Rejected"; then
            echo "ERROR: Apple Notarization rejected ${ARCH} build:" >&2
            find "$ARCHIVE/Submissions" -name "notarization-log.json" -exec cat {} + >&2 || true
            exit 1
          fi
          sleep 15
        done
        if [ "$EXPORTED" -ne 1 ]; then
          echo "ERROR: Timed out waiting for Apple Notarization of ${ARCH}." >&2
          exit 1
        fi
        ditto "$ARCH_WORK/notarized/OpenUU.app" "$DST_APP"
        xcrun stapler validate "$DST_APP"
        spctl -a -vv "$DST_APP"
      else
        cat > "$ARCH_WORK/export.plist" << EXPEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key>
	<string>export</string>
	<key>method</key>
	<string>developer-id</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${APPLE_TEAM_ID}</string>
</dict>
</plist>
EXPEOF
        xcodebuild -exportArchive \
          -archivePath "$ARCHIVE" \
          -exportOptionsPlist "$ARCH_WORK/export.plist" \
          -exportPath "$ARCH_WORK/export" \
          -allowProvisioningUpdates >/dev/null
        ditto "$ARCH_WORK/export/OpenUU.app" "$DST_APP"
      fi
    elif [ "${OPENUU_ALLOW_UNSIGNED_RELEASE:-0}" = "1" ]; then
      echo "    -> WARNING: OPENUU_ALLOW_UNSIGNED_RELEASE=1 set; copying ${ARCH} without Developer ID re-signing." >&2
      ditto "$SRC_APP" "$DST_APP"
    else
      echo "ERROR: Release macOS app (${ARCH}) is not signed with a Developer ID Application certificate." >&2
      echo "Set APPLE_TEAM_ID in .env.local (or install a Developer ID Application certificate in Keychain)." >&2
      echo "For local-only unsigned testing, pass OPENUU_ALLOW_UNSIGNED_RELEASE=1." >&2
      exit 1
    fi
  fi

  # Guardrail: never ship a release DMG signed with a personal Apple Development certificate.
  if [ "${OPENUU_ALLOW_UNSIGNED_RELEASE:-0}" != "1" ]; then
    codesign --verify --deep --strict "$DST_APP"
    local FINAL_CS
    FINAL_CS="$(codesign -dvvv "$DST_APP" 2>&1)"
    if printf '%s\n' "$FINAL_CS" | grep -q '^Authority=Apple Development:'; then
      echo "ERROR: Refusing to package ${ARCH} signed with a personal Apple Development certificate." >&2
      exit 1
    fi
    if ! printf '%s\n' "$FINAL_CS" | grep -q '^Authority=Developer ID Application:'; then
      echo "ERROR: Refusing to package ${ARCH} without a Developer ID Application signature." >&2
      exit 1
    fi
    if ! printf '%s\n' "$FINAL_CS" | grep -q 'flags=.*(runtime)'; then
      echo "ERROR: Refusing to package ${ARCH} without Hardened Runtime enabled." >&2
      exit 1
    fi
    echo "    -> Verified $(printf '%s\n' "$FINAL_CS" | grep -m1 '^Authority=Developer ID Application:')"
  fi
}

echo "==> 1/5 Packaging OpenUU-v${RELEASE_VERSION}-macOS-arm64.dmg ..."
DMG_STAGE="$WORK_STAGE/dmg-arm64"
mkdir -p "$DMG_STAGE"
prepare_signed_macos_app "arm64" "$ROOT_DIR/build/OpenUU.app" "$DMG_STAGE/OpenUU.app"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create \
  -volname "OpenUU v${RELEASE_VERSION}" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  "$REL_DIR/OpenUU-v${RELEASE_VERSION}-macOS-arm64.dmg"

echo "==> 2/5 Packaging OpenUU-v${RELEASE_VERSION}-macOS-x86_64.dmg ..."
DMG_STAGE="$WORK_STAGE/dmg-x86_64"
mkdir -p "$DMG_STAGE"
prepare_signed_macos_app "x86_64" "$ROOT_DIR/build/OpenUU-x86_64.app" "$DMG_STAGE/OpenUU.app"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create \
  -volname "OpenUU v${RELEASE_VERSION} (Intel)" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  "$REL_DIR/OpenUU-v${RELEASE_VERSION}-macOS-x86_64.dmg"

# Ship each helper separately, only when its digest is pinned by the matching app.
for arch in arm64 x86_64; do
  app="$ROOT_DIR/build/OpenUU.app"
  if [ "$arch" = x86_64 ]; then app="$ROOT_DIR/build/OpenUU-x86_64.app"; fi
  manifest="$app/Contents/Resources/tailscale.json"
  if [ -f "$manifest" ]; then
    helper="$ROOT_DIR/build/plugins/OpenUU-Tailscale-$arch"
    asset="OpenUU-v${RELEASE_VERSION}-Tailscale-$arch"
    codesign --verify --strict "$helper"
    lipo -verify_arch "$arch" "$helper"
    python3 - "$manifest" "$helper" "$asset" <<'PYHELPER'
import hashlib, json, pathlib, sys
manifest, binary, name = sys.argv[1:]
meta = json.loads(pathlib.Path(manifest).read_text())
if hashlib.sha256(pathlib.Path(binary).read_bytes()).hexdigest() != meta["sha256"]:
    sys.exit("Plugin digest mismatch")
if meta["url"] and not meta["url"].endswith("/" + name):
    sys.exit("Plugin download name mismatch")
PYHELPER
    cp "$helper" "$REL_DIR/$asset"
    cp "$app/Contents/Resources/Tailscale-Notices.txt" "$REL_DIR/$asset-notices.txt"
  fi
done

echo "==> 3/5 Copying OpenUU-v${RELEASE_VERSION}-Android-arm64.apk ..."
cp "$ROOT_DIR/build/OpenUU-Android.apk" "$REL_DIR/OpenUU-v${RELEASE_VERSION}-Android-arm64.apk"

echo "==> 4/5 Packaging OpenUU-v${RELEASE_VERSION}-iOS-unsigned.ipa ..."
IPA_STAGE="$(mktemp -d "/tmp/openuu-ipa-stage.XXXXXX")"
mkdir -p "$IPA_STAGE/Payload"
ditto "$ROOT_DIR/build/OpenUUMobile-iOS.app" "$IPA_STAGE/Payload/OpenUUMobile.app"
(
  cd "$IPA_STAGE"
  ditto -c -k --sequesterRsrc --keepParent "Payload" "$REL_DIR/OpenUU-v${RELEASE_VERSION}-iOS-unsigned.ipa"
)
rm -rf "$IPA_STAGE"

# Windows CI emits the optional helper alongside the installer, never inside it.
for suffix in .exe -notices.txt; do
  plugin="OpenUU-Tailscale-win-x64$suffix"
  if [ -f "$ROOT_DIR/build/$plugin" ]; then
    cp "$ROOT_DIR/build/$plugin" "$REL_DIR/OpenUU-v${RELEASE_VERSION}-Tailscale-win-x64$suffix"
  fi
done

if [ -f "$ROOT_DIR/build/OpenUU-Windows-x64-Setup.exe" ]; then
  echo "==> Including OpenUU-v${RELEASE_VERSION}-Windows-x64-Setup.exe ..."
  cp "$ROOT_DIR/build/OpenUU-Windows-x64-Setup.exe" "$REL_DIR/OpenUU-v${RELEASE_VERSION}-Windows-x64-Setup.exe"
fi

if [ -f "$ROOT_DIR/build/OpenUU-Windows-x64.zip" ]; then
  echo "==> Including OpenUU-v${RELEASE_VERSION}-Windows-x64.zip ..."
  cp "$ROOT_DIR/build/OpenUU-Windows-x64.zip" "$REL_DIR/OpenUU-v${RELEASE_VERSION}-Windows-x64.zip"
fi

# Include native Linux packages (.deb, portable .tar.gz, .AppImage) for amd64/x86_64 and arm64
LINUX_DIR="$ROOT_DIR/build/linux"
if [ -d "$LINUX_DIR" ]; then
  for suffix in \
    "Linux-amd64.deb" \
    "Linux-arm64.deb" \
    "Linux-x86_64.tar.gz" \
    "Linux-arm64.tar.gz" \
    "Linux-x86_64.AppImage" \
    "Linux-arm64.AppImage"
  do
    exact_cand="$LINUX_DIR/OpenUU-v${RELEASE_VERSION}-${suffix}"
    canon_cand="$LINUX_DIR/OpenUU-${suffix}"
    if [ -f "$exact_cand" ]; then
      echo "==> Including OpenUU-v${RELEASE_VERSION}-${suffix} ..."
      cp "$exact_cand" "$REL_DIR/OpenUU-v${RELEASE_VERSION}-${suffix}"
    elif [ -f "$canon_cand" ]; then
      echo "==> Including OpenUU-v${RELEASE_VERSION}-${suffix} (from OpenUU-${suffix}) ..."
      cp "$canon_cand" "$REL_DIR/OpenUU-v${RELEASE_VERSION}-${suffix}"
    fi
  done
fi

if [ -f "$ROOT_DIR/deploy/cloudflare-worker/public/web/pkg/openuu_web_bg.wasm" ]; then
  echo "==> Packaging OpenUU-v${RELEASE_VERSION}-Web-Client.zip (Static Web Client)..."
  WEB_STAGE="$(mktemp -d "/tmp/openuu-web-stage.XXXXXX")"
  mkdir -p "$WEB_STAGE/web" "$WEB_STAGE/assets"
  ditto "$ROOT_DIR/deploy/cloudflare-worker/public/web" "$WEB_STAGE/web"
  ditto "$ROOT_DIR/deploy/cloudflare-worker/public/assets" "$WEB_STAGE/assets"
  cp "$ROOT_DIR/deploy/cloudflare-worker/public/favicon.png" "$WEB_STAGE/favicon.png"
  if [ -f "$ROOT_DIR/deploy/cloudflare-worker/public/favicon.ico" ]; then
    cp "$ROOT_DIR/deploy/cloudflare-worker/public/favicon.ico" "$WEB_STAGE/favicon.ico"
  fi
  cat > "$WEB_STAGE/README.txt" << WEBEOF
OpenUU Web Client (Static Bundle — v${RELEASE_VERSION})
=============================================

Quick local preview (no npm/build tools required):
  python3 -m http.server 8080 --bind 127.0.0.1
Then open:
  http://127.0.0.1:8080/web/

Deploy on any static host (Cloudflare Workers/Pages, GitHub Pages, Nginx, Caddy):
  Serve this folder as the web root and visit /web/ over HTTPS.
  In Chrome / Edge, click "Install Desktop App" in the top bar for clean
  address-bar-free pop-out independent windows (PWA standalone mode).

Note:
  For zero-relay WebRTC P2P direct upgrade, upgrade the remote OpenUU Host to
  v${RELEASE_VERSION} or newer. Older Hosts still work over iroh-relay.
WEBEOF
  (
    cd "$WEB_STAGE"
    zip -rq "$REL_DIR/OpenUU-v${RELEASE_VERSION}-Web-Client.zip" .
  )
  rm -rf "$WEB_STAGE"
fi

echo "==> 5/5 Generating SHA256SUMS.txt ..."
(
  cd "$REL_DIR"
  shasum -a 256 OpenUU-v${RELEASE_VERSION}-* > SHA256SUMS.txt
  cat SHA256SUMS.txt
)

ls -lh "$REL_DIR"
echo "==> Release artifacts ready in $REL_DIR"
echo "==> Reminder: publish CHANGELOG.md & GitHub Release notes in BOTH English and Simplified Chinese (see AGENTS.md)."
