#!/bin/sh
set -eu
cd "$(dirname "$0")"
. Scripts/environment.sh
app="$PWD/DiskTide Next.app"
if [ -L "$app" ] || { [ -e "$app" ] && {
    [ ! -f "$build/created-next-bundle" ] ||
    [ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null || true)" != local.tanner.DiskTide.Next ]
}; }; then
    echo "Destination not owned by this build: $app" >&2
    exit 1
fi
plutil -lint Resources/Info.plist
compile -O Sources/*.swift -o "$build/DiskTide"
compile Sources/Directory.swift Sources/Bulk.swift Sources/Prefetch.swift Sources/Model.swift Sources/Storage.swift Sources/Scanner.swift Sources/Explorer.swift \
    Sources/Theme.swift Scripts/Icon.swift -o "$build/Icon"
mkdir -p "$build/DiskTide.iconset"
"$build/Icon" "$build/DiskTide.iconset"
iconutil -c icns "$build/DiskTide.iconset" -o "$build/DiskTide.icns"
check_space

# Sign a fresh, isolated bundle. Documents file providers can attach Finder
# metadata to the visible .app after it is created. Leave that metadata alone.
stage=$(mktemp -d "$build/tmp/sign.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
signed="$stage/DiskTide.app"
mkdir -p "$signed/Contents/MacOS" "$signed/Contents/Resources"
cp -X Resources/Info.plist "$signed/Contents/"
cp -X "$build/DiskTide.icns" "$signed/Contents/Resources/"
cp -X "$build/DiskTide" "$signed/Contents/MacOS/DiskTide"
codesign --force --sign - --timestamp=none "$signed"
codesign --verify --strict "$signed"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/_CodeSignature"
touch "$build/created-next-bundle"
# Rename individual outputs, leaving existing running executables mapped.
for part in Info.plist Resources/DiskTide.icns _CodeSignature/CodeResources MacOS/DiskTide; do
    mv -f "$signed/Contents/$part" "$app/Contents/$part"
done
codesign --verify --verbose=2 "$app"
du -sh "$app" "$build"
check_space
