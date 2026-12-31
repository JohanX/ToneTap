#!/usr/bin/env bash
# Runs the ToneTapCore test suite. Only when xcode-select points at a
# Command Line Tools-only install do we add its Testing.framework search paths;
# Xcode and custom toolchains provide Swift Testing through the active toolchain.
set -euo pipefail
cd "$(dirname "$0")/.."

DEVELOPER_PATH="$(xcode-select -p 2>/dev/null || true)"
case "$DEVELOPER_PATH" in
  /Library/Developer/CommandLineTools|/Library/Developer/CommandLineTools/*)
    CLT_ROOT="/Library/Developer/CommandLineTools"
    CLT_FRAMEWORKS="$CLT_ROOT/Library/Developer/Frameworks"
    CLT_LIBS="$CLT_ROOT/Library/Developer/usr/lib"
    if [[ -d "$CLT_FRAMEWORKS/Testing.framework" ]]; then
      exec swift test \
        -Xswiftc -F"$CLT_FRAMEWORKS" \
        -Xlinker -F"$CLT_FRAMEWORKS" \
        -Xlinker -rpath -Xlinker "$CLT_FRAMEWORKS" \
        -Xlinker -rpath -Xlinker "$CLT_LIBS" \
        "$@"
    fi
    ;;
esac

exec swift test "$@"
