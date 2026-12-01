#!/bin/zsh
# swiftc wrapper. Some Command Line Tools releases ship two modulemaps that both define
# 'SwiftBridging', which breaks every Foundation import. If that bug is present, hide the
# duplicate with a VFS overlay (no system files are modified).
set -e
DUP=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
EXTRA=()
if [[ -f $DUP && -f ${DUP:h}/bridging.modulemap ]] && grep -q "module SwiftBridging" $DUP; then
  FIX=$(cd "$(dirname "$0")/.." && pwd)/.build/toolchain-fix
  mkdir -p $FIX && : > $FIX/empty.modulemap
  cat > $FIX/overlay.yaml <<YAML
{"version":0,"case-sensitive":"false","roots":[{"type":"file","name":"$DUP","external-contents":"$FIX/empty.modulemap"}]}
YAML
  EXTRA=(-vfsoverlay $FIX/overlay.yaml -Xcc -ivfsoverlay -Xcc $FIX/overlay.yaml)
fi
exec swiftc $EXTRA "$@"
