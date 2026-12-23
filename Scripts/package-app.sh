#!/bin/zsh
set -eu
cd "${0:A:h:h}"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
# Shortcuts actions: the compiler records App Intents types (as Xcode does), and
# Xcode's processor turns them into Metadata.appintents below. SwiftPM runs neither.
MACCHARGE_INTENT_PROTOCOLS="$PWD/.build/appintents-protocols.json"
mkdir -p .build
print -r -- '["AnyResolverProviding","AppEntity","AppEnum","AppIntent","AppIntentsPackage","AppShortcutProviding","AppShortcutsProvider","AppUnionValue","AppUnionValueCasesProviding","DynamicOptionsProvider","EntityQuery","IntentValueQuery","Resolver","TransientEntity","_IntentValueRepresentable"]' > "$MACCHARGE_INTENT_PROTOCOLS"
MACCHARGE_BUILD=(-c release --disable-sandbox --build-system native
    -Xswiftc -emit-const-values -Xswiftc -const-gather-protocols-list -Xswiftc "$MACCHARGE_INTENT_PROTOCOLS")
swift build "${MACCHARGE_BUILD[@]}"
MACCHARGE_BIN_DIR="$(swift build "${MACCHARGE_BUILD[@]}" --show-bin-path)"
MACCHARGE_STAGE="$(mktemp -d "$PWD/.build/app-stage.XXXXXX")"
trap 'rm -rf "$MACCHARGE_STAGE"' EXIT
MACCHARGE_APP="$MACCHARGE_STAGE/MacCharge.app"
mkdir -p "$MACCHARGE_APP/Contents/MacOS" "$MACCHARGE_APP/Contents/Helpers" "$MACCHARGE_APP/Contents/Resources"
cp "$MACCHARGE_BIN_DIR/MacCharge" "$MACCHARGE_APP/Contents/MacOS/MacCharge"
cp "$MACCHARGE_BIN_DIR/MacChargePower" "$MACCHARGE_APP/Contents/Helpers/MacChargePower"
cp "$MACCHARGE_BIN_DIR/MacChargeSMCProbe" "$MACCHARGE_APP/Contents/Helpers/MacChargeSMCProbe"
mkdir -p "$MACCHARGE_APP/Contents/Resources/Notices"
cp Documentation/MENU_ICON_ASSETS.md "$MACCHARGE_APP/Contents/Resources/Notices/"
cp Sources/MacChargeSMCProbe/LICENSE.reference "$MACCHARGE_APP/Contents/Resources/Notices/SMC-MIT.txt"
cp Packaging/Info.plist "$MACCHARGE_APP/Contents/Info.plist"
cp Packaging/Icons/AppIcon.icns "$MACCHARGE_APP/Contents/Resources/AppIcon.icns"
find "$MACCHARGE_BIN_DIR/MacCharge.build" -name '*.swiftconstvalues' > "$MACCHARGE_STAGE/constvalues.txt"
find "$PWD/Sources/MacCharge" -name '*.swift' > "$MACCHARGE_STAGE/sources.txt"
xcrun appintentsmetadataprocessor --output "$MACCHARGE_APP/Contents/Resources" \
    --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" --module-name MacCharge \
    --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
    --platform-family macOS --deployment-target 14.0 --target-triple arm64-apple-macos14.0 \
    --source-file-list "$MACCHARGE_STAGE/sources.txt" --swift-const-vals-list "$MACCHARGE_STAGE/constvalues.txt" \
    --no-app-shortcuts-localization
grep -q SetChargeLimitIntent "$MACCHARGE_APP/Contents/Resources/Metadata.appintents/extract.actionsdata"
codesign --force --sign - --options runtime --identifier com.maccharge.power "$MACCHARGE_APP/Contents/Helpers/MacChargePower"
codesign --force --sign - --options runtime --identifier com.maccharge.probe "$MACCHARGE_APP/Contents/Helpers/MacChargeSMCProbe"
codesign --force --sign - --options runtime "$MACCHARGE_APP"
codesign --verify --strict "$MACCHARGE_APP"
plutil -lint "$MACCHARGE_APP/Contents/Info.plist"
mkdir -p "$PWD/dist"
MACCHARGE_DEST="$PWD/dist/MacCharge.app"
if [[ -e "$MACCHARGE_DEST" ]]; then
    mv "$MACCHARGE_DEST" "$MACCHARGE_STAGE/previous.app"
fi
if ! mv "$MACCHARGE_APP" "$MACCHARGE_DEST"; then
    if [[ -e "$MACCHARGE_STAGE/previous.app" ]]; then
        if ! mv "$MACCHARGE_STAGE/previous.app" "$MACCHARGE_DEST"; then
            trap - EXIT
            echo "Previous app preserved at $MACCHARGE_STAGE/previous.app" >&2
        fi
    fi
    exit 1
fi
echo "Created $MACCHARGE_DEST (local ad-hoc signature; not notarized)"
