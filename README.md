# Player

Player is a tvOS app for Apple TV. It plays content from Stremio-compatible addons and is built for
high-quality playback: Dolby Vision up to Profile 7 FEL, 4K/HDR and multichannel audio.
The app is a personal hobby project. The source code is public, but there is no support and no
App Store release.

The app does not provide any content itself. It only shows what the configured addons and services provide.

## Features

- **Stremio addons:** catalogs, metadata, streams and subtitles via the Stremio addon protocol.
  AIOStreams is supported including its extra fields.
- **TorBox:** cached sources are preferred, and your own TorBox files show up in the
  library.
- **Video:** Dolby Vision (Profiles 5, 8 and 7, with conversion to 8.1; for FEL titles the
  enhancement layer is applied), HDR10/HDR10+/HLG, AV1 and HEVC.
- **Audio:** Dolby Digital, Dolby Digital Plus and Atmos in DD+ are passed through unchanged. By default TrueHD, DTS
  and DTS-HD MA are converted to Dolby Digital Plus 5.1, so surround also reaches a sound system over optical or ARC;
  7.1 becomes 5.1 and the Atmos/DTS:X height channels are dropped. Dolby Digital tracks are preferred.
- **Player:** custom control bar with readable badges, an audio and subtitle panel, subtitles from addons
  (also matched by file hash) with offset and character-encoding detection, scrubbing with preview via the
  touch surface, „Intro überspringen“ (skip intro), autoplay of the next episode from the same release, the „Noch da?“
  (still there?) prompt and per-series track memory.
- **Home screen:** rows and styles can be arranged freely (hero, poster, landscape, top 10,
  logo and collection tiles). Ready-made packs as well as lists from TMDB and Trakt are available, and Fusion
  or betterer home-screen kits are imported as rows. MDBList is used for ratings; MDBList lists cannot be imported.
- **Detail page:** ratings via MDBList, tech badges (4K, Dolby Vision, HDR, Atmos, channels),
  German text and images from TMDB, cast, person page, similar titles and trailers.
- **Sync:** Trakt and Simkl with device login, scrobbling, Continue Watching sync, watchlist and lists.
  You can choose where progress and watched state are kept: locally, on Trakt or on Simkl.
- **Calendar and library:** new episodes with air date and time, the „Heute neu“ (new today) row and the watchlist.
- **Profiles:** each profile is self-contained, with its own home screen, addons, accounts and settings. Picture and
  sound settings („Bild & Ton“) are stored per device.
- **Language:** the interface is in German. Titles, descriptions and trailers come in German or English, chosen per
  profile.
- **Safe profiles:** if the stored profiles cannot be read, the app never overwrites them. It opens „Profile nicht
  lesbar“ (profiles not readable) and saves nothing until you choose: „Erneut versuchen“ (try again), „Diese Fassung
  laden“ (load one of the two previous versions or the safety copy) or „Neu anfangen“ (start over; the unreadable
  state is kept as a copy).

## Installation

