#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ANDROID_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
JNI_LIBS="$ANDROID_ROOT/app/src/main/jniLibs"
SDK_ROOT="${ANDROID_NDK_HOME:-${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}}"
NDK_VERSION="29.0.14206865"

if [[ -z "$SDK_ROOT" ]]; then
    echo "ANDROID_HOME, ANDROID_SDK_ROOT or ANDROID_NDK_HOME must point to the Android SDK/NDK." >&2
    exit 1
fi

if [[ "$SDK_ROOT" == */ndk/* ]]; then
    NDK_ROOT="$SDK_ROOT"
else
    NDK_ROOT="$SDK_ROOT/ndk/$NDK_VERSION"
fi

if [[ ! -d "$NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64/bin" ]]; then
    echo "Android NDK $NDK_VERSION was not found at: $NDK_ROOT" >&2
    echo "Install it with: sdkmanager --install \"ndk;$NDK_VERSION\"" >&2
    exit 1
fi

NDK_BIN="$NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64/bin"
cd "$SCRIPT_DIR"

GO_VERSION="$(go env GOVERSION)"
if [[ "$GO_VERSION" != go1.26* ]]; then
    echo "Go 1.26.x is required by go.mod; found $GO_VERSION." >&2
    exit 1
fi

echo "Running WhatsApp native bridge tests..."
go test -mod=readonly ./...

build_abi() {
    local abi="$1"
    local arch="$2"
    local cc="$3"
    local arm="${4:-}"

    mkdir -p "$JNI_LIBS/$abi"
    echo "Building $abi WhatsApp transport..."
    if [[ -n "$arm" ]]; then
        GOOS=android GOARCH="$arch" GOARM="$arm" CGO_ENABLED=1 \
            CC="$NDK_BIN/$cc" CGO_LDFLAGS="-Wl,-z,max-page-size=16384" \
            go build -mod=readonly -buildmode=c-shared -trimpath -ldflags="-s -w" \
            -o "$JNI_LIBS/$abi/libwa_native.so" .
    else
        GOOS=android GOARCH="$arch" CGO_ENABLED=1 \
            CC="$NDK_BIN/$cc" CGO_LDFLAGS="-Wl,-z,max-page-size=16384" \
            go build -mod=readonly -buildmode=c-shared -trimpath -ldflags="-s -w" \
            -o "$JNI_LIBS/$abi/libwa_native.so" .
    fi
    rm -f "$JNI_LIBS/$abi/libwa_native.h"
}

build_abi "arm64-v8a" "arm64" "aarch64-linux-android24-clang"
build_abi "armeabi-v7a" "arm" "armv7a-linux-androideabi24-clang" "7"
build_abi "x86_64" "amd64" "x86_64-linux-android24-clang"

echo "All WhatsApp native libraries were built successfully."
