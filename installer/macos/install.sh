#!/bin/sh
# Called by the app with the logged-in user's home directory.
set -eu

user_home=${1:?Missing user home directory}
case "$user_home" in
  /*) ;;
  *) echo 'The user home directory must be an absolute path.' >&2; exit 1 ;;
esac
resources=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
support="$user_home/Library/Application Support/Still Exporter"
utility="$user_home/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility"
implementation="$support/still_grabber.py"
launcher="$utility/Still Exporter.py"

for source in "$resources/still_grabber.py" "$resources/Still Exporter.py"; do
  test -f "$source" || { echo "Missing bundled file: $source" >&2; exit 1; }
done
for target in "$implementation" "$launcher"; do
  if test -L "$target" || { test -e "$target" && ! test -f "$target"; }; then
    echo "Cannot replace a symbolic link or non-file: $target" >&2
    exit 1
  fi
done

mkdir -p "$support" "$utility"
stage_main=''
stage_launcher=''
backup=''
changed_main=0
changed_launcher=0
committed=0

cleanup() {
  result=$?
  trap - EXIT
  if test "$committed" -eq 0; then
    if test "$changed_main" -eq 1; then
      if test -f "$backup/still_grabber.py"; then
        cp -p "$backup/still_grabber.py" "$implementation" || result=1
      else
        rm -f "$implementation" || result=1
      fi
    fi
    if test "$changed_launcher" -eq 1; then
      if test -f "$backup/Still Exporter.py"; then
        cp -p "$backup/Still Exporter.py" "$launcher" || result=1
      else
        rm -f "$launcher" || result=1
      fi
    fi
  fi
  test -z "$stage_main" || rm -f "$stage_main"
  test -z "$stage_launcher" || rm -f "$stage_launcher"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

stage_main=$(mktemp "$support/.still-exporter.XXXXXX")
stage_launcher=$(mktemp "$utility/.still-exporter.XXXXXX")
cp "$resources/still_grabber.py" "$stage_main"
cp "$resources/Still Exporter.py" "$stage_launcher"
chmod 644 "$stage_main" "$stage_launcher"

if test -f "$implementation" || test -f "$launcher"; then
  mkdir -p "$support/Backups"
  backup=$(mktemp -d "$support/Backups/installation.XXXXXX")
  if test -f "$implementation"; then
    cp -p "$implementation" "$backup/still_grabber.py"
  fi
  if test -f "$launcher"; then
    cp -p "$launcher" "$backup/Still Exporter.py"
  fi
fi

mv -f "$stage_main" "$implementation"
changed_main=1
mv -f "$stage_launcher" "$launcher"
changed_launcher=1
committed=1

printf 'Installed Still Exporter for your user account.\n\nRestart DaVinci Resolve, then choose Workspace → Scripts → Still Exporter (possibly under Utility).'
if test -n "$backup"; then
  printf '\n\nPrevious files were backed up to:\n%s' "$backup"
fi
