#!/usr/bin/env bash
# Builds AIOStreams' torrent and usenet engine (native/engine: its host crate behind C functions) for the
# iPhone and iPad app or the Apple TV app, and packs it as the xcframework the app links. The same crate,
# patches and Cargo.lock for both.
#
#   scripts/build-engine.sh ios     # build/AIOEngineFFI.xcframework
#   scripts/build-engine.sh tvos    # AIOStreamsTVOS/Packages/AIOEngine/AIOEngineFFI.xcframework
#
# Each for the device and the simulator, or ENGINE_TARGETS alone, such as the device only:
#   ENGINE_TARGETS=aarch64-apple-ios scripts/build-engine.sh ios
#
# Needs macOS with Xcode and rustup. The Rust release is native/engine/rust-toolchain.toml's; iOS and tvOS are
# tier 2 targets there, with a prebuilt standard library.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
crate="$here/native/engine"
# The apps' own floor, for rustc and for the C that ring and others compile (cc reads it too), so the linker
# doesn't warn about objects built for a newer system.
case "${1:-}" in
  ios)
    out="$here/build/AIOEngineFFI.xcframework"
    all="aarch64-apple-ios aarch64-apple-ios-sim"
    export IPHONEOS_DEPLOYMENT_TARGET=17.4
    ;;
  tvos)
    out="$here/AIOStreamsTVOS/Packages/AIOEngine/AIOEngineFFI.xcframework"
    all="aarch64-apple-tvos aarch64-apple-tvos-sim"
    export TVOS_DEPLOYMENT_TARGET=17.4
    ;;
  *)
    echo "usage: $0 ios|tvos" >&2
    exit 2
    ;;
esac
read -r -a targets <<< "${ENGINE_TARGETS:-$all}"

if ! command -v rustup >/dev/null 2>&1; then
  echo "The engine needs rustup (https://rustup.rs)" >&2
  exit 1
fi

# The engine at pins.env's release (Cargo.toml takes host from here), with native/engine/patches applied where
# there are any: none now, as upstream's v1.3.0 has the one there was. The commit is checked, so a tag moved upstream fails the build. A checkout already at this commit with these
# patches is kept: Cargo rebuilds a path crate whose files are newer, so a fresh one each build would rebuild
# the whole engine.
engine_tag="$(sed -n 's/^ENGINE_TAG=//p' "$here/pins.env")"
engine_commit="$(sed -n 's/^ENGINE_COMMIT=//p' "$here/pins.env")"
vendor="$crate/vendor/engine"
patches=()
for patch in "$crate"/patches/*.patch; do
  if [ -e "$patch" ]; then patches+=("$patch"); fi
done
# The ${patches[@]+...} form is for macOS's own bash 3.2, where an empty array counts as unset. With no patches
# cat reads the /dev/null.
stamp="$engine_commit $(cat ${patches[@]+"${patches[@]}"} /dev/null | git hash-object --stdin)"
if [ "$(cat "$vendor/.aio-checkout" 2>/dev/null)" != "$stamp" ]; then
  rm -rf "$vendor"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$engine_tag" \
    https://github.com/AIOStreams/engine.git "$vendor"
  got="$(git -C "$vendor" rev-parse HEAD)"
  if [ "$got" != "$engine_commit" ]; then
    echo "The engine's $engine_tag is $got, not $engine_commit" >&2
    exit 1
  fi
  for patch in ${patches[@]+"${patches[@]}"}; do
    git -C "$vendor" apply --whitespace=nowarn "$patch"
    echo "Applied $(basename "$patch")"
  done
  echo "$stamp" > "$vendor/.aio-checkout"
else
  echo "The engine's checkout is already $engine_tag with ${#patches[@]} patches"
fi

cd "$crate"
# Newer rustup no longer installs a pinned toolchain on first use, and a toolchain installed before
# gets the targets' standard library added here.
channel="$(sed -n 's/^channel *= *"\(.*\)"/\1/p' rust-toolchain.toml)"
rustup toolchain install "$channel" --profile minimal
rustup target add --toolchain "$channel" "${targets[@]}"
cargo --version

libraries=()
for target in "${targets[@]}"; do
  # Cargo ignores the engine's own lockfile, so ours holds every crate under it; --locked fails rather than
  # change it.
  cargo build --release --locked --target "$target"
  lib="$crate/target/$target/release/libaio_engine.a"
  ls -lh "$lib"
  # The header and module map sit in include/AIOEngineFFI/, not at the top: Xcode copies every static
  # xcframework's headers into one include/ folder, where LibDovi's module.modulemap already is
  # ("Multiple commands produce .../include/module.modulemap"). Clang finds a module's map in a
  # subfolder named for it.
  libraries+=(-library "$lib" -headers "$crate/include")
done

rm -rf "$out"
mkdir -p "$(dirname "$out")"
xcodebuild -create-xcframework "${libraries[@]}" -output "$out"
echo "Built $1's $(basename "$out") with engine $engine_tag and ${#patches[@]} patches for ${targets[*]}"
