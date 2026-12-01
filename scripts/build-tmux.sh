#!/bin/bash
# Builds a self-contained universal (arm64 + x86_64) tmux at build/tmux/tmux, for bundling in the app.
# libevent and utf8proc are linked in statically; the result needs only libraries macOS ships with.
set -euo pipefail
cd "$(dirname "$0")/.."

TMUX_VERSION=3.8
TMUX_SHA256=e79c699c7e949dccd0a4a125e17b8d1261e311b16979dbc8eb34542f3966d82e
LIBEVENT_VERSION=2.1.13-stable
LIBEVENT_SHA256=f7e9383b8c0baa81b687e5b5eecc01beefaf1b19b64151d95ed61647fe7a315c
UTF8PROC_VERSION=2.12.0
UTF8PROC_SHA256=a393fbef160835fb315bc3e91ba8d86f7a73a7cec9e6198b6c60b848b498bfeb

export MACOSX_DEPLOYMENT_TARGET=15.0
ARCHS=(arm64 x86_64)

ROOT="$PWD/build"
SRC="$ROOT/tmux-src"
WORK="$ROOT/tmux-work"
OUT="$ROOT/tmux"

if [ -x "$OUT/tmux" ] && [ "$(cat "$OUT/VERSION" 2>/dev/null)" = "$TMUX_VERSION" ]; then
    echo "tmux $TMUX_VERSION already built at $OUT/tmux"
    exit 0
fi

# Downloads a tarball once and checks it against its pinned SHA-256.
fetch() {
    local url=$1 sha=$2 file
    file="$SRC/$(basename "$url")"
    mkdir -p "$SRC"
    [ -f "$file" ] || curl -fsSL -o "$file" "$url"
    if ! echo "$sha  $file" | shasum -a 256 -c --status; then
        echo "Checksum mismatch for $(basename "$file"): expected $sha" >&2
        rm -f "$file"
        exit 1
    fi
    echo "$file"
}

TMUX_TAR=$(fetch "https://github.com/tmux/tmux/releases/download/$TMUX_VERSION/tmux-$TMUX_VERSION.tar.gz" "$TMUX_SHA256")
LIBEVENT_TAR=$(fetch "https://github.com/libevent/libevent/releases/download/release-$LIBEVENT_VERSION/libevent-$LIBEVENT_VERSION.tar.gz" "$LIBEVENT_SHA256")
UTF8PROC_TAR=$(fetch "https://github.com/JuliaStrings/utf8proc/releases/download/v$UTF8PROC_VERSION/utf8proc-$UTF8PROC_VERSION.tar.gz" "$UTF8PROC_SHA256")

JOBS=$(sysctl -n hw.ncpu)
# Nothing stale or half-built may be left where build-app.sh picks tmux up.
rm -rf "$WORK" "$OUT"

for arch in "${ARCHS[@]}"; do
    echo "== Building for $arch"
    dir="$WORK/$arch"
    prefix="$dir/prefix"
    mkdir -p "$dir" "$prefix"
    export CC="clang -arch $arch"
    export CFLAGS="-O2 -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
    host="$arch-apple-darwin"
    [ "$arch" = arm64 ] && host=aarch64-apple-darwin
    # Only our own prefix is visible to pkg-config, so nothing from Homebrew gets linked in.
    export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
    export PKG_CONFIG_PATH=""

    tar -xzf "$LIBEVENT_TAR" -C "$dir"
    (cd "$dir/libevent-$LIBEVENT_VERSION" &&
        ./configure --host="$host" --prefix="$prefix" --disable-shared --enable-static --disable-openssl \
            --disable-samples --disable-libevent-regress --disable-debug-mode >/dev/null &&
        make -j"$JOBS" >/dev/null && make install >/dev/null)

    tar -xzf "$UTF8PROC_TAR" -C "$dir"
    (cd "$dir/utf8proc-$UTF8PROC_VERSION" &&
        make -j"$JOBS" CC="$CC" CFLAGS="$CFLAGS" libutf8proc.a >/dev/null &&
        mkdir -p "$prefix/lib" "$prefix/include" &&
        cp libutf8proc.a "$prefix/lib/" && cp utf8proc.h "$prefix/include/")

    tar -xzf "$TMUX_TAR" -C "$dir"
    (cd "$dir/tmux-$TMUX_VERSION" &&
        ./configure --host="$host" --enable-utf8proc --disable-jemalloc --disable-dependency-tracking \
            CPPFLAGS="-I$prefix/include" LDFLAGS="-L$prefix/lib" \
            LIBEVENT_CORE_CFLAGS="-I$prefix/include" LIBEVENT_CORE_LIBS="$prefix/lib/libevent_core.a" \
            LIBEVENT_CFLAGS="-I$prefix/include" LIBEVENT_LIBS="$prefix/lib/libevent.a" \
            LIBUTF8PROC_CFLAGS="-I$prefix/include" LIBUTF8PROC_LIBS="$prefix/lib/libutf8proc.a" >/dev/null &&
        make -j"$JOBS" >/dev/null)
    cp "$dir/tmux-$TMUX_VERSION/tmux" "$dir/tmux"
done

UNIVERSAL="$WORK/tmux"
lipo -create "$WORK/arm64/tmux" "$WORK/x86_64/tmux" -output "$UNIVERSAL"
strip -x "$UNIVERSAL"

# The bundle must run on any Mac: both architectures, and only system libraries.
archs=$(lipo -archs "$UNIVERSAL")
for arch in "${ARCHS[@]}"; do
    [[ " $archs " == *" $arch "* ]] || { echo "Missing $arch in the built tmux ($archs)" >&2; exit 1; }
done
# Indented lines are the libraries; the unindented ones name the file and architecture.
if otool -L "$UNIVERSAL" | grep -E '^[[:space:]]' | grep -vE '^[[:space:]]+(/usr/lib/|/System/)'; then
    echo "The built tmux links a library outside macOS (above)" >&2
    exit 1
fi

# Only a binary that passed the checks reaches build/tmux.
mkdir -p "$OUT"
mv "$UNIVERSAL" "$OUT/tmux"
echo "$TMUX_VERSION" > "$OUT/VERSION"
echo "Built $OUT/tmux ($archs)"
