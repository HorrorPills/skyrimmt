#!/bin/bash
# Wine's macOS audio driver (winecoreaudio.so, LGPL-2.1-or-later) built from Wine 10.0 plus, in this order:
#  - tools/winecoreaudio/loopback.patch: WASAPI loopback capture backed by Core Audio process taps (macOS 14.2+), which
#    Steam Remote Play needs to record the game's sound (issue #34). Without it, Wine's driver refuses loopback with
#    E_NOTIMPL.
#  - tools/winecoreaudio/qpc-overflow.patch: Wine's own fix for the audio timestamps (commit 5a66c3e86945, newer than
#    Wine 11.0). Wine 10.0 converts them with a multiplication that overflows once the Mac has been up for ~25.6 hours:
#    from then on they are wrong, and negative in every other 25.6-hour stretch. Steam drops audio stamped with a
#    negative time, so the stream is silent then (issue #38).
# Same unix call interface as the runtime's Wine 10.0 and the same macOS 10.15 deployment target; on macOS older than
# 14.2 the driver behaves as before apart from the timestamp fix.
# Output: build/winecoreaudio/winecoreaudio-<id>.tar.gz for the release (scripts/winecoreaudio.sh installs it), holding
# x86_64-unix/winecoreaudio.so and the patches (the driver's source is Wine 10.0 + those patches).
# Needs Xcode, mingw-w64 and bison 3 or newer (Homebrew: brew install mingw-w64 bison). Developer tool: end users get
# the prebuilt archive.
#   tools/winecoreaudio/build.sh [--src <wine checkout>]
. "$(dirname "$0")/../../scripts/_env.sh"   # before strict mode: _env.sh tolerates missing optional files
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"   # this script (hashed into the build id)
REPO=https://github.com/wine-mirror/wine.git
TAG=wine-10.0
COMMIT=b073859675060c9211fcbccfd90e4e87520dc2c2   # "Release 10.0."
PATCHES=(loopback.patch qpc-overflow.patch)   # in tools/winecoreaudio, applied in this order
PATCH_FILES=("${PATCHES[@]/#/$SKYRIMMT_ROOT/tools/winecoreaudio/}")
SRC="$SKYRIM_HOME/cache/wine-src"; [ "${1:-}" = --src ] && SRC=$2
BUILD="$SRC.build"
OUT="${SKYRIMMT_TOOL_OUT:-$SKYRIMMT_ROOT/build/winecoreaudio}"
BISON=${BISON:-$(ls /opt/homebrew/opt/bison/bin/bison /usr/local/opt/bison/bin/bison 2>/dev/null | head -1 || true)}
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

command -v x86_64-w64-mingw32-gcc >/dev/null || { echo "mingw-w64 missing (brew install mingw-w64)"; exit 1; }
[ -x "${BISON:-}" ] && [[ $("$BISON" --version) =~ \ ([3-9]|[1-9][0-9])\. ]] ||
  { echo "bison 3 or newer missing (brew install bison; macOS ships 2.3)"; exit 1; }
if [ ! -d "$SRC/.git" ]; then
  git clone -q --depth 1 --branch "$TAG" "$REPO" "$SRC"
fi
cd "$SRC"
[ "$(git rev-parse HEAD)" = "$COMMIT" ] || { echo "$SRC is not at $TAG ($COMMIT)"; exit 1; }
scratch=$(mktemp -d); trap 'rm -rf "$scratch"' EXIT
# the source the patches give, in a scratch index: a clean checkout gets them, a patched one must already match it
export GIT_INDEX_FILE="$scratch/index"; git read-tree HEAD
for f in "${PATCH_FILES[@]}"; do git apply --cached "$f" || { echo "$(basename "$f") does not apply to $TAG"; exit 1; }; done
want=$(git diff --cached HEAD); unset GIT_INDEX_FILE
if git diff --quiet HEAD; then
  for f in "${PATCH_FILES[@]}"; do git apply --index "$f"; done   # --index: they add files, which the check compares
