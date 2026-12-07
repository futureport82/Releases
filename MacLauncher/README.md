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

## Building

    MOVIE_KEY=/path/to/movie-mac.key VERSION=1.0.0 ./build-launcher.sh

This makes `build/Futureport82 Launcher.app`. It signs with the first "Developer ID Application"
certificate in your keychain (or `SIGN_IDENTITY=...`), or ad-hoc if there's none. The movie key is never
committed; without it the launcher can't install the game's movies.

The `Mac launcher` GitHub workflow builds the same app on every pull request and on `main`, and signs and
notarizes it once the secrets listed at the top of `.github/workflows/mac-launcher.yml` are set.

## Testing without GitHub

    fp82-update --install /tmp/fp82 --dir <builder output> --tag <release folder> --key movie.key
    fp82-update selftest --key movie.key --file <any file>

`--plan` prints what would be downloaded, and `--repair` re-checks every file. Without `--dir`, `--tag` installs
from that GitHub release (pre-releases too) instead of the latest one; the launcher app takes the same `--tag`.
