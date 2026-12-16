#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_PATH="$ROOT_DIR/AgentsLab.xcodeproj"
BUILD_DIR="$ROOT_DIR/build"
ARCHIVE_DIR="$BUILD_DIR/Release-iphoneos"
IPA_OUT="/Users/krishnapandey/Documents/AgentLab/Agents Lab.ipa"

if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if ! xcodebuild -version >/dev/null 2>&1; then
  echo "Error: Full Xcode (with iOS SDK) is required to build an .ipa."
  echo "Install Xcode from the Mac App Store, run 'sudo xcode-select -s /Applications/Xcode.app/Contents/Developer', and re-run this script."
  exit 1
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/Payload"

xcodebuild \
  -project "$PROJECT_PATH" \
  -scheme "AgentsLab" \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  CONFIGURATION_BUILD_DIR="$ARCHIVE_DIR" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

cp -R "$ARCHIVE_DIR/Agents Lab.app" "$BUILD_DIR/Payload/Agents Lab.app"
(cd "$BUILD_DIR" && zip -qry "$IPA_OUT" Payload)

echo "Created $IPA_OUT (unsigned .ipa ready for AltStore / Sideloadly / TrollStore / Xcode signing)"
