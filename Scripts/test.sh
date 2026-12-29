#!/usr/bin/env bash
# Runs the ToneTapCore test suite. On Command Line Tools-only installs,
# Swift Testing lives in the CLT frameworks directory rather than the default
# framework search path, so add it explicitly when present.
set -euo pipefail
cd "$(dirname "$0")/.."

CLT_FRAMEWORKS="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
CLT_LIBS="/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
if [[ -d "$CLT_FRAMEWORKS/Testing.framework" ]]; then
  exec swift test \
    -Xswiftc -F"$CLT_FRAMEWORKS" \
    -Xlinker -F"$CLT_FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$CLT_FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$CLT_LIBS" \
    "$@"
else
  exec swift test "$@"
fi
