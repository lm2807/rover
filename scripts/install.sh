#!/bin/zsh
# Builds Rover (Release) and installs it in /Applications, then opens it.
#
# It's signed the same way as the dev build (Apple Development, Config.xcconfig's
# team), so the installed app keeps the same Keychain tokens, Reminders
# permission, settings and cached tasks: they're tied to the bundle ID and that
# signature, not to where the app lives. No Developer ID or notarizing needed:
# macOS only checks those on apps downloaded from the internet.
set -euo pipefail
cd "${0:A:h}/.."
xcodegen -q
out=build/release
rm -rf $out
# A new build number each commit, or macOS keeps showing the icon it cached.
# The iCloud entitlements need a profile listing this Mac, or it won't launch
# ("Launchd job spawn failed"); building for this Mac (not generic) with device
# registration adds a new Mac to the team.
xcodebuild -project Rover.xcodeproj -scheme Rover -configuration Release -destination 'platform=macOS' \
  -derivedDataPath $out -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet \
  CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD) build
app=$out/Build/Products/Release/Rover.app
codesign --verify --deep --strict $app

# Copied in beside the old one first, so a failed copy leaves Rover as it was.
rm -rf /Applications/.Rover-new.app
ditto $app /Applications/.Rover-new.app
# Quit every running Rover (the installed one, or one started from build/dev) so it saves first.
osascript -e "quit app id \"$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' $app/Contents/Info.plist)\"" 2>/dev/null || true
for _ in {1..20}; do pgrep -xq Rover || break; sleep 0.5; done
pkill -x Rover 2>/dev/null || true
rm -rf /Applications/Rover.app
mv /Applications/.Rover-new.app /Applications/Rover.app
touch /Applications/Rover.app
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# So Spotlight and Launchpad offer the installed Rover, not the dev and release build copies.
for copy in build/dev/Build/Products/Debug/Rover.app $app; do [[ -d $copy ]] && $lsregister -u $copy 2>/dev/null || true; done
$lsregister -f /Applications/Rover.app
open /Applications/Rover.app
echo "Installed $(git rev-parse --short HEAD)$(git diff --quiet HEAD -- Rover project.yml || echo ' plus uncommitted changes') in /Applications"
