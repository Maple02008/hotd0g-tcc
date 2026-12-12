#!/bin/bash
# 本地（macOS）一键出包： bash scripts/build-local.sh
set -euo pipefail
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || { echo "缺少 xcodegen： brew install xcodegen"; exit 1; }

xcodegen generate --spec project.yml
mkdir -p out
xcodebuild -project Hotd0gTCC.xcodeproj -target Hotd0gTCC -configuration Release \
  -sdk iphoneos SYMROOT="$PWD/out/build" OBJROOT="$PWD/out/obj" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  ONLY_ACTIVE_ARCH=NO ARCHS=arm64

APP="out/build/Release-iphoneos/Hotd0gTCC.app"
rm -rf out/pkg && mkdir -p out/pkg/Payload
cp -R "$APP" out/pkg/Payload/
( cd out/pkg && zip -qry ../Hotd0gTCC-unsigned.ipa Payload )

if command -v ldid >/dev/null; then
  rm -rf out/pkg2 && mkdir -p out/pkg2
  cp -R out/pkg/Payload out/pkg2/Payload
  ldid -S"$PWD/Support/Hotd0gTCC.entitlements" out/pkg2/Payload/Hotd0gTCC.app/Hotd0gTCC
  ( cd out/pkg2 && zip -qry ../Hotd0gTCC-trollstore.ipa Payload )
fi

ls -lh out/*.ipa
