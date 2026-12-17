# Futureport '82 Mac launcher

The native macOS launcher. It works like the Windows launcher: it reads `manifest-mac.json` from the
latest release in this repo, downloads only the pieces it's missing, checks every file, and installs
the game to `~/Library/Application Support/Futureport82`. Updates download only what changed, and
Repair re-checks every file.

Written in Swift/SwiftUI with no outside dependencies; runs on macOS 13 or later, Apple Silicon and Intel.

## Layout

- `Sources/FP82Kit` reads the release format (manifest schema 2, FP82ENC1 encrypted movies,
  Brotli-compressed piece packs) and does the install, update and repair.
- `Sources/FP82Launcher` is the app: the splash and setup screens, matching the Windows launcher.
- `Sources/fp82-update` is a command-line version for testing.
- `Assets` holds the launcher art, fonts (see `FONTS.txt`) and fun facts, copied from the Windows launcher.

## Building and releasing

Release launchers are built, signed and notarized on a Mac that has the Developer ID certificate,
so no signing secrets live on GitHub.

Once per Mac, save the notary key (an App Store Connect API key) in the keychain:

    xcrun notarytool store-credentials fp82-notary --key AuthKey_<KEYID>.p8 --key-id <KEYID> --issuer <ISSUER ID>

Then, for each launcher release:

    MOVIE_KEY=/path/to/movie-mac.key VERSION=1.0.0 UPLOAD_TAG=<release tag> ./build-launcher.sh

This builds `build/Futureport82 Launcher.app`, signs it with the first "Developer ID Application"
certificate in the keychain (or `SIGN_IDENTITY=...`), has Apple notarize it, and packs it two ways:
`build/Futureport82Launcher-Mac.dmg` for new players (it opens to a window where they drag the launcher onto
Applications) and `build/Futureport82Launcher-Mac.zip`, which installed launchers download to update themselves.
Both go on the release. Leave out `UPLOAD_TAG` to only build.

The DMG window's look lives in `Assets/dmg`: `background.png` (drawn by `make-background.swift`) and `DS_Store`
(Finder's layout: window size, background and icon positions, written by `make-ds-store.py`). Rerun those two
only if you change the look; building just copies them in.
Without a Developer ID it's ad-hoc signed and not notarized, which is fine for testing. The movie key is
never committed; without it the launcher can't install the game's movies.

The upload also writes `launcher-mac.json` (`{"version", "sha256"}`) next to the zip. On start, a
launcher looks for it on the latest release (or the newest one that has it). If that version is newer
than its own, it downloads the zip, checks the hash and that it's signed by the same Developer ID team,
swaps itself in place and relaunches. So bump `VERSION` for every launcher you upload. Ad-hoc signed
builds, and launchers still running from a quarantined download, don't update themselves;
`--no-self-update` turns it off.

The `Mac launcher` GitHub workflow builds an unsigned test copy on every pull request and on `main`,
to catch build breaks.

Players download the launcher from its own release, **Mac Launcher <version>** (tag `mac-launcher`); the
website links to `releases/download/mac-launcher/Futureport82Launcher-Mac.dmg`, which never changes. That release
is never marked Latest, because game updates read from the Latest release. Launchers look there first for
updates of themselves.

Releases can also be done from GitHub: Actions > Mac launcher > Run workflow, on `main`, with the new version
(the release tag defaults to `mac-launcher`). They build on the
"release Mac" (Nick's Mac, set up with `.github/release-mac-runner/setup.sh`) when it's on, and otherwise straight
away on GitHub's Macs, which are often short of capacity. The release Mac only takes that hand-started release
job; pull request checks always run on GitHub's Macs.

## Testing without GitHub

    fp82-update --install /tmp/fp82 --dir <builder output> --tag <release folder> --key movie.key
    fp82-update selftest --key movie.key --file <any file>

`--plan` prints what would be downloaded, and `--repair` re-checks every file. Without `--dir`, `--tag` installs
from that GitHub release (pre-releases too) instead of the latest one; the launcher app takes the same `--tag`.

To make a test launcher that installs from one pre-release when double-clicked (no `--tag` needed), add `PIN_TAG=<tag>` to the release command. Leave it out for real releases, so the launcher keeps following the latest release.

The launcher installs the latest release by default. Click the "8" of "82" eight times to show a **Release** menu (bottom left); testers can pick any other release that has Mac files, including pre-releases (marked "test").

The launcher remembers that pick. It goes back to following the latest release on its own when a newer full
release comes out, when the picked release is made a full release, or when it's deleted; or pick "Latest".
So a pre-release with Mac files works as an early rollout: only testers who pick it get it, until it's made
a full release and everyone does.
