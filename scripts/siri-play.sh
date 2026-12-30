#!/usr/bin/env bash
# Turns Siri's play action (Shared/SiriPlay.swift) on in an app's XcodeGen spec where the SDK has the video actions,
# 27.3's or later; without them, the app builds without it. Its framework is linked weakly, as systems before 27
# haven't got it.
#
#   scripts/siri-play.sh spec <project.gen.yml> <iphoneos|appletvos>   # says on or off
#   scripts/siri-play.sh check <the .app>                              # the built app has it, and still opens on those
set -euo pipefail

case "$1" in
  spec)
    sdk=$(xcrun --sdk "$3" --show-sdk-version)
    if [ "$(printf '%s\n27.3\n' "$sdk" | sort -V | head -1)" = 27.3 ]; then
      sed -i.bak -e 's#SWIFT_ACTIVE_COMPILATION_CONDITIONS: \$(inherited)$#& SIRI_VIDEO#' \
        -e 's#OTHER_LDFLAGS: \$(inherited)$#& -weak_framework MediaIntents#' "$2"
      rm -f "$2.bak"
      grep -q SIRI_VIDEO "$2" && grep -q MediaIntents "$2" || { echo "$2 has no place for Siri's play action" >&2; exit 1; }
      echo on
    else
      echo off
    fi
    ;;
  check)
    app="$2"
    grep -q PlayInAppIntent "$app/Metadata.appintents"/*.actionsdata || { echo "Siri's play action isn't in $app" >&2; exit 1; }
    # Linked strongly, the app would close as it opens on systems before 27.
    otool -l "$app/$(basename "$app" .app)" | grep -B2 MediaIntents.framework | grep -q LC_LOAD_WEAK_DYLIB \
      || { echo "$app needs MediaIntents, which systems before 27 haven't got" >&2; exit 1; }
    ;;
  *) echo "spec or check" >&2; exit 1 ;;
esac
