#!/bin/zsh
# Builds Rover (Release) with its widget and share extension, and installs it on the iPhone
# (connected by cable or on the same Wi-Fi, unlocked, with Developer Mode on). Signed through
# the Apple account in Xcode (Config.xcconfig's team). ROVER_IPHONE picks another device from
# `xcrun devicectl list devices`.
set -euo pipefail
cd "${0:A:h}/.."
device=${ROVER_IPHONE:-00008150-0018395C0A47801C}
xcodegen -q
xcodebuild -project Rover.xcodeproj -scheme Rover -configuration Release -destination "id=$device" \
  -derivedDataPath build/iphone -allowProvisioningUpdates -quiet CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD) build
xcrun devicectl device install app --device $device build/iphone/Build/Products/Release-iphoneos/Rover.app 2>&1 \
  | grep -E "installed|error|Error" || true
