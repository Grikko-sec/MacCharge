#!/bin/zsh
set -eu
cd "${0:A:h:h}"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
swift build -c release --disable-sandbox --build-system native
MACCHARGE_BIN_DIR="$(swift build -c release --disable-sandbox --build-system native --show-bin-path)"
MACCHARGE_STAGE="$(mktemp -d "$PWD/.build/app-stage.XXXXXX")"
trap 'rm -rf "$MACCHARGE_STAGE"' EXIT
MACCHARGE_APP="$MACCHARGE_STAGE/MacCharge.app"
mkdir -p "$MACCHARGE_APP/Contents/MacOS" "$MACCHARGE_APP/Contents/Helpers" "$MACCHARGE_APP/Contents/Resources"
cp "$MACCHARGE_BIN_DIR/MacCharge" "$MACCHARGE_APP/Contents/MacOS/MacCharge"
cp "$MACCHARGE_BIN_DIR/MacChargePower" "$MACCHARGE_APP/Contents/Helpers/MacChargePower"
cp "$MACCHARGE_BIN_DIR/MacChargeSMCProbe" "$MACCHARGE_APP/Contents/Helpers/MacChargeSMCProbe"
cp "$MACCHARGE_BIN_DIR/MacChargeDischargeHelper" "$MACCHARGE_APP/Contents/Helpers/MacChargeDischargeHelper"
mkdir -p "$MACCHARGE_APP/Contents/Resources/Notices" "$MACCHARGE_APP/Contents/Resources/HelperInstallation"
cp Scripts/discharge-helper.py "$MACCHARGE_APP/Contents/Resources/HelperInstallation/discharge-helper.py"
cp Documentation/DISCHARGE_HELPER.md "$MACCHARGE_APP/Contents/Resources/HelperInstallation/DISCHARGE_HELPER.md"
cp Documentation/MENU_ICON_ASSETS.md Documentation/REFERENCE_UI_ASSETS.md "$MACCHARGE_APP/Contents/Resources/Notices/"
cp Sources/MacChargeSMC/LICENSE.reference "$MACCHARGE_APP/Contents/Resources/Notices/SMC-MIT.txt"
ditto "$MACCHARGE_BIN_DIR/MacCharge_MacCharge.bundle" "$MACCHARGE_APP/Contents/Resources/MacCharge_MacCharge.bundle"
cp Packaging/Info.plist "$MACCHARGE_APP/Contents/Info.plist"
cp Packaging/Icons/AppIcon.icns "$MACCHARGE_APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --options runtime --identifier com.maccharge.power "$MACCHARGE_APP/Contents/Helpers/MacChargePower"
codesign --force --sign - --options runtime --identifier com.maccharge.probe "$MACCHARGE_APP/Contents/Helpers/MacChargeSMCProbe"
codesign --force --sign - --options runtime --identifier com.maccharge.discharge "$MACCHARGE_APP/Contents/Helpers/MacChargeDischargeHelper"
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
