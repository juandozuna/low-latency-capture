#!/bin/sh
# Copies the NDI headers and macOS library from an installed NDI SDK into Vendor/ndi (not committed).
# Usage: scripts/fetch-ndi.sh ["/path/to/NDI SDK for Apple"]
set -eu
sdk=${1:-"/Library/NDI SDK for Apple"}
root=$(cd "$(dirname "$0")/.." && pwd)
dest="$root/Vendor/ndi"
lib="$sdk/lib/macOS/libndi.dylib"

if [ ! -f "$sdk/include/Processing.NDI.Lib.h" ] || [ ! -f "$lib" ]; then
    echo "NDI SDK not found at: $sdk" >&2
    echo "Download it from https://ndi.video/for-developers/, read and accept its licence, install it, then run this again." >&2
    exit 1
fi

rm -rf "$dest"
mkdir -p "$dest/include" "$dest/lib"
cp "$sdk"/include/*.h "$dest/include/"
cp -L "$lib" "$dest/lib/libndi.dylib"
# Third party notices that must travel with the library.
if [ -d "$sdk/licenses" ]; then
    cp -R "$sdk/licenses" "$dest/licenses"
else
    echo "warning: no licenses folder in the SDK; collect the third party notices by hand" >&2
fi
echo "NDI files copied to $dest"