elif [ "$(git diff HEAD)" != "$want" ]; then
  echo "$SRC has changes other than the patches: clean it (git reset --hard && git clean -fd)"; exit 1
fi

# x86_64 like the runtime (it runs under Rosetta). Under arch -x86_64, plain gcc/cc still compile for arm64 here,
# so the compiler gets the target explicitly. Only the driver and what it needs (Wine's tools, generated headers).
mkdir -p "$BUILD"; cd "$BUILD"
if [ ! -f Makefile ]; then
  arch -x86_64 /bin/sh "$SRC/configure" --enable-archs=x86_64 CC="clang -arch x86_64" CXX="clang++ -arch x86_64" \
    BISON="$BISON" --without-x --without-freetype --without-gstreamer --without-sdl --without-vulkan --without-opencl \
    --without-gnutls --without-usb --without-v4l2 --without-pcap --without-cups --without-dbus --without-krb5 \
    --without-netapi --without-gphoto --without-sane --without-inotify --without-capi --without-ffmpeg \
    > configure.log 2>&1 || { tail -20 configure.log; rm -f Makefile; echo "configure failed ($BUILD/configure.log)"; exit 1; }
fi
SO=dlls/winecoreaudio.drv/winecoreaudio.so
rm -f dlls/winecoreaudio.drv/*.o "$SO"   # always relinked with the deployment target below
MACOSX_DEPLOYMENT_TARGET=10.15 arch -x86_64 make -j"$(sysctl -n hw.ncpu)" "$SO" > make.log 2>&1 ||
  { grep -E 'error' make.log | head -20; echo "build failed ($BUILD/make.log)"; exit 1; }
# (no "| grep -q" under pipefail: grep quitting early fails the pipeline)
[[ $(otool -l "$SO") == *"minos 10.15"* ]] || { echo "unexpected deployment target"; exit 1; }
# the tap API is macOS 14.2+: weakly linked, so the driver still loads (without loopback) on older macOS
[[ $(nm -m "$SO") == *"weak external _AudioHardwareCreateProcessTap"* ]] || { echo "process tap API not weakly linked"; exit 1; }

tmp="$OUT/stage"; rm -rf "$tmp"; mkdir -p "$tmp/x86_64-unix"
cp "$SO" "$tmp/x86_64-unix/"; codesign -f -s - "$tmp/x86_64-unix/winecoreaudio.so" >/dev/null 2>&1
# the audio fixes patch this file too: they must find their instructions in this build (otherwise: update their offsets)
home="$scratch/home"; mkdir -p "$home/wine/lib/wine/x86_64-unix"
cp "$tmp/x86_64-unix/winecoreaudio.so" "$home/wine/lib/wine/x86_64-unix/"
for p in rate period; do
  st=$(SKYRIM_HOME="$home" /bin/bash "$SKYRIMMT_ROOT/tools/wine-patches/coreaudio_$p.sh" status)
  [ "$st" = original ] || { echo "coreaudio_$p.sh doesn't recognise this build ($st): update its offsets for it"; exit 1; }
done
cp "${PATCH_FILES[@]}" "$tmp/"
ID="${COMMIT:0:7}-$(cat "${PATCH_FILES[@]}" "$SELF" | shasum -a 256 | cut -c1-12)"   # build id: source, patches, build settings
echo "$ID" > "$tmp/.skyrimmt-winecoreaudio"
ARCHIVE="$OUT/winecoreaudio-$ID.tar.gz"
tar -czf "$ARCHIVE" -C "$tmp" .skyrimmt-winecoreaudio x86_64-unix "${PATCHES[@]}"; rm -rf "$tmp"
echo "winecoreaudio built: $ARCHIVE"
echo "WINECOREAUDIO_VERSION=\"$ID\""
echo "WINECOREAUDIO_SHA256=\"$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)\""
