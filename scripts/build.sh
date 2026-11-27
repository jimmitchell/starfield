#!/bin/zsh
# Build Starfield.saver and Starfield Preview.app into build/<Configuration>/.
# Usage: scripts/build.sh [Debug|Release]
set -euo pipefail
cd "${0:A:h}/.."

configuration="${1:-Debug}"

if command -v xcodegen >/dev/null; then
    xcodegen generate --quiet
elif [[ ! -d Starfield.xcodeproj ]]; then
    echo "Starfield.xcodeproj is missing; install XcodeGen (brew install xcodegen)." >&2
    exit 1
fi

for target in Starfield StarfieldPreview; do
    xcodebuild -project Starfield.xcodeproj \
        -target "$target" \
        -configuration "$configuration" \
        SYMROOT="$PWD/build" \
        -quiet build
done

echo "Built build/$configuration/Starfield.saver"
echo "Built build/$configuration/Starfield Preview.app"
