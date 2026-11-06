#!/bin/zsh
# Builds Rover (Debug) and runs it. Arguments go to the app (see
# Rover/App/LaunchOptions.swift); output goes to build/dev.log.
#
#   scripts/dev.sh                         your real sources
#   scripts/dev.sh -sampleData             made-up tasks, nothing saved or sent
#   scripts/dev.sh -sampleData -sampleStates -select dentist
#
# Then scripts/shot.sh takes a screenshot.
set -euo pipefail
cd "${0:A:h}/.."
xcodegen -q
mkdir -p build && : > build/dev.log
xcodebuild -project Rover.xcodeproj -scheme Rover -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/dev -allowProvisioningUpdates -quiet build
pkill -x Rover && sleep 1 || true
open -n build/dev/Build/Products/Debug/Rover.app --stdout build/dev.log --stderr build/dev.log --args "$@"
echo "Rover is running; its log is build/dev.log"
