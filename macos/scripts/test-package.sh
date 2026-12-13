#!/usr/bin/env bash
set -euo pipefail

PACKAGE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ARCHIVE="${1:?Expected a release archive}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
tar -xzf "$ARCHIVE" -C "$WORK"
ROOT="$WORK/$(basename "$ARCHIVE" .tar.gz)"
VERSION="$(<"$ROOT/VERSION")"
MARKETING_VERSION="$(<"$PACKAGE_DIR/VERSION")"
[[ "$ROOT" == "$WORK/computer-use-pilot-macos-arm64-$VERSION" ]] || exit 1
[[ "$VERSION" =~ ^([0-9]+\.[0-9]+\.[0-9]+)([-.][0-9A-Za-z.-]+)?$ && "${BASH_REMATCH[1]}" == "$MARKETING_VERSION" ]] || exit 1
BUILD="$(plutil -extract CFBundleVersion raw "$PACKAGE_DIR/Bundle/Info.plist")"
# 2.0.3 was build 5. Seven releases through 3.3.0 bring the minimum to 12.
[[ "$BUILD" =~ ^[1-9][0-9]*$ && "$BUILD" -ge 12 ]] || { echo "Invalid build number: $BUILD" >&2; exit 1; }

check_versions() {
  local plist="$1" version build
  version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
  build="$(plutil -extract CFBundleVersion raw "$plist")"
  echo "$plist: $version ($build)"
  [[ "$version" == "$MARKETING_VERSION" && "$build" == "$BUILD" ]] || exit 1
}

for source in "$ROOT" "$PACKAGE_DIR"; do
  app="$(bash "$source/scripts/package-app.sh" \
    --app-name "Packaging Test" --bundle-identifier org.example.packaging-test \
    --icon /System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericApplicationIcon.icns \
    --binary "$ROOT/bin/computer-use-pilot" --resource-dir "$ROOT/Resources" \
    --output "$WORK/$(basename "$source")-output")"
  codesign --verify --strict "$app"
  check_versions "$app/Contents/Info.plist"
done
check_versions "$ROOT/Bundle/Info.plist"
