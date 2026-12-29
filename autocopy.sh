#!/bin/sh
# Automatically copy the newest locally built Still Linux ZIP to the phone.
# Run this from the project directory after building; it overwrites the
# existing /sdcard/Download/still-linux.zip on root@192.168.1.118.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BUILD=$ROOT/artifacts/still-linux.zip
PHONE=root@192.168.1.118
DEST=/sdcard/Download/still-linux.zip

[ -f "$BUILD" ] || { echo "Build not found: $BUILD" >&2; exit 1; }

local_hash=$(sha256sum "$BUILD" | awk '{print $1}')
echo "Copying $BUILD to $PHONE:$DEST"
ssh -F /dev/null -T "$PHONE" "cat > '$DEST'" < "$BUILD"
remote_hash=$(ssh -F /dev/null -T "$PHONE" "sha256sum '$DEST'" | cut -d' ' -f1)

[ "$local_hash" = "$remote_hash" ] || {
  echo "copy verification failed (local $local_hash, phone $remote_hash)" >&2
  exit 1
}
echo "Copied and verified $DEST ($local_hash)"
