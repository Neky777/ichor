#!/bin/bash
# Build tree only. Never modify an installed app or a user's defaults.
set -euo pipefail
cd "$(dirname "$0")/.."
test -x build/ichor-terminal
tmp=$(mktemp -d build/.ichor-app.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
bundle="$tmp/ICHOR.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 build/ichor-terminal "$bundle/Contents/MacOS/ICHOR"
install -m 644 macos/App-Info.plist "$bundle/Contents/Info.plist"
plutil -lint "$bundle/Contents/Info.plist"
# The small sizes have their own artwork. Preserve the complete Aion icon set.
install -m 644 brand/aion/ICHOR-Aion.icns "$bundle/Contents/Resources/ICHOR.icns"
legal="$bundle/Contents/Resources/Licenses"
mkdir -p "$legal/notices/blood" "$legal/brand/aion"
install -m 644 LICENSE NOTICE "$legal/"
install -m 644 brand/aion/ARTWORK.txt "$legal/brand/aion/"
install -m 644 notices/blood/{LICENSE,THIRD-PARTY-NOTICES.md,UNICODE-LICENSE.txt} "$legal/notices/blood/"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
target=build/ICHOR.app
if [[ -e "$target" || -L "$target" ]]; then
    [[ -d "$target" && ! -L "$target" &&
       "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist")" = art.nekyia.ichor.terminal ]] ||
        { echo "Unexpected build/ICHOR.app. Move it before rebuilding." >&2; exit 1; }
    mv "$target" "$tmp/previous.app"
fi
if ! mv "$bundle" "$target"; then
    if [[ -e "$tmp/previous.app" ]]; then mv "$tmp/previous.app" "$target"; fi
    exit 1
fi
printf '%s\n' "$PWD/$target"
