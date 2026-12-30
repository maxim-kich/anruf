#!/bin/bash
# Makes dist/Anruf.zip for other people: signed with your Apple Developer ID, and checked by Apple if you give a notary profile.
# Once: xcrun notarytool store-credentials anruf     Then: ./share.sh anruf
set -euo pipefail
cd "$(dirname "$0")"; ./setup.sh; APP=dist/Anruf.app ZIP=dist/Anruf.zip
ID=$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}'); [ -n "$ID" ] || { echo "No Developer ID certificate on this Mac."; exit 1; }
cat > dist/mic.entitlements <<'P'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>
P
codesign --force --timestamp --options runtime --sign "$ID" $APP/Contents/Frameworks/libtinyasr.dylib
codesign --force --timestamp --options runtime --entitlements dist/mic.entitlements --sign "$ID" $APP
codesign --verify --deep --strict $APP
ditto -c -k --norsrc --noextattr --keepParent $APP $ZIP
if [ -n "${1:-}" ]; then
  xcrun notarytool submit $ZIP --keychain-profile "$1" --wait; xcrun stapler staple $APP; ditto -c -k --norsrc --noextattr --keepParent $APP $ZIP
else echo "Not checked by Apple yet: other Macs will warn before opening it."; fi
echo "Ready: $PWD/$ZIP"
