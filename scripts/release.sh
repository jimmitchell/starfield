#!/bin/zsh
# Build a signed, notarized Starfield.saver ready to publish:
#   build/dist/Starfield-<version>.zip  (and its SHA-256)
#
# Needs a "Developer ID Application" certificate in the keychain, and
# notarization credentials saved once with:
#   xcrun notarytool store-credentials starfield-notary --apple-id <you@example.com> --team-id <TEAMID>
#
# Usage: scripts/release.sh [--skip-notarize]
set -euo pipefail
cd "${0:A:h}/.."

identity="${STARFIELD_SIGNING_IDENTITY:-Developer ID Application}"
profile="${STARFIELD_NOTARY_PROFILE:-starfield-notary}"
notarize=1
[[ "${1:-}" == "--skip-notarize" ]] && notarize=0

scripts/build.sh Release
saver="build/Release/Starfield.saver"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$saver/Contents/Info.plist")
out="build/dist"
rm -rf "$out" && mkdir -p "$out"
cp -R "$saver" "$out/"
saver="$out/Starfield.saver"

echo "Architectures: $(lipo -archs "$saver/Contents/MacOS/Starfield")"

# Developer ID signature with the hardened runtime and a secure timestamp.
codesign --force --options runtime --timestamp --sign "$identity" "$saver"
codesign --verify --strict --verbose=2 "$saver"

zip="$out/Starfield-$version.zip"
if (( notarize )); then
    ditto -c -k --keepParent "$saver" "$out/notarize.zip"
    xcrun notarytool submit "$out/notarize.zip" --keychain-profile "$profile" --wait
    rm "$out/notarize.zip"
    xcrun stapler staple "$saver"
    xcrun stapler validate "$saver"
    spctl --assess --type install --verbose=2 "$saver" || true
fi

ditto -c -k --keepParent "$saver" "$zip"
# Name the file without its folder, so `shasum -c` works next to a download.
(cd "$out" && shasum -a 256 "${zip:t}" | tee "${zip:t}.sha256")
echo "Release: $zip"
