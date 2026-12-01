#!/bin/bash
# Builds the release zip: scripts/release.sh 0.2.0 → build/Mothership-0.2.0.zip
# Universal (Apple Silicon + Intel), with tmux bundled, ad-hoc signed (not notarized).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-}"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
    echo "Usage: scripts/release.sh <version, e.g. 0.2.0>" >&2
    exit 1
fi

MOTHERSHIP_VERSION="$VERSION" scripts/build-app.sh --universal --with-tmux

ZIP="build/Mothership-$VERSION.zip"
rm -f "$ZIP"
# ditto keeps the bundle's signature and extended attributes intact, unlike plain zip.
ditto -c -k --keepParent build/Mothership.app "$ZIP"
echo "$ZIP"
