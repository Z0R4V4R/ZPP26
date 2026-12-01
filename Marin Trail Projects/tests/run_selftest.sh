#!/bin/zsh
# Builds a self-test variant of Marin Trail Project, runs it against a temporary edits file, and reports results.
set -e
cd "$(dirname "$0")/.."
APP=.build/MarinTrailSelfTest.app
rm -rf $APP && mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
tools/swiftc.sh -O -D SELFTEST -target $(uname -m)-apple-macos13.0 Sources/*.swift tests/*.swift \
  -o $APP/Contents/MacOS/MarinTrailProject
sed 's/com.marintrailproject.mtbmap/com.marintrailproject.selftest/' Resources/Info.plist > $APP/Contents/Info.plist
cp Resources/trails.json Resources/roads.json $APP/Contents/Resources/
codesign --force --sign - $APP >/dev/null 2>&1
TMP=$(mktemp -d)
mkdir -p $TMP/planner
MARINTRAIL_DATA_DIR=$TMP/planner MARINTRAIL_CACHE_DIR=$PWD/data/cache MARINTRAIL_EDITS_PATH=$TMP/trails.json MARINTRAIL_SNAPSHOT=${MARINTRAIL_SNAPSHOT:-} MARINTRAIL_PLANNER_SNAPSHOT=${MARINTRAIL_PLANNER_SNAPSHOT:-} $APP/Contents/MacOS/MarinTrailProject
STATUS=$?
rm -rf $TMP
exit $STATUS
