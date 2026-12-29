#!/usr/bin/env bash
# Shared environment setup and helpers for build_openssl.sh / build_ffmpeg.sh.
# Conventions follow Javernaut/ffmpeg-android-maker, Android NDK docs,
# and OpenSSL NOTES-ANDROID.md.

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR="$PROJECT_ROOT/src"
BUILD_DIR="$PROJECT_ROOT/build"
OUTPUT_DIR="$PROJECT_ROOT/libs"

# Override via environment, e.g. NDK=/path/to/ndk ANDROID_API=24 JOBS=8 ./build_openssl.sh all
# Empty by default so detect_ndk() can auto-discover the SDK NDK.
NDK="${NDK:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}}"
ANDROID_API="${ANDROID_API:-22}"

log()  { printf '\n\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARNING:\033[0m %s\n' "$*" >&2; }
die()  { printf '\n\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

trap 'die "Build failed at line ${LINENO}: ${BASH_COMMAND}"' ERR

# ABI|OpenSSL target|FFmpeg arch|Clang target triple
SUPPORTED_ABIS=(
    "arm64-v8a|android-arm64|arm64|aarch64-linux-android"
    "x86_64|android-x86_64|x86_64|x86_64-linux-android"
)

usage() {
    cat <<EOF
Usage: $(basename "$0") <arm64-v8a|x86_64|all>

Environment variables:
  NDK=/path/to/android-ndk   Android NDK root (or ANDROID_NDK_HOME / ANDROID_NDK_ROOT)
  ANDROID_API=22             Minimum Android API level (21+ required for 64-bit ABIs)
  JOBS=N                     Parallel make jobs (default: CPU core count)
  VERBOSE=1                  Print full compiler/linker commands
EOF
}

require_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die "Required tool not found: $tool"
    done
}

detect_host_tag() {
    local os arch
    os="$(uname -s)"
    arch="$(uname -m)"
    case "$os" in
        Darwin)
            case "$arch" in
                arm64|aarch64) echo "darwin-aarch64" ;;
                *)             echo "darwin-x86_64" ;;
            esac ;;
        Linux)
            case "$arch" in
                aarch64|arm64) echo "linux-aarch64" ;;
                *)             echo "linux-x86_64" ;;
            esac ;;
        MINGW*|MSYS*|CYGWIN*)
            case "$arch" in
                x86_64) echo "windows-x86_64" ;;
                *)      echo "windows" ;;
            esac ;;
        *) die "Unsupported host OS: $os" ;;
    esac
}

detect_jobs() {
    if command -v sysctl >/dev/null 2>&1 && sysctl -n hw.physicalcpu 2>/dev/null; then
        return 0
    elif command -v nproc >/dev/null 2>&1; then
        nproc
    else
        echo 4
    fi
}

detect_ndk() {
    # An explicit NDK / ANDROID_NDK_HOME / ANDROID_NDK_ROOT always wins.
    if [[ -n "$NDK" ]]; then
        return 0
    fi

    # Otherwise try the newest side-by-side NDK installed by Android Studio.
    local sdk latest
    for sdk in "${ANDROID_SDK_HOME:-}" "${ANDROID_HOME:-}" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
        if [[ -n "$sdk" && -d "$sdk/ndk" ]]; then
            latest="$(find "$sdk/ndk" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -n 1 || true)"
            if [[ -n "$latest" ]]; then
                NDK="$latest"
                return 0
            fi
        fi
    done
    NDK="$HOME/Program/android-ndk-r28c"
}

setup_ndk() {
    detect_ndk
    [[ -d "$NDK" ]] || die "NDK not found: $NDK (set NDK or ANDROID_NDK_HOME)"
    [[ -f "$NDK/source.properties" ]] || warn "$NDK does not contain source.properties; is it an Android NDK?"

    local host_tag
    host_tag="$(detect_host_tag)"
    if [[ -d "$NDK/toolchains/llvm/prebuilt/$host_tag" ]]; then
        TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$host_tag"
    elif [[ "$host_tag" == darwin-aarch64 && -d "$NDK/toolchains/llvm/prebuilt/darwin-x86_64" ]]; then
        # NDK < r27 has no native Apple Silicon toolchain
        TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/darwin-x86_64"
    elif [[ "$host_tag" == linux-aarch64 && -d "$NDK/toolchains/llvm/prebuilt/linux-x86_64" ]]; then
        TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
    else
        die "No LLVM toolchain found under $NDK/toolchains/llvm/prebuilt ($host_tag)"
    fi

    SYSROOT="$TOOLCHAIN/sysroot"
    export ANDROID_NDK_ROOT="$NDK"
    export ANDROID_NDK_HOME="$NDK"
    export PATH="$TOOLCHAIN/bin:$PATH"

    JOBS="${JOBS:-$(detect_jobs)}"
    [[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || die "JOBS must be a positive integer: $JOBS"
    VERBOSE="${VERBOSE:-0}"
    log "NDK=$NDK  TOOLCHAIN=$TOOLCHAIN  API=$ANDROID_API  JOBS=$JOBS"
}

select_abis() {
    local target="${1:-}"
    [[ -n "$target" ]] || { usage; exit 1; }

    SELECTED_ABIS=()
    if [[ "$target" == "all" ]]; then
        SELECTED_ABIS=("${SUPPORTED_ABIS[@]}")
        return 0
    fi
    local entry
    for entry in "${SUPPORTED_ABIS[@]}"; do
        if [[ "${entry%%|*}" == "$target" ]]; then
            SELECTED_ABIS=("$entry")
            return 0
        fi
    done
    die "Unsupported ABI: $target (supported: arm64-v8a, x86_64, all)"
}

set_abi_vars() {
    IFS='|' read -r ABI OPENSSL_TARGET FFMPEG_ARCH CLANG_TARGET <<< "$1"
}

download_and_extract() {
    local url="$1" archive="$2" dest="$3"
    local marker="$dest/.extracted"

    mkdir -p "$(dirname "$archive")"
    if [[ ! -s "$archive" ]]; then
        log "Downloading $url"
        curl -fL --retry 3 --connect-timeout 20 -o "$archive.part" "$url" \
            || die "Download failed: $url"
        mv -f "$archive.part" "$archive"
    fi

    if [[ ! -f "$marker" || "$archive" -nt "$marker" ]]; then
        log "Extracting $(basename "$archive") to $dest"
        rm -rf "$dest"
        mkdir -p "$dest"
        tar -xf "$archive" -C "$dest" --strip-components=1 \
            || die "Failed to extract $archive"
        touch "$marker"
    else
        log "Using existing sources in $dest"
    fi
}
