#!/bin/sh
set -eu
repository=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
output="$repository/dist"
mkdir -p "$output"
build=$(mktemp -d "${TMPDIR:-/tmp}/still-exporter-build.XXXXXX")
trap 'rm -rf "$build"' EXIT
app="$build/Still Exporter Installer.app"

/usr/bin/osacompile -o "$app" "$repository/installer/macos/Installer.applescript"
cp "$repository/installer/macos/install.sh" "$app/Contents/Resources/"
cp "$repository/scripts/still_grabber.py" "$app/Contents/Resources/"
cp "$repository/scripts/Still Exporter.py" "$app/Contents/Resources/"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.local.stillexporter.installer' "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$output/Still Exporter Installer.zip"
printf 'Built: %s\n' "$output/Still Exporter Installer.zip"
