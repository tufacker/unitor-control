#!/bin/zsh
# Builds dist/Unitor Control.app (and a zip of it) from the Swift package.
#   scripts/make-app.sh [version]
# The app is signed ad hoc (no Developer ID); see the README for opening it the first time.
set -euo pipefail
cd "${0:A:h}/.."
version=${1:-$(sed -n 's/^## v\([0-9][0-9.]*\).*/\1/p' CHANGELOG.md 2>/dev/null | head -1)}
version=${version:-0.0.0}
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "version must look like 1.2.3, got '$version'" >&2; exit 1; }

# One binary for Apple silicon and Intel Macs.
arch=(--arch arm64 --arch x86_64)
swift build -c release "${arch[@]}" --product UnitorControl
bin=$(swift build -c release "${arch[@]}" --show-bin-path)/UnitorControl
lipo "$bin" -verify_arch arm64 x86_64

app="dist/Unitor Control.app"
[[ "$app" == dist/*.app ]] || exit 1          # guard: only ever replace our own bundle in dist/
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Unitor Control"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Unitor Control</string>
  <key>CFBundleDisplayName</key><string>Unitor Control</string>
  <key>CFBundleIdentifier</key><string>io.github.tufacker.unitor-control</string>
  <key>CFBundleExecutable</key><string>Unitor Control</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT licensed. Not made by or affiliated with emagic or Apple.</string>
</dict></plist>
PLIST

codesign --force --sign - "$app"
(cd dist && rm -f "Unitor-Control-$version.zip" && ditto -c -k --keepParent "Unitor Control.app" "Unitor-Control-$version.zip")
echo "Built $app ($version) and dist/Unitor-Control-$version.zip"
