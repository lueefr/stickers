#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WHATSAPP_DIR="$ROOT/android/whatsapp"
AAR_DIR="$ROOT/android/app/libs"

: "${ANDROID_HOME:?ANDROID_HOME must point to the Android SDK}"
if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  NDK_DIR="$ANDROID_HOME/ndk"
  if [[ -d "$NDK_DIR" ]]; then
    NDK_VERSION="$(find "$NDK_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n1)"
    if [[ -n "$NDK_VERSION" ]]; then
      export ANDROID_NDK_HOME="$NDK_DIR/$NDK_VERSION"
    fi
  fi
fi
: "${ANDROID_NDK_HOME:?ANDROID_NDK_HOME must point to an installed Android NDK}"

export PATH="$(go env GOPATH)/bin:$PATH"
go install golang.org/x/mobile/cmd/gomobile@latest
go install golang.org/x/mobile/cmd/gobind@latest
gomobile init

if [[ ! -f "$WHATSAPP_DIR/go.mod" ]]; then
  echo "WhatsApp Go module not found: $WHATSAPP_DIR" >&2
  exit 1
fi

mkdir -p "$AAR_DIR"
cd "$WHATSAPP_DIR"
go mod tidy
go test ./...
gomobile bind \
  -target=android \
  -androidapi 24 \
  -javapkg de.loicezt.stickers.whatsapp \
  -o "$AAR_DIR/whatsmeow.aar" \
  ./mobile
