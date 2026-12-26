#!/bin/sh
set -eu
repository=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
output="$repository/dist"
mkdir -p "$output"
build=$(mktemp -d "${TMPDIR:-/tmp}/still-exporter-free-build.XXXXXX")
trap 'rm -rf "$build"' EXIT
app="$build/Still Exporter Free Installer.app"
/usr/bin/osacompile -o "$app" "$repository/installer/macos/FreeInstaller.applescript"
cp "$repository/installer/macos/install-free.sh" "$app/Contents/Resources/"
cp "$repository/scripts/Still Exporter Free.lua" "$app/Contents/Resources/"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.local.stillexporter.free.installer' "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
cp "$repository/installer/macos/README-Free.md" "$build/README-Free.md"
/usr/bin/ditto -c -k --sequesterRsrc "$build" "$output/Still Exporter Free Installer.zip"
printf 'Built: %s\n' "$output/Still Exporter Free Installer.zip"
