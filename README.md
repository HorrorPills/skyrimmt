# SkyrimMT

Skyrim Special Edition / Anniversary Edition on Apple Silicon Macs — one-click setup and a native mod manager.

![Launcher](docs/screenshots/launcher.png)

## Features

**Launcher**
- One-click setup: Wine, Steam and Skyrim in a self-contained folder
- Direct3D 11 → Metal (DXMT), SKSE launch, no Bethesda launcher
- Graphics presets, frame-rate cap, controllers, smooth mouse
- Pin older Skyrim versions; built-in updater

**Mod manager**
- Archive and FOMOD installs, choice of Nexus files, empty mods
- Nexus Mods: browse, Mod Manager Download, updates, endorse, track
- Nexus Collections: install, update and repair; create a draft from a profile; Wabbajack modlists and Mod Organizer 2 import
- Essentials (SKSE, Address Library, Engine Fixes, SkyUI…) in one click
- Conflicts, priorities, categories, colour tags, notes
- Data folder view with per-file origin and conflicts
- LOOT sorting, load-after rules, plugin locks, ESL flagging, xEdit cleaning
- Profiles with history, own INIs and saves; instant profile switching
- Snapshots before every risky change; one-click restore
- Health checks: missing masters, requirements, duplicates
- Crash log analysis with automatic suspect testing
- Save inspector, save guard and backups
- Per-mod performance measurement
- Native LOOT, Pandora and BodySlide; xEdit, DynDOLOD and other tools in Wine
- Reorderable sidebar, keyboard shortcuts, undo

## Screenshots

| | |
|---|---|
| ![Setup](docs/screenshots/setup.png) **Setup** — everything installed in one click | ![Mods](docs/screenshots/mods.png) **Mods** — start from a collection, a Wabbajack list or your own |
| ![Browse](docs/screenshots/browse.png) **Browse** — search and install from Nexus Mods | ![Wabbajack](docs/screenshots/wabbajack.png) **Wabbajack** — modlists installed natively |
| ![Essentials](docs/screenshots/essentials.png) **Essentials** — the standard base in one click | ![Plugins](docs/screenshots/plugins.png) **Plugins** — load order and LOOT |
| ![Data](docs/screenshots/data.png) **Data** — every file and the mod it comes from | ![Profiles](docs/screenshots/profiles.png) **Profiles** — separate setups, instant switching |
| ![Tools](docs/screenshots/tools.png) **Tools** — LOOT, Pandora, BodySlide, Windows tools | |

## Requirements
- Apple Silicon, macOS 15 Sequoia or newer (on macOS 14 and older the game renders a black screen)
- Skyrim Special Edition / Anniversary Edition on Steam, or on GOG (the offline installers from your GOG library)
- ~25 GB free disk space
- Nexus Mods account (Premium for fully automatic downloads)

## Install
1. Download `SkyrimMT-app.zip` from [Releases](../../releases) and move SkyrimMT to Applications.
2. First launch: right-click → **Open** (the app is not notarized).
3. Setup tab → **Set up everything**, sign in to Steam, confirm the Skyrim install.
   GOG version: choose **Skyrim from: GOG** first; Set up everything then asks for the folder with your GOG installers
   (`setup_the_elder_scrolls_v_skyrim_special_edition_….exe` + `.bin` files, and the Anniversary Upgrade's). No Steam
   is installed. Version pinning and Wabbajack lists are Steam-only; essentials use the GOG builds of SKSE and Address Library.
4. Mod Manager → Essentials → add your Nexus API key → **Install all**.

## Legal
MIT licence ([LICENSE](LICENSE)). No Bethesda, Valve or Nexus Mods content is included or redistributed. Not affiliated with Bethesda, Valve or
Nexus Mods. Third-party components: [THIRD_PARTY.md](THIRD_PARTY.md).

## Maintainers
- **Build:** `app/build.sh` (Xcode Command Line Tools, Rust, mingw-w64). `--no-install` builds without installing.
- **Tests:** `tests/modkit/run.sh` (`all`, `profiles`, `slots`, `bench`, …), `tests/session/run.sh` (session scripts), `tests/l10n/run.sh` (translations).
- **Layout:** `app/` SwiftUI app · `app/ModKit/` mod manager core · `scripts/` Wine/Steam/game shell scripts ·
  `helpers/loot/` LOOT helper (Rust) · `tools/` patches and build scripts · `config/` defaults and `release.conf`.
- **Native tools:** `tools/{pandora,bodyslide,wabbajack}/build.sh` build from pinned upstream source + `macos.patch`.
  Release archives and their checksums go in `config/release.conf`; attach the patched sources to the release.
- **Release:** tag `vX.Y.Z`, run `app/build.sh`, attach `build/app/SkyrimMT-app.zip` and the tool archives. The
  built-in updater reads the latest GitHub release.
