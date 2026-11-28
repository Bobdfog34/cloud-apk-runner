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
echo "APP=$APP"

ACTUAL=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")
echo "IDENTIFIER=$ACTUAL"
test "$ACTUAL" = "$BUNDLE_ID"

DISPLAY=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$APP/Info.plist")
echo "DISPLAY=$DISPLAY"
test "$DISPLAY" = "Cloud APK Runner"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")
echo "VERSION=$VERSION"
test "$VERSION" = "$EXPECTED_VERSION"

BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")
echo "BUILD=$BUILD"
test "$BUILD" = "$EXPECTED_BUILD"

test -f "$APP/CloudAPKRunner"
test -f "$APP/Info.plist"
test ! -d "$APP/PlugIns"

codesign --verify --verbose "$APP"
