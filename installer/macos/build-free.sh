#!/bin/sh
set -eu
repository=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
output="$repository/dist"
mkdir -p "$output"
build=$(mktemp -d "${TMPDIR:-/tmp}/still-exporter-free-build.XXXXXX")
trap 'rm -rf "$build"' EXIT
app="$build/Still Exporter Installer.app"
/usr/bin/osacompile -o "$app" "$repository/installer/macos/FreeInstaller.applescript"
cp "$repository/installer/macos/install-free.sh" "$app/Contents/Resources/"
cp "$repository/scripts/Still Exporter.lua" "$app/Contents/Resources/"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.local.stillexporter.free.installer' "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/ditto -c -k --sequesterRsrc "$build" "$output/Still Exporter Installer - Resolve Free.zip"
printf 'Built: %s\n' "$output/Still Exporter Installer - Resolve Free.zip"
