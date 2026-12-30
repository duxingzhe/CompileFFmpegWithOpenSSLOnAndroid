#!/usr/bin/env bash
# Cross-compile OpenSSL (shared) for Android ABI(s).
# Usage: ./build_openssl.sh <arm64-v8a|x86_64|all>
# Common options and environment variables are described in common.sh.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

OPENSSL_VERSION="${OPENSSL_VERSION:-4.1.1}"
OPENSSL_URL="https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz"

select_abis "${1:-}"
require_tools curl tar make perl
setup_ndk

ARCHIVE="$SOURCE_DIR/openssl-${OPENSSL_VERSION}.tar.gz"
SRC="$SOURCE_DIR/openssl-android"
download_and_extract "$OPENSSL_URL" "$ARCHIVE" "$SRC"

[[ ! -f "$SRC/configdata.pm" ]] || die "In-source build found in $SRC; remove configdata.pm before using out-of-tree builds"

for entry in "${SELECTED_ABIS[@]}"; do
    set_abi_vars "$entry"
    log "Building OpenSSL ${OPENSSL_VERSION} for ${ABI} (API ${ANDROID_API})"

    WORK_DIR="$BUILD_DIR/openssl/$ABI"
    OUT_LIB="$OUTPUT_DIR/openssl/lib/$ABI"
    OUT_INC="$OUTPUT_DIR/openssl/include/$ABI"

    # Each ABI gets its own out-of-tree build directory: no make clean,
    # no interference between ABIs, safe to re-run.
    rm -rf "$WORK_DIR" "$OUT_LIB" "$OUT_INC"
    mkdir -p "$WORK_DIR" "$OUT_LIB" "$OUT_INC" "$OUT_LIB/pkgconfig"

    (
        cd "$WORK_DIR"
        # Per OpenSSL NOTES-ANDROID.md: ANDROID_NDK_ROOT + NDK clang on PATH,
        # Configure derives the target compiler from -D__ANDROID_API__=N.
        "$SRC/Configure" "$OPENSSL_TARGET" \
            -U__ANDROID_API__ -D__ANDROID_API__="$ANDROID_API" \
            -Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384 \
            shared no-ssl3 no-comp no-engine no-apps no-tests \
            || die "OpenSSL Configure failed for $ABI"

        # Android's linker cannot load versioned .so names (libssl.so.3).
        # SHLIB_VERSION_NUMBER= produces plain libssl.so / libcrypto.so with
        # matching DT_SONAME (OpenSSL 3.x).
        make -j"$JOBS" ${VERBOSE:+V=1} SHLIB_VERSION_NUMBER= build_libs
    )

    for lib in libcrypto.so libssl.so; do
        [[ -f "$WORK_DIR/$lib" ]] || die "Expected $lib not found in $WORK_DIR"
        cp -Lf "$WORK_DIR/$lib" "$OUT_LIB/"
    done
    "$TOOLCHAIN/bin/llvm-strip" --strip-unneeded "$OUT_LIB/libcrypto.so" "$OUT_LIB/libssl.so"

    # Generated headers live in the build dir; static headers in the source dir.
    cp -R "$SRC/include/." "$OUT_INC/"
    if [[ -d "$WORK_DIR/include" ]]; then
        cp -R "$WORK_DIR/include/." "$OUT_INC/"
    fi
    find "$OUT_INC" -name '*.in' -delete

    # pkg-config metadata so FFmpeg (and other projects) can detect OpenSSL reliably.
    cat > "$OUT_LIB/pkgconfig/libcrypto.pc" <<EOF
prefix=$OUTPUT_DIR/openssl
libdir=$OUT_LIB
includedir=$OUT_INC

Name: libcrypto
Description: OpenSSL crypto library
Version: $OPENSSL_VERSION
Libs: -L\${libdir} -lcrypto
Cflags: -I\${includedir}
EOF
    cat > "$OUT_LIB/pkgconfig/libssl.pc" <<EOF
prefix=$OUTPUT_DIR/openssl
libdir=$OUT_LIB
includedir=$OUT_INC

Name: libssl
Description: OpenSSL SSL/TLS library
Version: $OPENSSL_VERSION
Requires: libcrypto
Libs: -L\${libdir} -lssl
Cflags: -I\${includedir}
EOF
    cat > "$OUT_LIB/pkgconfig/openssl.pc" <<EOF
prefix=$OUTPUT_DIR/openssl
libdir=$OUT_LIB
includedir=$OUT_INC

Name: OpenSSL
Description: Secure Sockets Layer and cryptography libraries
Version: $OPENSSL_VERSION
Requires: libssl libcrypto
EOF

    log "OpenSSL for $ABI -> $OUT_LIB and $OUT_INC"
done
