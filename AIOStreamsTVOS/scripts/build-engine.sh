#!/usr/bin/env bash
# Builds AIOStreams' torrent and usenet engine into Packages/AIOEngine/AIOEngineFFI.xcframework, which the app
# links: the repository's native/engine, which the iPhone and iPad app is built with too, through its script.
#
#   bash scripts/build-engine.sh                                     # the Apple TV and the simulator
#   ENGINE_TARGETS=aarch64-apple-tvos bash scripts/build-engine.sh   # the Apple TV only, as CI builds
set -euo pipefail

exec bash "$(cd "$(dirname "$0")/../.." && pwd)/scripts/build-engine.sh" tvos
