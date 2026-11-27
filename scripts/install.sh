#!/bin/zsh
# Build and install Starfield.saver for the current user.
# Usage: scripts/install.sh [Debug|Release]
set -euo pipefail
cd "${0:A:h}/.."

configuration="${1:-Debug}"
scripts/build.sh "$configuration"

destination="$HOME/Library/Screen Savers"
mkdir -p "$destination"
rm -rf "$destination/Starfield.saver"
cp -R "build/$configuration/Starfield.saver" "$destination/"

# The screen saver host caches loaded bundles; quit it so the new build loads.
killall legacyScreenSaver 2>/dev/null || true
killall "legacyScreenSaver (Wallpaper)" 2>/dev/null || true

echo "Installed to $destination/Starfield.saver"
echo "If System Settings is open, quit and reopen it to see the new version."
