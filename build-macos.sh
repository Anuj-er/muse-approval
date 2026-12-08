#!/bin/bash
set -euo pipefail

if [[ $# -gt 1 || (${1:-} != "" && "$1" != *.app) ]]; then
    printf 'Usage: %s [DESTINATION.app]\n' "$0" >&2
    exit 64
fi

source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
source_path="$source_dir/MuseApprovalDetector.swift"
destination=${1:-"$source_dir/build/Muse Approval Detector.app"}

if [[ ! -f "$source_path" ]]; then
    printf 'Swift source not found: %s\n' "$source_path" >&2
    exit 66
fi

if [[ -e "$destination" || -L "$destination" ]]; then
    printf 'Choose a new app path to preserve the existing signed build: %s\n' "$destination" >&2
    exit 73
fi

staging_dir=$(mktemp -d /private/tmp/muse-approval-detector-build.XXXXXXXX)
trap 'rm -rf -- "$staging_dir"' EXIT

app="$staging_dir/Muse Approval Detector.app"
executable="$app/Contents/MacOS/MuseApprovalDetector"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$(dirname -- "$destination")" "$staging_dir/module-cache"
cp "$source_dir/AppIcon.icns" "$app/Contents/Resources/MuseApprovalDetector.icns"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Muse Approval Detector</string>
    <key>CFBundleExecutable</key>
    <string>MuseApprovalDetector</string>
    <key>CFBundleIconFile</key>
    <string>MuseApprovalDetector.icns</string>
    <key>CFBundleIdentifier</key>
    <string>local.codex.muse-approval-detector</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Muse Approval Detector</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSUIElement</key>
    <false/>
</dict>
</plist>
PLIST

swiftc -warnings-as-errors -module-cache-path "$staging_dir/module-cache" "$source_path" -o "$executable"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none --options runtime "$app"
/usr/bin/codesign --verify --strict --verbose=2 "$app"

/usr/bin/ditto --norsrc --noextattr "$app" "$destination"
/usr/bin/codesign --verify --strict --verbose=2 "$destination"
