#!/bin/bash
# Wine's macOS audio driver with loopback capture (tools/winecoreaudio), pinned in config/release.conf. Steam Remote
# Play records the game's sound with WASAPI loopback, which the runtime's driver refuses (E_NOTIMPL): the stream is
# silent (issue #34). This build records through a Core Audio process tap on macOS 14.2+; on older macOS it behaves
# like the runtime's. macOS asks once whether "SkyrimMT Session" (which starts Steam) may record the Mac's audio.
#   scripts/winecoreaudio.sh [status]   up-to-date | outdated <installed> | other-runtime <version> | no-runtime
#   scripts/winecoreaudio.sh install    download (cache/), verify, install into the runtime, record wine/.winecoreaudio-build
# Wine must not be running (its processes keep the old file). The runtime's driver is kept in
# backups/winecoreaudio-runtime.so. The audio fixes (tools/wine-patches/coreaudio_rate.sh, coreaudio_period.sh)
# patch the installed driver afterwards, as they patch the runtime's (setup.sh, skyrim.sh).
# SKYRIMMT_WINECOREAUDIO=<file> installs from a local archive instead of WINECOREAUDIO_URL (checksum still verified).
. "$(dirname "$0")/_env.sh"
. "$SKYRIMMT_ROOT/config/release.conf" 2>/dev/null || true   # WINECOREAUDIO_VERSION / _RUNTIME / _URL / _SHA256
MARK="$SKYRIM_HOME/wine/.winecoreaudio-build"
SO="$SKYRIM_HOME/wine/lib/wine/x86_64-unix/winecoreaudio.so"

installed() { cat "$MARK" 2>/dev/null; }
status() {
  [ -f "$SO" ] || { echo no-runtime; return; }
  [ -n "${WINECOREAUDIO_VERSION:-}" ] || { echo up-to-date; return; }   # nothing pinned: the runtime's own driver
  # built for one Wine version: a driver from another one breaks all sound
  local rt; rt=$(tr -d '[:space:]' < "$SKYRIM_HOME/wine/version" 2>/dev/null)
  [ "$rt" = "${WINECOREAUDIO_RUNTIME:-}" ] || { echo "other-runtime ${rt:-unknown}"; return; }
  local v; v=$(installed); [ "$v" = "$WINECOREAUDIO_VERSION" ] && echo up-to-date || echo "outdated ${v:-runtime}"
}

case "${1:-status}" in
  status) status ;;
  install)
    st=$(status)
    case $st in
      up-to-date) echo "audio driver ${WINECOREAUDIO_VERSION:-of the runtime} already installed"; exit 0 ;;
      no-runtime) echo "no Wine runtime in $SKYRIM_HOME"; exit 1 ;;
      other-runtime*) echo "audio driver $WINECOREAUDIO_VERSION is for runtime ${WINECOREAUDIO_RUNTIME:-?}, not ${st#other-runtime }: not installed"; exit 1 ;;
    esac
    stop_idle_wine || { echo "Wine is running in $SKYRIM_HOME — quit Skyrim and Steam first"; exit 1; }
    mkdir -p "$SKYRIM_HOME/cache" "$SKYRIM_HOME/backups"
    src="${SKYRIMMT_WINECOREAUDIO:-$WINECOREAUDIO_URL}"; archive="$src"
    if [[ $src == http* ]]; then
      archive="$SKYRIM_HOME/cache/$(basename "$src")"
      if ! echo "$WINECOREAUDIO_SHA256  $archive" | shasum -a 256 -c - >/dev/null 2>&1; then
        curl -fsSL --retry 3 -o "$archive.part" "$src" && mv "$archive.part" "$archive" || { echo "audio driver download failed"; exit 1; }
      fi
    fi
    echo "$WINECOREAUDIO_SHA256  $archive" | shasum -a 256 -c - >/dev/null 2>&1 || { echo "audio driver checksum mismatch ($archive)"; exit 1; }
    work=$(mktemp -d "$SKYRIM_HOME/cache/winecoreaudio.XXXXXX"); trap 'rm -rf "$work"' EXIT
    tar -xzf "$archive" -C "$work" || { echo "could not unpack $archive"; exit 1; }
    new="$work/x86_64-unix/winecoreaudio.so"
    [ -f "$new" ] && [ "$(cat "$work/.skyrimmt-winecoreaudio" 2>/dev/null)" = "$WINECOREAUDIO_VERSION" ] ||
      { echo "unexpected audio driver archive (layout or build id)"; exit 1; }
    old=$(installed); bk="$SKYRIM_HOME/backups/winecoreaudio-runtime.so"
    [ -n "$old" ] || [ -f "$bk" ] || cp -p "$SO" "$bk"   # first replacement: keep the runtime's (audio fixes included)
    # signed (macOS checks the signature of code it loads), swapped in atomically
    cp "$new" "$SO.new" && /usr/bin/codesign -f -s - "$SO.new" >/dev/null 2>&1 && mv -f "$SO.new" "$SO" ||
      { rm -f "$SO.new"; echo "could not install the audio driver"; exit 1; }
    echo "$WINECOREAUDIO_VERSION" > "$MARK"
    echo "audio driver $WINECOREAUDIO_VERSION installed (previous: ${old:-runtime}, kept in backups/$(basename "$bk"))" ;;
  *) echo "usage: $0 [status|install]"; exit 2 ;;
esac
