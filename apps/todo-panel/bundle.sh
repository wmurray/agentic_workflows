#!/usr/bin/env bash
# bundle.sh: build the panel and wrap it in build/To-do.app, signed ad hoc for this Mac.
#
#   ./bundle.sh && open build/To-do.app
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$here"
refuse() { echo "bundle.sh: $*" >&2; exit 1; }
# It replaces build/To-do.app whole, so build/ must be this folder's own, not a link.
[ ! -L build ] || refuse "build is a link, so the app would land outside this folder; remove the link first"

swift build -c release --product TodoPanel
bin="$(swift build -c release --show-bin-path)/TodoPanel"
app=build/To-do.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
cp "$bin" "$app/Contents/MacOS/TodoPanel"
# "-" signs with no identity: macOS runs it here, and it is not for another Mac.
codesign --force --sign - "$app"
echo "open $here/$app"
