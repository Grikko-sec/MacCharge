#!/bin/zsh
set -eu
cd "${0:A:h:h}"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
swift build --disable-sandbox
# The default check must never inherit an earlier hardware-test opt-in.
MACCHARGE_HARDWARE_TEST=0 swift test --disable-sandbox
# Invalid inputs must be rejected before loading PowerUI or modifying state.
MACCHARGE_BIN_DIR="$(swift build --disable-sandbox --show-bin-path)"
for invalid in 0 50 79 81 101 256 -1 garbage +85 ' 85' '85 ' 085 85.0 85garbage 999999999999999999999; do
    if "$MACCHARGE_BIN_DIR/MacChargePower" set "$invalid"; then
        echo "Unexpectedly accepted unsupported limit: $invalid" >&2
        exit 1
    fi
done
if "$MACCHARGE_BIN_DIR/MacChargeSMCProbe" write 8; then
    echo 'Read-only probe accepted a write command' >&2
    exit 1
fi
echo 'Build, tests and native input guards passed. No hardware writes were requested.'
