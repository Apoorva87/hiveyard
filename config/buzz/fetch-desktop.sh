#!/bin/sh
# Stage a checksum-verified upstream application without replacing an installation.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
. "$root/versions.lock"
dest=${1:-"$root/.local"}
mkdir -p "$dest"
[ ! -e "$dest/Buzz.app" ] || { echo "Buzz.app already exists in $dest" >&2; exit 1; }
stage=$(mktemp -d "$dest/.buzz.XXXXXX")
trap 'rm -rf "$stage"' EXIT
archive="Buzz_${BUZZ_VERSION}_aarch64.app.tar.gz"
if [ "$#" -gt 1 ]; then
  cp "$2" "$stage/$archive"
else
  curl --fail --show-error --silent --location \
    "https://github.com/block/buzz-app/releases/download/v$BUZZ_VERSION/$archive" -o "$stage/$archive"
fi
(
  cd "$stage"
  printf '%s  %s\n' "$BUZZ_APP_ARCHIVE_SHA256" "$archive" | shasum -a 256 --check
  tar -xzf "$archive"
  codesign --verify --deep --strict Buzz.app
  test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Buzz.app/Contents/Info.plist)" = "$BUZZ_VERSION"
)
mv -n "$stage/Buzz.app" "$dest/"
test ! -e "$stage/Buzz.app" || { echo "A second installation reached the destination" >&2; exit 1; }
printf 'Staged %s/Buzz.app\n' "$dest"
