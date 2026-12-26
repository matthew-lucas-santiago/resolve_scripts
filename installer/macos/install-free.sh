#!/bin/sh
set -eu
user_home=${1:?Missing user home directory}
case "$user_home" in
  /*) ;;
  *) echo 'The home directory must be absolute.' >&2; exit 1 ;;
esac
resources=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
utility="$user_home/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility"
source="$resources/Still Exporter.lua"
legacy_first='Still Exporter Free.lua'
legacy_second='Still Exporter Free - Timeline Markers.lua'
legacy_python='Still Exporter.py'
test -f "$source" || { echo 'The Lua payload is missing.' >&2; exit 1; }
for name in 'Still Exporter.lua' "$legacy_first" "$legacy_second" "$legacy_python"; do
  target="$utility/$name"
  if test -L "$target" || { test -e "$target" && ! test -f "$target"; }; then
    echo "Refusing to replace a symbolic link or non-file: $target" >&2
    exit 1
  fi
done
mkdir -p "$utility"
stage=$(mktemp -d "$utility/.still-exporter.XXXXXX")
backup=''
changed=0
committed=0
cleanup() {
  result=$?
  trap - EXIT
  if test "$changed" -eq 1 && test "$committed" -eq 0; then
    for name in 'Still Exporter.lua' "$legacy_first" "$legacy_second" "$legacy_python"; do
      if test -f "$backup/$name"; then
        cp -p "$backup/$name" "$utility/$name" || result=1
      else
        rm -f "$utility/$name" || result=1
      fi
    done
  fi
  rm -rf "$stage"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
cp "$source" "$stage/Still Exporter.lua"
chmod 644 "$stage/Still Exporter.lua"
for name in 'Still Exporter.lua' "$legacy_first" "$legacy_second" "$legacy_python"; do
  if test -f "$utility/$name"; then
    if test -z "$backup"; then
      backups="$user_home/Library/Application Support/Still Exporter/Backups"
      mkdir -p "$backups"
      backup=$(mktemp -d "$backups/menu-migration.XXXXXX")
    fi
    cp -p "$utility/$name" "$backup/$name"
  fi
done
changed=1
mv -f "$stage/Still Exporter.lua" "$utility/Still Exporter.lua"
# Remove only the known obsolete entry points, after backing them up.
rm -f "$utility/$legacy_first" "$utility/$legacy_second" "$utility/$legacy_python"
committed=1
printf 'Installed Still Exporter.\n\nRestart Resolve. Select a video clip, open the Fusion page, then choose Workspace → Scripts → Still Exporter (possibly under Utility).\n\nBoth capture modes are in the dialog. Choose your export folder there; the installer creates no export folder.\n\nProgress and errors appear in Workspace → Console.'
if test -n "$backup"; then printf '\n\nPrevious menu scripts backed up to:\n%s' "$backup"; fi
