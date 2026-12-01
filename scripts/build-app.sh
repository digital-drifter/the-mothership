#!/bin/bash
# Builds build/Mothership.app.
#   --universal   build for Apple Silicon and Intel (slower; releases use it)
#   --with-tmux   bundle a self-contained tmux (built by scripts/build-tmux.sh)
# MOTHERSHIP_VERSION sets the app's version (default 0.0.0-dev).
set -euo pipefail
cd "$(dirname "$0")/.."

UNIVERSAL=false
WITH_TMUX=false
for arg in "$@"; do
    case "$arg" in
        --universal) UNIVERSAL=true ;;
        --with-tmux) WITH_TMUX=true ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done
VERSION="${MOTHERSHIP_VERSION:-0.0.0-dev}"

if [ ! -f Resources/AppIcon.icns ]; then
    echo "Resources/AppIcon.icns missing: run scripts/make-icon.sh" >&2
    exit 1
fi

APP="build/Mothership.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
BUILD_ARGS=(-c release --product Mothership)
if $UNIVERSAL; then
    # One build per architecture, joined with lipo: a single multi-arch `swift build` goes through
    # Xcode's build system, which fails on SwiftTerm's build plugin.
    BINARIES=()
    for arch in arm64 x86_64; do
        swift build "${BUILD_ARGS[@]}" --arch "$arch"
        BINARIES+=("$(swift build "${BUILD_ARGS[@]}" --arch "$arch" --show-bin-path)/Mothership")
    done
    lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/Mothership"
else
    swift build "${BUILD_ARGS[@]}"
    cp "$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/Mothership" "$APP/Contents/MacOS/Mothership"
fi
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

if $WITH_TMUX; then
    scripts/build-tmux.sh   # skips the build when build/tmux/tmux is already the pinned version
    mkdir -p "$APP/Contents/Helpers"
    cp build/tmux/tmux "$APP/Contents/Helpers/tmux"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.mothership.app</string>
    <key>CFBundleName</key><string>Mothership</string>
    <key>CFBundleExecutable</key><string>Mothership</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature (no Developer ID): nested code first, then the app.
if [ -f "$APP/Contents/Helpers/tmux" ]; then
    codesign --force --sign - "$APP/Contents/Helpers/tmux"
fi
codesign --force --sign - "$APP"

echo "Built $APP ($VERSION)"
