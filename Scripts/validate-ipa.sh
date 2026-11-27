#!/usr/bin/env bash
set -euo pipefail

IPA="$1"
BUNDLE_ID="${2:-com.singleserver.cloudapk}"
EXPECTED_VERSION="${3:-1.0.0}"
EXPECTED_BUILD="${4:-1}"

unzip -tq "$IPA"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
unzip -q "$IPA" -d "$WORK"

APP=$(find "$WORK/Payload" -maxdepth 1 -name '*.app' -type d | head -n 1)
test -d "$APP"

ACTUAL=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")
test "$ACTUAL" = "$BUNDLE_ID"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")
test "$VERSION" = "$EXPECTED_VERSION"

BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")
test "$BUILD" = "$EXPECTED_BUILD"

test -f "$APP/CloudAPKRunner"
test -f "$APP/Info.plist"
test ! -d "$APP/PlugIns"

codesign --verify --verbose "$APP"
