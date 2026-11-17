#!/bin/bash
#
# Builds, signs, notarizes and packages a release, then writes the appcast.
#
#     ./Config/release.sh 0.2.0
#
# Needs, once, before this works at all:
#
#   1. A Developer ID Application certificate in the login keychain, belonging
#      to the team in DEVELOPMENT_TEAM. An Apple Development certificate is not
#      one: it signs for your own machines and Gatekeeper refuses it anywhere
#      else.
#   2. Notarization credentials stored under the profile named below:
#        xcrun notarytool store-credentials notary \
#            --apple-id <your-apple-id> --team-id <team> --password <app-specific>
#      The password is an app-specific one from appleid.apple.com, not the
#      account password. The profile is not specific to this app: every app
#      of the team notarizes with it.
#   3. A Sparkle signing key in the keychain, whose public half is already in
#      the built app as SUPublicEDKey. Generated once with Sparkle's
#      generate_keys; if it is ever lost, no existing install can be updated
#      again, by anyone, ever.
#   4. Wrangler logged in to the Cloudflare account that serves typoless.app,
#      with the R2 bucket named below. The site's Worker serves /releases/
#      from it.
#
# Notarization is not optional here even though this app is not sandboxed:
# Gatekeeper refuses an unnotarized app on first launch, and Sparkle installs
# over the running app, so an unnotarized update fails at the last step rather
# than the first.

set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:-}
if [ -z "$VERSION" ]; then
    echo "usage: $0 <version>   e.g. $0 0.2.0 or $0 0.2.0-beta"
    exit 2
fi

# A version that calls itself a beta goes into the beta channel of the feed.
# Sparkle ignores a channel the build has not asked for, and only a build whose
# own version says beta asks for that one, so one feed can carry both and
# nobody on a stable release is ever offered a beta. The app decides the same
# way, from the same string, in UpdateController.
CHANNEL_ARGS=()
case "$VERSION" in
    *[Bb]eta*)
        CHANNEL_ARGS=(--channel beta)
        echo "==> $VERSION goes into the beta channel"
        ;;
esac

NOTARY_PROFILE=${NOTARY_PROFILE:-notary}
RELEASE_BUCKET=${RELEASE_BUCKET:-typoless-releases}
WEBSITE="$PWD/../www"
BUILD=build/release
ARCHIVE="$BUILD/Typoless.xcarchive"
EXPORTED="$BUILD/export"
RELEASES=build/releases

# The build number, which is what Sparkle compares to decide whether a release
# is newer: the version string is for people, CFBundleVersion is for Sparkle.
# Every release used to carry build 1, so no release could ever be offered as
# newer than the one installed. The commit count only grows on this branch;
# set BUILD_NUMBER to release twice from the same commit.
BUILD_NUMBER=${BUILD_NUMBER:-$(git rev-list --count HEAD)}

