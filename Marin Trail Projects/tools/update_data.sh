#!/bin/zsh
# Rebuilds Resources/trails.json. Pass --refresh to re-download OpenStreetMap data.
set -e
cd "$(dirname "$0")/.."
mkdir -p .build
tools/swiftc.sh -O tools/build_trail_data/main.swift Sources/Elevation.swift -o .build/build_trail_data
.build/build_trail_data "$PWD" "$@"
