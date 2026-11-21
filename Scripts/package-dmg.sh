#!/bin/zsh
set -eu
cd "${0:A:h:h}"
Scripts/package-app.sh
# A disposable staging copy must never remain searchable as a second app.
MACCHARGE_DMG_STAGE="$(mktemp -d "$PWD/.build/dmg-stage.XXXXXX")"
trap 'rm -rf "$MACCHARGE_DMG_STAGE"' EXIT
# ditto preserves the app bundle's local signature and executable permissions.
ditto dist/MacCharge.app "$MACCHARGE_DMG_STAGE/MacCharge.app"
ln -s /Applications "$MACCHARGE_DMG_STAGE/Applications"
cp Packaging/ReadMe.txt "$MACCHARGE_DMG_STAGE/ReadMe.txt"
hdiutil create -volname MacCharge -srcfolder "$MACCHARGE_DMG_STAGE" -ov -format UDZO dist/MacCharge-1.0.dmg
hdiutil verify dist/MacCharge-1.0.dmg
shasum -a 256 dist/MacCharge-1.0.dmg > dist/MacCharge-1.0.dmg.sha256
