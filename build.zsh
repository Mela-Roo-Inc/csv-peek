#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
typeset -a archs
archs=()
if [[ "${UNIVERSAL:-0}" == 1 ]]; then
    archs=(--arch arm64 --arch x86_64)
fi
swift build -c release "${archs[@]}" --product CSVPeek -Xswiftc -DCSVPEEK_BUNDLE
build_dir="$(swift build -c release "${archs[@]}" --show-bin-path)"
stage=$(mktemp -d "$PWD/.build/bundle.XXXXXXXX")
app="$stage/CSV Peek.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/AppIcon.iconset"
cp "$build_dir/CSVPeek" "$app/Contents/MacOS/"
xcrun strip -S "$app/Contents/MacOS/CSVPeek"
if [[ "${UNIVERSAL:-0}" == 1 ]]; then
    xcrun lipo "$app/Contents/MacOS/CSVPeek" -verify_arch arm64
    xcrun lipo "$app/Contents/MacOS/CSVPeek" -verify_arch x86_64
fi
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
xcrun -sdk macosx metal -mmacosx-version-min=14.0 -c Resources/Grid.metal -o "$stage/Grid.air"
xcrun -sdk macosx metallib "$stage/Grid.air" -o "$app/Contents/Resources/Grid.metallib"
cp Resources/Info.plist "$app/Contents/"
plutil -lint "$app/Contents/Info.plist"
swift Tools/Icon.swift "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
identity=${SIGNING_IDENTITY:--}
if [[ "$identity" == "-" ]]; then
    codesign --force --sign - "$app"
else
    codesign --force --options runtime --timestamp --sign "$identity" "$app"
fi
codesign --verify --strict --verbose=2 "$app"
echo "$app"
