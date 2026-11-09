#!/bin/zsh
# Saves a screenshot of the simulator scripts/sim.sh is running (default build/sim.png).
set -euo pipefail
cd "${0:A:h}/.."
xcrun simctl io "${ROVER_SIM:-iPhone 17}" screenshot "${1:-build/sim.png}" >/dev/null
echo "${1:-build/sim.png}"
