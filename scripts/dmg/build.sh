#!/bin/bash
# Package the standalone preview without installing anything outside the build tree.
set -euo pipefail
cd "$(dirname "$0")/../.."
app=build/ICHOR.app
plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
preview=$(plutil -extract CFBundleVersion raw "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$preview" =~ ^[0-9]+$ ]]
release="$version-preview.$preview"
if [[ "${GITHUB_REF_TYPE:-}" == tag && "$GITHUB_REF_NAME" != "v$release" ]]; then
    echo "Expected tag v$release for this app" >&2
    exit 1
fi

mkdir -p dist
# Blood checks package files for symlinks, including virtualenv executables.
# Keep the isolated tooling and the in-progress image outside the package.
stage=$(mktemp -d "${TMPDIR:-/tmp}/ichor-dmg.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
image="ICHOR-$release-macos-arm64.dmg"
swift scripts/dmg/Aion.swift "$stage"
tiffutil -cathidpicheck "$stage/Aion.png" "$stage/Aion@2x.png" -out "$stage/Aion.tiff"

envdir="$stage/env"
"${PYTHON:-python3}" -m venv "$envdir"
"$envdir/bin/python" -m pip install --disable-pip-version-check --only-binary :all: \
    --require-hashes -r scripts/dmg/requirements.txt
"$envdir/bin/python" scripts/dmg/package.py "$app" "$stage/$image" "$stage/Aion.tiff"
(cd "$stage" && shasum -a 256 "$image" > SHA256SUMS)
mv "$stage/$image" "$stage/SHA256SUMS" dist/
(cd dist && shasum -a 256 -c SHA256SUMS)
