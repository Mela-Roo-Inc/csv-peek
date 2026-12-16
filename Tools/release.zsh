#!/bin/zsh
# Maintainer command. Build, sign and notarize locally. Publishing is separate.
set -euo pipefail
cd "${0:A:h:h}"
: "${SIGNING_IDENTITY:?Set SIGNING_IDENTITY to a Developer ID Application identity}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a notarytool keychain profile}"
[[ "$SIGNING_IDENTITY" != "-" ]] || exit 1
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
mkdir -p .build
work=$(mktemp -d "$PWD/.build/release.XXXXXXXX")
out="$work/assets"
mkdir "$out"
echo "Working directory: $work"
UNIVERSAL=1 ./build.zsh | tee "$work/build.log"
app=$(tail -n 1 "$work/build.log")
exe="$app/Contents/MacOS/CSVPeek"
xcrun lipo "$exe" -verify_arch arm64
xcrun lipo "$exe" -verify_arch x86_64
codesign --verify --deep --strict --verbose=2 "$app"
if LC_ALL=C grep -arlE '/Users/|/private/var/folders/' "$app"; then
    echo "Unexpected local path in the release bundle" >&2
    exit 1
fi
notarize() {
    local submission=$1 target=$2 report=$3
    xcrun notarytool submit "$submission" --keychain-profile "$NOTARY_PROFILE" \
        --wait --timeout 30m --output-format json | tee "$report"
    [[ "$(plutil -extract status raw "$report")" == Accepted ]] || exit 1
    xcrun stapler staple "$target"
    xcrun stapler validate "$target"
}
ditto -c -k --keepParent "$app" "$work/submission.zip"
notarize "$work/submission.zip" "$app" "$work/app.json"
spctl --assess --type execute --verbose=2 "$app"
name="csv-peek-$version-macos-universal"
ditto -c -k --keepParent "$app" "$out/$name.zip"
mkdir "$work/volume"
ditto "$app" "$work/volume/CSV Peek.app"
ln -s /Applications "$work/volume/Applications"
hdiutil create -volname "CSV Peek" -srcfolder "$work/volume" -format UDZO -fs HFS+ "$out/$name.dmg"
codesign --sign "$SIGNING_IDENTITY" --timestamp "$out/$name.dmg"
notarize "$out/$name.dmg" "$out/$name.dmg" "$work/dmg.json"
codesign --verify --strict --verbose=2 "$out/$name.dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$out/$name.dmg"
cd "$out"
shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS
shasum -a 256 -c SHA256SUMS
echo "$out"
