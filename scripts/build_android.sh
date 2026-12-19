#!/bin/bash
# Local Vault builds only. CI continues to sign with android/key.properties.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ $# -eq 0 || ($# -eq 1 && $1 == -d) ]] || fail "Usage: ./release_build.sh android [-d]"
package=com.anxcye.anxReader.vaultNative
pin="${ANX_ANDROID_CERT_FILE:-$HOME/Library/Application Support/Anx Reader Vault/Signing/android.sha256}"
[[ -s "$pin" ]] || fail "Missing Android signing pin. See docs/android-device.md."
expected=$(tr -d ':\r\n' < "$pin" | tr 'A-F' 'a-f')
[[ $expected =~ ^[a-f0-9]{64}$ ]] || fail "Invalid Android certificate SHA-256 pin."

flutter_cmd=(flutter)
dart_cmd=(dart)
if [[ -f .fvm/env.sh ]]; then
    source .fvm/env.sh
elif [[ -x .fvm/flutter_sdk/bin/flutter ]]; then
    export PATH="$PWD/.fvm/flutter_sdk/bin:$PATH"
elif command -v fvm >/dev/null; then
    flutter_cmd=(fvm flutter)
    dart_cmd=(fvm dart)
fi

if [[ -z "${JAVA_HOME:-}" ]] && command -v brew >/dev/null; then
    jdk="$(brew --prefix)/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
    if [[ -x "$jdk/bin/java" ]]; then export JAVA_HOME="$jdk"; fi
fi
if [[ -n "${JAVA_HOME:-}" ]]; then export PATH="$JAVA_HOME/bin:$PATH"; fi
export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
tools="$ANDROID_HOME/build-tools/36.0.0"
[[ -x "$tools/apksigner" && -x "$tools/aapt" ]] || fail "Install Android SDK Build-Tools 36.0.0."

target=android-arm64
if [[ ${1:-} == -d ]]; then
    adb="$ANDROID_HOME/platform-tools/adb"
    [[ -x "$adb" ]] || fail "Install Android SDK Platform-Tools."
    serial="${ANDROID_SERIAL:-}"
    if [[ -z "$serial" ]]; then
        serial=$("$adb" devices | awk 'NR > 1 && NF >= 2 {print $1}')
        [[ -n "$serial" ]] || fail "No Android device attached."
        [[ "$serial" != *$'\n'* ]] || fail "Multiple devices attached. Set ANDROID_SERIAL."
    fi
    device=("$adb" -s "$serial")
    [[ $("${device[@]}" get-state) == device ]] || fail "Unlock the device and authorize USB debugging."
    # Bind the same device for the whole build, including after a USB reconnect.
    abi=$("${device[@]}" shell getprop ro.product.cpu.abi | tr -d '\r')
    case "$abi" in
        arm64-v8a) target=android-arm64 ;;
        armeabi-v7a) target=android-arm ;;
        x86_64) target=android-x64 ;;
        *) fail "Unsupported Android ABI: $abi" ;;
    esac
fi

"${flutter_cmd[@]}" pub get --enforce-lockfile
"${flutter_cmd[@]}" gen-l10n
"${dart_cmd[@]}" run build_runner build
ORG_GRADLE_PROJECT_vaultDeviceCert="$expected" \
    "${flutter_cmd[@]}" build apk --release --no-pub --target-platform "$target"

apk=build/app/outputs/flutter-apk/app-release.apk
actual=$("$tools/apksigner" verify --print-certs "$apk" |
    awk '/^Signer #[0-9]+ certificate SHA-256 digest:/ {print tolower($NF)}')
[[ "$actual" == "$expected" ]] || fail "Unexpected APK signer. Installation stopped."
actual_package=$("$tools/aapt" dump badging "$apk" | sed -n "s/^package: name='\\([^']*\\)'.*/\\1/p")
[[ "$actual_package" == "$package" ]] || fail "Unexpected APK package. Installation stopped."
echo "Verified $package and signing certificate: $apk"

if [[ ${1:-} == -d ]]; then
    # Never uninstall, clear data or force a downgrade to work around a failure.
    "${device[@]}" install -r "$apk"
    "${device[@]}" shell pm path "$package" | grep -q '^package:'
    echo "Installed Anx Reader Vault ($abi)."
fi
