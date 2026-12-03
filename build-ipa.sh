#!/bin/bash
# Build TrustStoreHelper and export TRUST_STORE_Helper.ipa on macOS.
# Requires full Xcode (with the iOS SDK) and XcodeGen.
#
# Signing modes:
#   SIGNING_MODE=unsigned  (default) – no code signing; TRUST STORE signs the app
#                                      with the user's Apple ID during USB install.
#   SIGNING_MODE=manual              – sign with an imported certificate/profile.
#                                      Requires IOS_TEAM_ID and a provisioning
#                                      profile already installed on the runner;
#                                      IOS_PROVISIONING_PROFILE_SPECIFIER may be a
#                                      profile UUID or name.
set -euo pipefail

cd "$(dirname "$0")"

SIGNING_MODE="${SIGNING_MODE:-unsigned}"

BUILD_ARGS=(
  -project TrustStoreHelper.xcodeproj
  -scheme TrustStoreHelper
  -sdk iphoneos
  -configuration Release
  -derivedDataPath build
)

case "$SIGNING_MODE" in
  unsigned)
    SIGN_ARGS=(
      CODE_SIGNING_ALLOWED=NO
      CODE_SIGNING_REQUIRED=NO
      CODE_SIGN_IDENTITY=""
    )
    echo "[signing] unsigned build (desktop signs at install time)"
    ;;
  manual)
    : "${IOS_TEAM_ID:?IOS_TEAM_ID is required when SIGNING_MODE=manual}"
    : "${IOS_PROVISIONING_PROFILE_SPECIFIER:?IOS_PROVISIONING_PROFILE_SPECIFIER is required when SIGNING_MODE=manual}"
    SIGN_ARGS=(
      CODE_SIGN_STYLE=Manual
      CODE_SIGNING_ALLOWED=YES
      CODE_SIGNING_REQUIRED=YES
      DEVELOPMENT_TEAM="$IOS_TEAM_ID"
      CODE_SIGN_IDENTITY="${IOS_SIGNING_IDENTITY:-Apple Distribution}"
      PROVISIONING_PROFILE_SPECIFIER="$IOS_PROVISIONING_PROFILE_SPECIFIER"
    )
    echo "[signing] manual build (team=$IOS_TEAM_ID, profile=$IOS_PROVISIONING_PROFILE_SPECIFIER)"
    ;;
  *)
    echo "Unknown SIGNING_MODE='$SIGNING_MODE' (expected: unsigned | manual)" >&2
    exit 2
    ;;
esac

echo "[1/5] xcodegen generate"
xcodegen generate

echo "[2/5] xcodebuild ($SIGNING_MODE)"
rm -rf build Payload TRUST_STORE_Helper.ipa
xcodebuild "${BUILD_ARGS[@]}" "${SIGN_ARGS[@]}"

APP_PATH="build/Build/Products/Release-iphoneos/TrustStoreHelper.app"
if [ ! -f "$APP_PATH/TrustStoreHelper" ]; then
  echo "Build product missing: $APP_PATH/TrustStoreHelper" >&2
  exit 3
fi

echo "[3/5] Payload"
mkdir -p Payload
cp -R "$APP_PATH" Payload/

echo "[4/5] zip -> TRUST_STORE_Helper.ipa"
zip -qry TRUST_STORE_Helper.ipa Payload

echo "[5/5] verify"
unzip -l TRUST_STORE_Helper.ipa | grep -q "Payload/TrustStoreHelper.app/TrustStoreHelper" || {
  echo "Packaged IPA is missing Payload/TrustStoreHelper.app/TrustStoreHelper" >&2
  exit 4
}
shasum -a 256 TRUST_STORE_Helper.ipa

echo "Done: $(pwd)/TRUST_STORE_Helper.ipa"
