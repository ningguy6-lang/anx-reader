#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

case "${1:-}" in
    android) shift; exec /bin/bash scripts/build_android.sh "$@" ;;
    -h|--help) echo "usage: $0 {macos|android} [-d]"; exit 0 ;;
esac

case "$*" in
    macos|"macos -d") ;;
    *) echo "usage: $0 {macos|android} [-d]" >&2; exit 1 ;;
esac

pin="$HOME/Library/Application Support/Anx Reader Vault/Signing/identity.sha1"
if [[ ! -r "$pin" ]] || ! read -r identity < "$pin" || [[ ! "$identity" =~ ^[A-F0-9]{40}$ ]]; then
    echo "Missing or invalid Vault signing certificate fingerprint: $pin" >&2
    exit 1
fi

if [[ -f .fvm/env.sh ]]; then
    source .fvm/env.sh
    flutter build macos --release
elif command -v fvm >/dev/null; then
    fvm flutter build macos --release
else
    flutter build macos --release
fi

app="build/macos/Build/Products/Release/Anx Reader.app"
# Flutter can refresh App.framework without updating the previous outer seal.
# Check each embedded component first, then seal and verify the complete app.
for component in "$app"/Contents/Frameworks/*; do
    codesign --verify --deep --strict "$component"
done
# Pin the local certificate, never pick an identity by name or create a new one.
codesign --force --sign "$identity" --timestamp=none \
    --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict \
    -R="identifier \"com.anxcye.anxReader.vaultNative\" and certificate leaf = H\"$identity\"" "$app"
if [[ ${2:-} == -d ]]; then
    xcrun swift scripts/install_macos.swift "$app" /Applications
fi
