#!/bin/zsh
# Rebuilds Resources/AppIcon.icns from Resources/icon/topo-original.png.
set -e
cd "$(dirname "$0")/.."
mkdir -p .build
tools/swiftc.sh -O tools/make_icon.swift -o .build/make_icon
.build/make_icon "$PWD"

SET=.build/AppIcon.iconset
rm -rf $SET && mkdir -p $SET
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/icon/AppIcon-1024.png --out $SET/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/icon/AppIcon-1024.png --out $SET/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $SET -o Resources/AppIcon.icns
echo "Wrote Resources/AppIcon.icns"
