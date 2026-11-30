#!/bin/sh
# Build the native macOS app. Xcode owns package resource accessors and the
# sealed app layout; SwiftPM remains the test/CLI builder. Never edit packages.
set -eu
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || {
    echo "error: XcodeGen 2.48+ is required (see docs/DEVELOPMENT.md)" >&2
    exit 1
}
APP=.build/Maclip.app
DERIVED_DATA="$PWD/.build/xcode"
PACKAGES="$PWD/.build/xcode-packages"
VERSION=$(Scripts/version.sh)
# SwiftPM names local packages after their directory, not manifest display
# name. Match its C99-mangled identity even in a random neutral release path.
PACKAGE_IDENTITY=$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9_]/_/g' -e 's/^\([0-9]\)/_\1/')
unset FZFP_LOCAL_XCFRAMEWORK

ruby Scripts/verify-deployment-target.rb
xcodegen generate --spec project.yml
# One committed lockfile serves SwiftPM tests and Xcode distribution.
RESOLVED=Maclip.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
mkdir -p "$(dirname "$RESOLVED")"
cp Package.resolved "$RESOLVED"
echo "==> xcodebuild Release (locked, unmodified packages)"
xcodebuild -project Maclip.xcodeproj -scheme Maclip -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$DERIVED_DATA" \
    -clonedSourcePackagesDirPath "$PACKAGES" \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
    MACLIP_PACKAGE_IDENTITY="$PACKAGE_IDENTITY" CODE_SIGNING_ALLOWED=NO \
    ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO build
cmp Package.resolved "$RESOLVED"
for checkout in "$PACKAGES/checkouts/"*; do
    [ -d "$checkout/.git" ] || continue
    if [ -n "$(git -C "$checkout" status --porcelain)" ]; then
        echo "error: package checkout was modified: $(basename "$checkout")" >&2
        exit 1
    fi
    echo "verified unmodified package: $(basename "$checkout") $(git -C "$checkout" rev-parse HEAD)"
done

echo "==> assembling $APP"
rm -rf "$APP"
ditto "$DERIVED_DATA/Build/Products/Release/Maclip.app" "$APP"
lipo "$APP/Contents/MacOS/Maclip" -verify_arch arm64 x86_64
# Keep dependency licenses directly inspectable in the distributed app, in
# addition to their copy in the MaclipCore SwiftPM resource bundle.
cp Sources/MaclipCore/Resources/Fzfp-NOTICES.txt "$APP/Contents/Resources/Fzfp-NOTICES.txt"
cp Sources/MaclipCore/Resources/KeyboardShortcuts-LICENSE.txt "$APP/Contents/Resources/KeyboardShortcuts-LICENSE.txt"

# The latest git tag is the single version source for local and CI builds.
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"

# Always use the stable self-signed DEV X identity so TCC permissions survive
# rebuilds. Never silently fall back to ad-hoc: that changes the designated
# requirement and invalidates Accessibility grants.
if ! security find-certificate -c "DEV X" >/dev/null 2>&1; then
    echo "error: DEV X signing certificate not found" >&2
    exit 1
fi
echo "==> codesign --force --sign \"DEV X\""
# Sign nested resource bundles first — codesign refuses to seal the app
# while any subcomponent is unsigned.
for b in "$APP/Contents/Resources/"*.bundle; do
    [ -e "$b" ] || continue
    codesign --force --sign "DEV X" "$b" >/dev/null
done
codesign --force --sign "DEV X" "$APP" >/dev/null
codesign --verify --deep --strict "$APP"
codesign -dvv "$APP" 2>&1 | grep -q "Authority=DEV X"

echo "==> built $APP (version $VERSION)"
