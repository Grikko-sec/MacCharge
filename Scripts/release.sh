#!/bin/zsh
# Publish the current build as the latest GitHub release; installed apps offer it
# as an update. Usage: Scripts/release.sh "release notes"
set -euo pipefail
cd "$(dirname "$0")/.."
plist=Packaging/Info.plist
build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" $plist)
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" $plist)
tag="v$version-build$build"
[[ -z $(git status --porcelain) ]] || { echo "Commit changes first." >&2; exit 1; }
if gh release view "$tag" >/dev/null 2>&1; then echo "$tag already exists; bump CFBundleVersion." >&2; exit 1; fi
# Installed apps accept only ZIPs signed by the key whose public half they carry.
embedded=$(sed -n 's/.*static let signingKey = "\(.*\)"/\1/p' Sources/MacCharge/AppUpdater.swift)
[[ "$(swift Scripts/sign-update.swift public)" == "$embedded" ]] || { echo "Keychain release key does not match UpdateRelease.signingKey." >&2; exit 1; }
Scripts/package-dmg.sh   # builds dist/MacCharge.app and the DMG
rm -f dist/MacCharge.zip dist/MacCharge.zip.sha256 dist/MacCharge.zip.sig
ditto -c -k --keepParent dist/MacCharge.app dist/MacCharge.zip
(cd dist && shasum -a 256 MacCharge.zip > MacCharge.zip.sha256)
swift Scripts/sign-update.swift sign dist/MacCharge.zip > dist/MacCharge.zip.sig
git push
gh release create "$tag" dist/MacCharge.zip dist/MacCharge.zip.sha256 dist/MacCharge.zip.sig dist/MacCharge-1.0.dmg \
  --target "$(git rev-parse HEAD)" --title "MacCharge $version (build $build)" --notes "${1:-MacCharge $version (build $build)}"
# Keep only the installed app visible in Spotlight / the app list.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u dist/MacCharge.app || true
rm -rf dist/MacCharge.app
echo "Released $tag"
