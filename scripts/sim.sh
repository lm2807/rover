#!/bin/zsh
# Builds Rover for the iPhone simulator and runs it there. Arguments go to the app
# (see Rover/App/LaunchOptions.swift), e.g. scripts/sim.sh -sampleData.
# ROVER_SIM picks the simulator (default "iPhone 17"). Then scripts/sim-shot.sh takes a screenshot.
set -euo pipefail
cd "${0:A:h}/.."
sim=${ROVER_SIM:-iPhone 17}
xcodegen -q
xcodebuild -project Rover.xcodeproj -scheme Rover -destination "platform=iOS Simulator,name=$sim" \
  -derivedDataPath build/sim -quiet build
xcrun simctl boot "$sim" 2>/dev/null || true
app=build/sim/Build/Products/Debug-iphonesimulator/Rover.app
xcrun simctl install "$sim" $app
id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' $app/Info.plist)
xcrun simctl terminate "$sim" $id 2>/dev/null || true
xcrun simctl launch "$sim" $id "$@" >/dev/null
echo "Rover is running in the $sim simulator"
