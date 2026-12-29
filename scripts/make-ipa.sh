#!/usr/bin/env bash
# Builds the iPhone and iPad app's unsigned IPA on macOS, for signing at install time:
#   build/AIOStreams.ipa   (AltStore, SideStore, Sideloadly, or your own certificate)
#
#   scripts/make-ipa.sh
#   HEIGHT_CHANNELS=off scripts/make-ipa.sh   # without TrueHD Atmos and DTS:X height channels
#
# The Apple TV app is AIOStreamsTVOS/, built by its own steps (.github/workflows/build-ipa.yml).
#
# The version comes from the release tags: v0.2.7 on the commit built makes 0.2.7, and a commit
# after it builds as 0.2.7 too, told apart by its build number, which is the commit count (it only
# rises along main, and a rerun or a local build of the same commit gets the same one). APP_VERSION
# and BUILD_NUMBER override them; RELEASE_TAG, set by the workflow for a tag build, names the
# version where two tags share a commit. A shallow clone has no count, so it needs BUILD_NUMBER.
#
# Height channels are on unless turned off. AetherEngine notes they may be subject to third-party
# patent licensing. Dolby Vision FEL (curve fold) is in both.
#
# Needs Xcode 27 (AetherEngine's supported toolchain; 26.3 is best effort) and XcodeGen.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"

# The release this commit is, else the last one it follows.
if [ -z "${APP_VERSION:-}" ] && [ -n "${RELEASE_TAG:-}" ]; then
  APP_VERSION="${RELEASE_TAG#v}"
fi
if [ -z "${APP_VERSION:-}" ]; then
  tag=$(git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null \
    || git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)
  APP_VERSION="${tag#v}"
fi
if [ -z "${BUILD_NUMBER:-}" ]; then
  if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    echo "a shallow clone can't count its commits: fetch the full history or set BUILD_NUMBER" >&2
    exit 1
  fi
  BUILD_NUMBER=$(git rev-list --count HEAD)
fi
# What CFBundleShortVersionString and CFBundleVersion take: up to three numbers with dots.
for value in "$APP_VERSION" "$BUILD_NUMBER"; do
  [[ "$value" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || { echo "not a bundle version: '$value' (no v* tag found? set APP_VERSION)" >&2; exit 1; }
done
echo "version $APP_VERSION ($BUILD_NUMBER)"
mkdir -p build
echo "$APP_VERSION" > build/version.txt

# The engine package to build with: the same module, with or without height channels.
if [ "${HEIGHT_CHANNELS:-on}" = on ]; then
  engine=AetherEngineHeights
  echo "building with height channels"
else
  engine=AetherEngineFeatures
fi
# The renderer the page is drawn with (pins.env).
scripts/fetch-renderer.sh
sed "s#path: Packages/AetherEngineFeatures#path: Packages/$engine#" project.yml > project.gen.yml
# Siri's play action (SiriPlay.swift) needs iOS 27.3's SDK; without it, the app builds without the action. Its
# framework is linked weakly, as iOS before 27 hasn't got it.
sdk=$(xcrun --sdk iphoneos --show-sdk-version)
siri_play=off
if [ "$(printf '%s\n27.3\n' "$sdk" | sort -V | head -1)" = 27.3 ]; then
  siri_play=on
  sed -i '' -e 's#SWIFT_ACTIVE_COMPILATION_CONDITIONS: .*#SWIFT_ACTIVE_COMPILATION_CONDITIONS: $(inherited) SIRI_VIDEO#' \
    -e 's#OTHER_LDFLAGS: .*#OTHER_LDFLAGS: $(inherited) -weak_framework MediaIntents#' project.gen.yml
fi
echo "iOS $sdk SDK, Siri's play action $siri_play"
xcodegen generate --spec project.gen.yml
rm -f project.gen.yml
derived="$here/build/DerivedData"

build() {
  local scheme="$1" platform="$2" products="$3" ipa="$4"
  xcodebuild build \
    -project AIOStreams.xcodeproj \
    -scheme "$scheme" \
    -configuration Release \
    -destination "generic/platform=$platform" \
    -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    MARKETING_VERSION="$APP_VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER"

  local app="$derived/Build/Products/$products/$scheme.app"
  [ -d "$app" ] || { echo "no app at $app" >&2; exit 1; }
  # The packaged app must say the version it's released as.
  local plist="$app/Info.plist" short number
  short=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$plist")
  number=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$plist")
  if [ "$short" != "$APP_VERSION" ] || [ "$number" != "$BUILD_NUMBER" ]; then
    echo "$scheme.app says $short ($number), expected $APP_VERSION ($BUILD_NUMBER)" >&2
    exit 1
  fi
  # Siri and the Shortcuts app know the app's actions by this, which a build can leave out without an error.
  [ -d "$app/Metadata.appintents" ] || { echo "$scheme.app has no Metadata.appintents" >&2; exit 1; }
  if [ "$siri_play" = on ]; then
    grep -q PlayInAppIntent "$app/Metadata.appintents"/*.actionsdata || { echo "Siri's play action isn't in $scheme.app" >&2; exit 1; }
    # Linked strongly, the app would close as it opens on iOS before 27.
    otool -l "$app/$scheme" | grep -B2 MediaIntents.framework | grep -q LC_LOAD_WEAK_DYLIB \
      || { echo "$scheme.app needs MediaIntents, which iOS before 27 hasn't got" >&2; exit 1; }
  fi
  local staging="$here/build/ipa-$scheme"
  rm -rf "$staging" "$here/build/$ipa"
  mkdir -p "$staging/Payload"
  cp -R "$app" "$staging/Payload/"
  # iOS checks every bundle's MinimumOSVersion as the app installs. The engine's prebuilt FFmpeg
  # frameworks can say a newer one than their binaries need (on tvOS they said 26.0): one newer
  # than the app's own takes the app's, as the Apple TV app's pack step does.
  local min need framework
  min=$(/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "$plist")
  for framework in "$staging/Payload/$scheme.app"/Frameworks/*.framework; do
    [ -f "$framework/Info.plist" ] || continue
    need=$(/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "$framework/Info.plist" 2>/dev/null || echo 0)
    if [ "$(printf '%s\n%s\n' "$need" "$min" | sort -V | tail -1)" != "$min" ]; then
      echo "$(basename "$framework") said iOS $need; given the app's $min"
      chmod u+w "$framework/Info.plist"
      /usr/libexec/PlistBuddy -c "Set :MinimumOSVersion $min" "$framework/Info.plist"
    fi
  done
  # The engine's frameworks arrive read-only, and signers that rewrite binaries in place (zsign,
  # used by FlareStore and others) cannot open a read-only file: give the owner write access.
  chmod -R u+w "$staging/Payload"
  (cd "$staging" && zip -qry "$here/build/$ipa" Payload)
  echo "built $here/build/$ipa"
}

[ -f AIOStreams/Resources/web/index.html ] || scripts/build-web.sh
build AIOStreams iOS Release-iphoneos AIOStreams.ipa
