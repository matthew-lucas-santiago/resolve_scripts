#!/bin/sh
set -eu
user_home=${1:?Missing user home directory}
case "$user_home" in
  /*) ;;
  *) echo 'The home directory must be absolute.' >&2; exit 1 ;;
esac
resources=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
utility="$user_home/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility"
target="$utility/Still Exporter Free.lua"
source="$resources/Still Exporter Free.lua"
destination="$user_home/Desktop/Still Exporter/Stills"
test -f "$source" || { echo 'The Lua payload is missing.' >&2; exit 1; }
if test -L "$target" || { test -e "$target" && ! test -f "$target"; }; then
  echo "Refusing to replace a symbolic link or non-file: $target" >&2
  exit 1
fi
mkdir -p "$utility" "$destination"
stage=$(mktemp "$utility/.still-exporter-free.XXXXXX")
trap 'rm -f "$stage"' EXIT
cp "$source" "$stage"
chmod 644 "$stage"
backup=''
if test -f "$target"; then
  backups="$user_home/Library/Application Support/Still Exporter/Backups"
  mkdir -p "$backups"
  backup=$(mktemp "$backups/Still Exporter Free.XXXXXX.lua")
  cp -p "$target" "$backup"
fi
mv -f "$stage" "$target"
printf 'Installed Still Exporter Free.\n\nRestart Resolve. Select a video clip, open the Fusion page, then choose Workspace → Scripts → Still Exporter Free (possibly under Utility).\n\nChoose this existing export folder in the dialog:\n%s\n\nIf the menu entry does not run, see the included README for the Lua Console command.' "$destination"
if test -n "$backup"; then printf '\n\nPrevious Lua script backed up to:\n%s' "$backup"; fi
