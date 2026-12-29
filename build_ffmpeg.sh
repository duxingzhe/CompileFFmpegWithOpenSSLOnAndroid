#!/usr/bin/env bash
# Cross-compile FFmpeg with OpenSSL for Android ABI(s).
# Usage: ./build_ffmpeg.sh <arm64-v8a|x86_64|all>
# Build OpenSSL first: ./build_openssl.sh <arm64-v8a|x86_64|all>
# Common options and environment variables are described in common.sh.

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

FFMPEG_VERSION="${FFMPEG_VERSION:-8.0}"
FFMPEG_URL="https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.bz2"
PATCH_FILE="$PROJECT_ROOT/patches/patch_fix_ffmpeg_lib_name.txt"
FFMPEG_COMPONENTS=(libavcodec libavdevice libavfilter libavformat libavutil libswresample libswscale)

select_abis "${1:-}"
require_tools curl tar make patch pkg-config
setup_ndk

ARCHIVE="$SOURCE_DIR/ffmpeg-${FFMPEG_VERSION}.tar.bz2"
SRC="$SOURCE_DIR/ffmpeg-android"
download_and_extract "$FFMPEG_URL" "$ARCHIVE" "$SRC"

# Android cannot load versioned .so names (e.g. libavcodec.so.61).
# Apply the configure patch only once per extracted source tree.
if ! grep -Fq "SLIBNAME_WITH_MAJOR='\$(SLIBPREF)\$(FULLNAME)-\$(LIBMAJOR)\$(SLIBSUF)'" "$SRC/configure"; then
    log "Patching FFmpeg configure for Android library names"
    (cd "$SRC" && patch -p0 --forward -i "$PATCH_FILE") \
        || die "Failed to apply $PATCH_FILE to $SRC/configure"
fi

for entry in "${SELECTED_ABIS[@]}"; do
    set_abi_vars "$entry"
    log "Building FFmpeg ${FFMPEG_VERSION} for ${ABI} (API ${ANDROID_API})"

    OPENSSL_LIB_DIR="$OUTPUT_DIR/openssl/lib/$ABI"
    OPENSSL_INC_DIR="$OUTPUT_DIR/openssl/include/$ABI"
    [[ -f "$OPENSSL_LIB_DIR/libssl.so" && -f "$OPENSSL_INC_DIR/openssl/ssl.h" ]] \
        || die "OpenSSL is not built for $ABI; run: ./build_openssl.sh $ABI"

    WORK_DIR="$BUILD_DIR/ffmpeg/$ABI"
    OUT_LIB="$OUTPUT_DIR/ffmpeg/lib/$ABI"
    OUT_INC="$OUTPUT_DIR/ffmpeg/include/$ABI"

    rm -rf "$WORK_DIR" "$OUT_LIB" "$OUT_INC"
    mkdir -p "$WORK_DIR" "$OUT_LIB" "$OUT_INC"

    CC="$TOOLCHAIN/bin/${CLANG_TARGET}${ANDROID_API}-clang"
    CXX="$TOOLCHAIN/bin/${CLANG_TARGET}${ANDROID_API}-clang++"

    # x86_64 standalone assembly needs host nasm; fall back gracefully if absent.
    X86ASM_FLAG=""
    if [[ "$FFMPEG_ARCH" == "x86_64" ]] && ! command -v nasm >/dev/null 2>&1; then
        warn "nasm not found; adding --disable-x86asm for $ABI (install nasm for full asm optimizations)"
        X86ASM_FLAG="--disable-x86asm"
    fi

    (
        cd "$WORK_DIR"
        PKG_CONFIG_LIBDIR="$OPENSSL_LIB_DIR/pkgconfig" \
        "$SRC/configure" \
            --prefix="$BUILD_DIR/ffmpeg/install/$ABI" \
            --incdir="$OUT_INC" \
            --libdir="$OUT_LIB" \
            --target-os=android \
            --enable-cross-compile \
            --arch="$FFMPEG_ARCH" \
            --sysroot="$SYSROOT" \
            --cc="$CC" \
            --cxx="$CXX" \
            --ld="$CC" \
            --as="$CC" \
            --ar="$TOOLCHAIN/bin/llvm-ar" \
            --nm="$TOOLCHAIN/bin/llvm-nm" \
            --ranlib="$TOOLCHAIN/bin/llvm-ranlib" \
            --strip="$TOOLCHAIN/bin/llvm-strip" \
            --cross-prefix="$TOOLCHAIN/bin/llvm-" \
            --pkg-config="$(command -v pkg-config)" \
            --extra-cflags="-Os -fPIC -DANDROID -D__ANDROID_API__=$ANDROID_API -I${OPENSSL_INC_DIR}" \
            --extra-ldflags="-Wl,-z,max-page-size=16384 -L${OPENSSL_LIB_DIR}" \
            --extra-libs="-lssl -lcrypto -llog -ldl -lz" \
            --enable-shared \
            --disable-static \
            --enable-pic \
            --disable-programs \
            --disable-doc \
            --disable-symver \
            --disable-vulkan \
            --enable-gpl \
            --enable-nonfree \
            --enable-openssl \
            --enable-zlib \
            --enable-small \
            --disable-encoders \
            --enable-encoder=png \
            --disable-muxers \
            --disable-bsfs \
            --disable-indevs \
            --disable-outdevs \
            --disable-devices \
            --enable-protocol=file,ftp,http,https,httpproxy,hls,mmsh,mmst,pipe,rtmp,rtmps,rtmpt,rtmpts,rtp,sctp,srtp,tcp,udp \
            $X86ASM_FLAG \
            ${ADDITIONAL_CONFIGURE_FLAGS:-} \
            || die "FFmpeg configure failed for $ABI; see $WORK_DIR/config.log"

        make -j"$JOBS" ${VERBOSE:+V=1} install
    )

    # Preserve the legacy per-library layout (libs/ffmpeg/lib/<component>/<ABI>).
    local component
    for component in "${FFMPEG_COMPONENTS[@]}"; do
        mkdir -p "$OUTPUT_DIR/ffmpeg/lib/$component/$ABI"
        cp -f "$OUT_LIB"/"$component"*.so "$OUTPUT_DIR/ffmpeg/lib/$component/$ABI/"
    done

    log "FFmpeg for $ABI -> $OUT_LIB and $OUT_INC"
done
