#!/bin/sh
# Copies the NDI library into the app when scripts/fetch-ndi.sh has prepared it. Without it, NDI is off.
set -eu
lib="$SRCROOT/Vendor/ndi/lib/libndi.dylib"
[ -f "$lib" ] || { echo "note: NDI library not found, building without NDI"; exit 0; }
dest="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
mkdir -p "$dest"
cp -f "$lib" "$dest/libndi.dylib"
licenses="$SRCROOT/Vendor/ndi/licenses"
if [ -d "$licenses" ]; then
  mkdir -p "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/NDI"
  cp -Rf "$licenses/." "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/NDI/"
fi
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$dest/libndi.dylib"
