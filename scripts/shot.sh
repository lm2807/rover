#!/bin/zsh
# Screenshots Rover's windows, frontmost first, as <name>-1.png, <name>-2.png…
#   scripts/shot.sh build/shots/portrait
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p "$(dirname $1)"
count=0
for window in $(swift scripts/windows.swift Rover); do
  count=$((count + 1))
  screencapture -x -o -l $window "$1-$count.png"
  echo "$1-$count.png"
done
(( count )) || { echo "Rover has no windows open" >&2; exit 1 }
