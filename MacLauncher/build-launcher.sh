#!/bin/bash
# Builds "Futureport82 Launcher.app" (universal: Apple Silicon and Intel), zips it as build/Futureport82Launcher-Mac.zip,
# and builds the fp82-update test tool. With a Developer ID and a saved notary profile it's also notarized by Apple.
#   MOVIE_KEY=/path/to/movie-mac.key  the Mac movie key (never committed); without it the launcher can't install movies
#   VERSION=1.0.0                     launcher version
#   SIGN_IDENTITY=...                 default: the first "Developer ID Application" certificate, else ad-hoc ("-")
#   NOTARY_PROFILE=fp82-notary        keychain profile saved once with `xcrun notarytool store-credentials`
#   NOTARY_KEY=/path/AuthKey.p8       or an App Store Connect API key instead of the profile (used by GitHub Actions),
#   NOTARY_KEY_ID, NOTARY_ISSUER_ID   with its key ID and issuer ID
#   UPLOAD_TAG=<release tag>          also upload the zip to that release (needs notarization and MOVIE_KEY)
#   REPO=futureport82/Releases
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-1.0.0}"
OUT="${OUT:-build}"
ASSETS="${ASSETS:-Assets}"
APP="$OUT/Futureport82 Launcher.app"
if [ -z "${SIGN_IDENTITY:-}" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
    SIGN_IDENTITY="${SIGN_IDENTITY:--}"
fi

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/FP82Launcher" "$APP/Contents/MacOS/Futureport82Launcher"
cp "$ASSETS/splash.png" "$ASSETS/setup_bg.png" "$ASSETS/ms_sans_serif.ttf" "$ASSETS/ms_sans_serif_bold.ttf" "$ASSETS/funfacts.txt" "$ASSETS/AppIcon.icns" "$APP/Contents/Resources/"
if [ -n "${MOVIE_KEY:-}" ]; then
    cp "$MOVIE_KEY" "$APP/Contents/Resources/movie.key"
else
    echo "warning: no MOVIE_KEY given; this launcher can't install encrypted movies" >&2
fi
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Futureport82Launcher</string>
    <key>CFBundleIdentifier</key><string>dev.futurecorps.Futureport82Launcher</string>
    <key>CFBundleName</key><string>Futureport82 Launcher</string>
    <key>CFBundleDisplayName</key><string>Futureport '82</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>NSHighResolutionCapable</key><true/>
${PIN_TAG:+    <key>FP82ReleaseTag</key><string>$PIN_TAG</string>
}</dict>
</plist>
EOF

if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --sign - "$APP"
else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --strict "$APP"
cp "$BIN/fp82-update" "$OUT/"
echo "Built: $APP (signed with: $SIGN_IDENTITY)"

NOTARY_PROFILE="${NOTARY_PROFILE:-fp82-notary}"
if [ -n "${NOTARY_KEY:-}" ]; then
    NOTARY_AUTH=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
else
    NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
fi
NOTARIZED=no
if [ "$SIGN_IDENTITY" != "-" ] && xcrun notarytool history "${NOTARY_AUTH[@]}" >/dev/null 2>&1; then
    echo "Notarizing (usually a few minutes)..."
    ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
    xcrun notarytool submit "$OUT/notarize.zip" "${NOTARY_AUTH[@]}" --wait
    rm "$OUT/notarize.zip"
    xcrun stapler staple "$APP"
    spctl --assess --type execute -v "$APP"
    NOTARIZED=yes
else
    echo "Not notarized (needs a Developer ID and notary credentials); other Macs will warn about it."
fi

ZIP="$OUT/Futureport82Launcher-Mac.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Zipped: $ZIP (notarized: $NOTARIZED)"

if [ -n "${UPLOAD_TAG:-}" ]; then
    if [ "$NOTARIZED" != yes ] || [ -z "${MOVIE_KEY:-}" ]; then
        echo "Not uploading: a launcher for players must be notarized and include the movie key." >&2
        exit 1
    fi
    # launcher-mac.json tells installed launchers there's a newer one (they update themselves).
    printf '{"version":"%s","sha256":"%s"}\n' "$VERSION" "$(shasum -a 256 "$ZIP" | cut -d' ' -f1)" > "$OUT/launcher-mac.json"
    gh release upload "$UPLOAD_TAG" "$ZIP" "$OUT/launcher-mac.json" -R "${REPO:-futureport82/Releases}" --clobber
    echo "Uploaded to release $UPLOAD_TAG"
fi