On every commit to `main`, CI builds an **unsigned IPA** (`Player.ipa`) and publishes it in the
GitHub release **`app-main`**. The IPA has to be signed before installation, for example with
a sideloading tool such as [atvloadly](https://github.com/bitxeno/atvloadly) and your own
Apple ID. It is then transferred to the Apple TV.
With a free Apple ID the signature expires after 7 days and has to be renewed.

Requirements: tvOS 18 or later; tested on a device running tvOS 26.
Keeping builds and going back to an earlier one: [docs/rollback.md](docs/rollback.md); device acceptance records: [docs/acceptance/](docs/acceptance/2026-12-05-build-5698855.md).

The settings include an „App aktualisieren“ (update app) item. It compares the installed build number with the
release. If an atvloadly instance is reachable on the local network, it triggers a
reinstall when needed.

## Setup

All credentials are entered **only in the app**, using the phone input page:

1. On the Apple TV, open „Einstellungen“ (settings) and start the phone input. The app shows a QR code.
2. Scan the QR code with a phone on the same network. This opens an input page served by the Apple TV
   itself.
3. Enter addon URLs (such as an AIOStreams manifest) and API keys there: TMDB, MDBList,
   Trakt/Simkl client ID, TorBox and others. The same page can also back up and
   restore all profiles.
4. Then connect Trakt and Simkl in the app using a device code.

The TV stays in control of the phone page:

- The address in the QR code works once and only for the first phone that opens it; another device needs a new QR
  code. The session ends after 30 minutes.
- Adding an addon, setting a key and restoring a backup only take effect after you confirm them on the TV
  („Erlauben“ / „Ablehnen“, allow / decline).
- The normal backup is a JSON file **without** keys and tokens. A backup **with** keys is only offered as the
  encrypted file `player-sicherung.enc`: the TV shows a 12-character code in three groups
  of four (`XXXX-XXXX-XXXX`), and the file can only be restored with that
  code. The phone never sees the code.

The repository contains no keys, tokens or addresses, and none should be added. The app's logs
redact keys and tokens before they are written.

### Remote log (optional, for debugging)

The app keeps its event log on the device: Settings › System › „Verlauf“ (history, in the „Diagnose“ section)
shows the latest lines. Sending the log to a computer on the local network is **off** by default. To use it:

1. Start `tools/logcollector.py` on the computer with a shared secret of your own, for example
   `PLAYERLOG_SECRET=<secret> python3 tools/logcollector.py` (or `--secret-file <file>`). It announces itself via
   Bonjour and writes the lines to a file.
2. Enter the same secret on the phone page (section System).
3. On the TV, open Settings › System › „Fern-Log“ (remote log), turn on „Ereignis-Log senden“ (send event log) and
   choose the receiver by name.

The app sends only to the chosen receiver, and every request is signed with the secret. The secret is stored with
the profile, so after „Neu anfangen“ (start fresh) or restoring a plain export (without keys) it must be entered again.
Measuring points appear as
`metric: <name> <ms>`, followed by details such as `· reihen 6`: `start.usable`, `start.profiles`,
`start.catalog`, `detail.badges`, `streams.firstRow`, `streams.order`, `player.loadBegins`, `player.firstFrame`,
`player.audioReload` and `sync.merged`. Keys, tokens and addresses are redacted before a line is stored or sent.

## Building

The app is built with Xcode. The project is generated by [XcodeGen](https://github.com/yonaskolb/XcodeGen)
from `App/project.yml`:

```sh
brew install xcodegen
cd App && xcodegen generate
xcodebuild -project Player.xcodeproj -scheme Player -configuration Release \
  -sdk appletvos -destination 'generic/platform=tvOS' \
  CODE_SIGNING_ALLOWED=NO build
```

CI (`.github/workflows/build.yml`, GitHub Actions on macOS) builds on changes under `App/`,
`Packages/`, `.github/workflows/` or the release tools (`tools/release_notes.sh`, `tools/check_ipa.sh`); tags do
not start a build. A run first runs the `PlayerCore` tests on Linux, then builds the IPA, checks the app contents and
the Dolby Vision FEL trait,
and publishes the IPA for `main` as the `app-main` release and for `integ`/`main` as a `build-<number>` release (see
[Releases / Version history](#releases--version-history)). The app's build number is the CI run number.

The platform-independent logic lives in the `PlayerCore` package and can be tested without a Mac, for example on
Linux with Swift 6:

```sh
cd Packages/PlayerCore && swift test
```

## Structure

| Path | Contents |
| --- | --- |
| `App/` | tvOS app (SwiftUI): views, app model, player integration, image loader, remote log, updater |
| `App/project.yml` | XcodeGen project spec |
| `Packages/PlayerCore/` | core logic with tests: addon client, models, profiles and storage, sync (Trakt/Simkl), progress, source ordering, phone page, update check |
| `Packages/AetherFEL/` | thin wrapper around the playback engine [AetherEngine](https://github.com/superuser404notfound/AetherEngine) that enables the `DolbyVisionFelCurves` trait |
| `tools/` | helper tools, for example the remote log receiver |
| `docs/` | design and planning documents; decisions in [`docs/entscheidungen.md`](docs/entscheidungen.md) |

## Status and branches

- **`main`**: the state that has been tested on the device. The `app-main` release is built from it.
- **`integ`**: the testing branch. New stages are merged here and only moved to `main` after device
  testing.

`main` currently contains version 0.4.0. The stages from Wave A onwards (including TorBox, Fusion kits,
Dolby Vision FEL, the `Packages/AetherFEL` package and the `app-main` release) are still on `integ`. The
history is described in [CHANGELOG.md](CHANGELOG.md).

## Releases / Version history

Every build that reaches `integ` or `main` is published on the
[Releases page](https://github.com/haskoman-beep/tvos-player/releases), so you can see which build came
from which commit and branch, and download each one.

- **Build numbers:** the build number comes from the CI run number (`github.run_number`): from run 385 on it is the
  run number plus 1000 (`tools/build_number.sh`), so CI builds stand above locally built test builds; older builds
  have the plain run number. CI writes it into the app as
  `CFBundleVersion`, and the app shows it under Settings › System (Einstellungen › System), for example
  "Build 162 · integ · 6600880". The numbers count every CI run, feature branches included, so released
  builds have gaps. The marketing version (`CFBundleShortVersionString`, currently 0.4.0) is set by hand in
  `App/project.yml`.
- **Tags:** each release is tagged `build-<number>` on the commit it was built from.
- **Prerelease:** a build from `integ`. CI built and checked it, but it has not been approved on the device yet.
- **Release:** a build from `main`, i.e. tested on the device. The newest one is marked "Latest".
- **Release notes:** an English "What's new" section, then the build details (build number, version, branch,
  commit, how the run was started, CI run link, date) and a collapsed commit log with the commits since the
  previous release. Commit messages written up to 22 Nov 2026 are in German.
- **Download:** open a release and download `Player.ipa` under "Assets". It is unsigned and has to be signed
  with a sideloading tool before installing (see Installation). A few early builds were added afterwards; if
  their CI artifact had already expired, they have no IPA attached.
- Feature branches do not create releases. The rolling `app-main` release (always the newest `main` build) stays,
  because the app's „App aktualisieren“ (update app) uses it.

The human-readable summary per build is in [CHANGELOG.md](CHANGELOG.md). CI job `history` in
`.github/workflows/build.yml` creates the releases (`tools/release_notes.sh` writes the notes,
`tools/check_ipa.sh` checks the IPA for keys and addresses first). `tools/backfill_releases.sh` adds builds
afterwards.

### Writing "What's new"

The "What's new" section of a release is the `## [Unreleased]` section of `CHANGELOG.md` in the commit
that was built. A section per build cannot be written in advance, because the build number comes from the CI run
number and is only known once the run has started. So:

1. With every user-facing change, add a short English entry under `## [Unreleased]` (`### Added`,
   `### Changed`, `### Fixed`), in the same commit or before the merge to `integ`. Describe what changes for
   the user, not the internal work. Quote German UI labels with an English gloss, for example
   „Abspielen“ (play).
2. CI builds the commit and publishes `build-<number>` with that text as "What's new".
3. After the release, rename `## [Unreleased]` to `## [Build <number>] – <date> (integ)` and start a new,
   empty `## [Unreleased]` above it.

If `[Unreleased]` is empty, the notes say that no user-facing changes are listed. If it is unchanged since
the previous release (step 3 was forgotten), the notes say so instead of repeating the old entries.
One-line HTML comments (`<!-- ... -->`) in `[Unreleased]` are notes for maintainers and are left out.
To replace the notes of an existing release, for example with a corrected text, run
`WHATS_NEW_FILE=<file> tools/release_notes.sh ...` and `gh release edit build-<number> --notes-file <notes>`.

## License

The app's source code is licensed under the [MIT License](LICENSE).

The bundled third-party components (AetherEngine, FFmpeg, dav1d, libdovi and others) keep their own
licenses, including LGPL. Details and the full license texts are in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

### Credits

The face recognition model is SFace by Yaoyao Zhong, in the ONNX version from the
[OpenCV Zoo](https://github.com/opencv/opencv_zoo/tree/48b10fa505aeb51fbd127fc60a5c660040e823b7/models/face_recognition_sface) (Apache-2.0).
CI converts it to Core ML (`tools/xray_model/convert_sface.py`); the model file is not stored in this
repository. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Dolby, Dolby Vision and Dolby Atmos are trademarks of Dolby Laboratories. This project is not affiliated with
Dolby, Apple or any of the services mentioned.