if ! [[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
    echo "BUILD_NUMBER must be a whole number, not '$BUILD_NUMBER'."
    exit 2
fi

if [ -f "$RELEASES/appcast.xml" ]; then
    # Both spellings: Sparkle's own tool writes the build number as an element,
    # and an attribute is what older feeds and hand-written ones carry. The
    # attribute-only version of this line matched nothing in a feed generate_appcast
    # had written, and since a grep that finds nothing fails a pipeline under
    # `set -o pipefail`, the whole release stopped here without saying a word.
    LATEST=$(grep -oE 'sparkle:version="[0-9]+"|<sparkle:version>[0-9]+<' "$RELEASES/appcast.xml" |
        grep -oE '[0-9]+' | sort -n | tail -1 || true)
    if [ -n "$LATEST" ] && [ "$BUILD_NUMBER" -le "$LATEST" ]; then
        echo "Build $BUILD_NUMBER is not newer than build $LATEST in the appcast, so no one would be offered it."
        echo "Commit first, or set BUILD_NUMBER higher than $LATEST."
        exit 2
    fi
fi

source Config/derived-data.sh
prepare_xcode
SPARKLE_BIN="$(source_packages_dir)/artifacts/sparkle/Sparkle/bin"

if [ ! -x "$SPARKLE_BIN/generate_appcast" ]; then
    echo "Sparkle's tools are not in $SPARKLE_BIN, although the packages were resolved."
    exit 1
fi

echo "==> Checking for a Developer ID certificate"
if ! security find-identity -v -p codesigning | grep -q "Developer ID Application"; then
    echo "No Developer ID Application certificate in the keychain."
    echo "Xcode > Settings > Accounts > your team > Manage Certificates > + > Developer ID Application"
    exit 1
fi

echo "==> Checking the release bucket"
if ! (cd "$WEBSITE" && pnpm exec wrangler r2 bucket info "$RELEASE_BUCKET" >/dev/null 2>&1); then
    echo "Cannot reach the R2 bucket $RELEASE_BUCKET. Log in with 'pnpm exec wrangler login' in www,"
    echo "and create it with 'pnpm exec wrangler r2 bucket create $RELEASE_BUCKET'."
    exit 1
fi

# Signing is deliberately left alone here and handled by the export below.
# Overriding CODE_SIGN_IDENTITY on the command line applies it to every target
# in the build, including the dozen that arrive with the packages, and each of
# those then fails for want of a development team it has no reason to have.
echo "==> Archiving $VERSION (build $BUILD_NUMBER)"
xcodebuild archive \
    "${XCODE_FLAGS[@]}" \
    -configuration Release \
    -archivePath "$ARCHIVE" \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER"

echo "==> Exporting"
cat > "$BUILD/export-options.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>teamID</key>
    <string>D568Q9VY3L</string>
</dict>
</plist>
PLIST

xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportPath "$EXPORTED" \
    -exportOptionsPlist "$BUILD/export-options.plist"

APP="$EXPORTED/Typoless.app"

# The feed is in the built app, from the Release build setting. The downloads
# go beside it, so the two are read from one value rather than kept in step by
# hand. Always ends in a slash: generate_appcast resolves each file name
# against this, and without one it would drop the last folder of the address.
FEED_URL=$(/usr/libexec/PlistBuddy -c "Print SUFeedURL" "$APP/Contents/Info.plist" 2>/dev/null || true)

if [ -z "$FEED_URL" ]; then
    echo "The exported app has no SUFeedURL, so it could never find an update. Is TYPOLESS_FEED_URL set for Release?"
    exit 1
fi

DOWNLOAD_PREFIX="${DOWNLOAD_PREFIX:-${FEED_URL%/*}/releases/}"
DOWNLOAD_PREFIX="${DOWNLOAD_PREFIX%/}/"

echo "==> Notarizing, which waits for Apple and usually takes a few minutes"
ditto -c -k --keepParent "$APP" "$BUILD/Typoless-notarize.zip"
xcrun notarytool submit "$BUILD/Typoless-notarize.zip" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait

# Stapled so the app opens on a machine that is offline the first time it runs.
echo "==> Stapling"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

echo "==> Packaging"
mkdir -p "$RELEASES"
ditto -c -k --keepParent "$APP" "$RELEASES/Typoless-$VERSION.zip"

# The disk image is what the website offers, so that the app is dragged into
# Applications rather than left in Downloads. It is built from the same stapled
# app, notarized on its own, and kept out of the folder the appcast is written
# from: Sparkle would otherwise offer the image as an update of its own.
echo "==> Building the disk image"
Config/make-dmg.sh "$VERSION" "$APP"

# What the update window shows before the install button is pressed. Sparkle
# reads the file whose name matches the archive, and embeds it in the feed when
# it is a fragment rather than a whole page, so nothing else has to be uploaded.
# Without one the window is blank, which is a poor thing to ask somebody to
# agree to.
NOTES="Config/release-notes/$VERSION.html"
if [ -f "$NOTES" ]; then
    cp "$NOTES" "$RELEASES/Typoless-$VERSION.html"
else
    echo "==> No release notes at $NOTES, so the update window will say nothing"
fi

# generate_appcast signs every archive in the folder with the key from the
# keychain and writes the feed, so the signature and the entry cannot disagree.
echo "==> Writing the appcast"
# The odd expansion is for bash 3.2, which is what macOS ships: under `set -u`
# an empty array expanded plainly is an unbound variable and stops the script.
"$SPARKLE_BIN/generate_appcast" \
    --download-url-prefix "$DOWNLOAD_PREFIX" \
    --link "https://typoless.app" \
    ${CHANNEL_ARGS[@]+"${CHANNEL_ARGS[@]}"} \
    "$RELEASES"

# The downloads go up first and the feed last. A file in the bucket is
# invisible until the feed names it, so an upload that stops halfway leaves
# nobody pointed at something missing.
echo "==> Uploading to R2 ($RELEASE_BUCKET)"
upload() {
    (cd "$WEBSITE" && pnpm exec wrangler r2 object put "$RELEASE_BUCKET/$(basename "$1")" \
        --file "$1" --content-type "$2" --remote)
}

upload "$PWD/$RELEASES/Typoless-$VERSION.zip" application/zip
upload "$PWD/build/dmg/Typoless-$VERSION.dmg" application/x-apple-diskimage

# Deltas are small and named for the two builds they join, so sending all of
# them again costs little and keeps the bucket complete if an earlier
# release's upload was interrupted.
for delta in "$RELEASES"/*.delta; do
    [ -e "$delta" ] || continue
    upload "$PWD/$delta" application/octet-stream
done

cp "$RELEASES/appcast.xml" "$WEBSITE/public/appcast.xml"

echo
echo "Done. $VERSION is in the bucket as a zip and a dmg, and the feed is in www/public/appcast.xml."
echo "Nothing is offered to anyone until the site is deployed with that feed:"
echo "  cd www && pnpm run deploy"
echo "Keep $RELEASES: Sparkle builds the next release's deltas from the archives in it."
