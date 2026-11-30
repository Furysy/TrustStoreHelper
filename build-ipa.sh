#!/bin/bash
# بناء TrustStoreHelper وتصدير TRUST_STORE_Helper.ipa على macOS.
# يتطلب تثبيت Xcode الكامل (مع iOS SDK) و XcodeGen.
set -euo pipefail

cd "$(dirname "$0")"

echo "[1/4] xcodegen generate"
xcodegen generate

echo "[2/4] xcodebuild (unsigned)"
rm -rf build Payload TRUST_STORE_Helper.ipa
xcodebuild \
  -project TrustStoreHelper.xcodeproj \
  -scheme TrustStoreHelper \
  -sdk iphoneos \
  -configuration Release \
  CODE_SIGNING_ALLOWED=NO \
  -derivedDataPath build

echo "[3/4] Payload"
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/TrustStoreHelper.app Payload/

echo "[4/4] zip -> TRUST_STORE_Helper.ipa"
zip -qr TRUST_STORE_Helper.ipa Payload

echo "Done: $(pwd)/TRUST_STORE_Helper.ipa"
