#!/bin/sh
# Test, build, sign with Developer ID, notarize and publish the version in
# Resources/Info.plist as a GitHub release. Usage: Scripts/release.sh NOTES.md
# Needs a "Developer ID Application" identity, gh, and a notarytool keychain
# profile, named by DISKTIDE_NOTARY_PROFILE (default: hearsay-notary).
set -eu
cd "$(dirname "$0")/.."
. Scripts/environment.sh
die() { echo "error: $*" >&2; exit 1; }
notes=${1:?usage: Scripts/release.sh NOTES.md}
[ -s "$notes" ] || die "no release notes at $notes"
profile=${DISKTIDE_NOTARY_PROFILE:-hearsay-notary}
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
tag="v$version"

[ -z "$(git status --porcelain)" ] || die "commit first"
git fetch -q origin main --tags
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || die "HEAD is not origin/main"
! git rev-parse -q --verify "refs/tags/$tag" >/dev/null || die "$tag already exists"
identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
[ -n "$identity" ] || die "no Developer ID Application identity"

./test.sh
./build.sh

# Sign a copy, so the local build keeps its ad hoc signature. Without -X it
# would bring along Finder metadata, which codesign refuses.
out="$build/release"
app="$out/DiskTide Next.app"
zip="$out/DiskTide-$version.zip"
rm -rf "$out"
mkdir -p "$out"
cp -RX "DiskTide Next.app" "$app"
codesign --force --sign "$identity" --options runtime --timestamp "$app"
codesign --verify --strict "$app"

ditto -c -k --keepParent "$app" "$zip"
xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait | tee "$out/notary.log"
grep -q "status: Accepted" "$out/notary.log" || die "not notarized. See: xcrun notarytool log ID --keychain-profile $profile"
xcrun stapler staple "$app"
spctl --assess --type execute --verbose=2 "$app"
"$app/Contents/MacOS/DiskTide" --smoke-test

# Zip again, now with the ticket inside.
rm "$zip"
ditto -c -k --keepParent "$app" "$zip"
gh release create "$tag" "$zip" --target "$(git rev-parse HEAD)" --title "DiskTide $version" --notes-file "$notes"
