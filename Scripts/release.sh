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
Scripts/package-dmg.sh   # builds dist/MacCharge.app and the DMG
rm -f dist/MacCharge.zip dist/MacCharge.zip.sha256
ditto -c -k --keepParent dist/MacCharge.app dist/MacCharge.zip
(cd dist && shasum -a 256 MacCharge.zip > MacCharge.zip.sha256)
git push
gh release create "$tag" dist/MacCharge.zip dist/MacCharge.zip.sha256 dist/MacCharge-1.0.dmg \
  --target "$(git rev-parse HEAD)" --title "MacCharge $version (build $build)" --notes "${1:-MacCharge $version (build $build)}"
# Keep only the installed app visible in Spotlight / the app list.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u dist/MacCharge.app || true
rm -rf dist/MacCharge.app
echo "Released $tag"
