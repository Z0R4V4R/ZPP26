#!/bin/zsh
# Builds "Marin Trail Project.app". Usage: ./build.sh [--run]
set -e
cd "$(dirname "$0")"

if [[ ! -f Resources/trails.json || ! -f Resources/roads.json ]]; then
  ./tools/update_data.sh
fi

APP="build/Marin Trail Project.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

tools/swiftc.sh -O -target $(uname -m)-apple-macos13.0 \
  Sources/*.swift -o "$APP/Contents/MacOS/MarinTrailProject"

cp Resources/Info.plist "$APP/Contents/Info.plist"
# Lets the app save trail edits to data/edits.json in this project folder.
plutil -insert MarinTrailProjectDir -string "$PWD" "$APP/Contents/Info.plist"
cp Resources/trails.json Resources/roads.json Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP" >/dev/null 2>&1

echo "Built $APP"
[[ $1 == --run ]] && open "$APP"
true
