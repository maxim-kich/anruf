#!/bin/bash
# Builds dist/Anruf.app. The app itself downloads the voice and the speech engines on its first start. Safe to run again.
set -euo pipefail
cd "$(dirname "$0")"
command -v cargo >/dev/null || { echo "Rust not found. Install it with: brew install rust"; exit 1; }
xcrun --find swiftc >/dev/null || { echo "Apple's command line tools are needed: xcode-select --install"; exit 1; }
# TinyASR's library at a pinned commit, built once (its models are a separate download)
TINY=c2e03f26442ab2e4b9e14c3919a85eede2f86d84 LIB=dist/engine; mkdir -p $LIB
if [ "$(cat $LIB/version 2>/dev/null)" != $TINY ]; then
  t=$(mktemp -d); trap 'rm -rf "$t"' EXIT; git init -q "$t"; g() { git -C "$t" "$@"; }
  g remote add origin https://github.com/dkaraush/tinyasr; g config remote.origin.promisor true; g config remote.origin.partialclonefilter blob:none
  g sparse-checkout set --no-cone /Cargo.toml '/src/*' /LICENSE
  g fetch -q --depth 1 --filter=blob:none origin $TINY; g checkout -q FETCH_HEAD
  (cd "$t" && MACOSX_DEPLOYMENT_TARGET=26.0 cargo build -q --release --features c-api)
  printf '_tinyasr_*\n' > "$t/exports"
  clang -mmacosx-version-min=26.0 -dynamiclib -Wl,-dead_strip,-x -Wl,-force_load,"$t/target/release/libtinyasr.a" -exported_symbols_list "$t/exports" -install_name @rpath/libtinyasr.dylib -o $LIB/libtinyasr.dylib
  cp "$t/LICENSE" $LIB/tinyasr.LICENSE; echo $TINY > $LIB/version
fi
APP=dist/Anruf.app C=dist/Anruf.app/Contents
rm -rf "$APP"; mkdir -p "$C/MacOS" "$C/Frameworks" "$C/Resources/app"
cp $LIB/libtinyasr.dylib "$C/Frameworks/"; cp $LIB/tinyasr.LICENSE LICENSE "$C/Resources/"
cp app/*.py app/requirements.txt "$C/Resources/app/"; cp app/karl.jpg app/chatgpt.svg app/ring.wav "$C/Resources/"
cat > "$C/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.anruf.app</string><key>CFBundleName</key><string>Anruf</string>
<key>CFBundleExecutable</key><string>Anruf</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string><key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>de</string><key>CFBundleLocalizations</key><array><string>de</string></array>
<key>LSMinimumSystemVersion</key><string>26.0</string><key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Damit Karl dich im Gespräch hört. Deine Stimme wird nur auf diesem Mac erkannt und nie gespeichert.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
P
swiftc -swift-version 5 -target arm64-apple-macos26.0 -O -o "$C/MacOS/Anruf" app/*.swift
codesign --force --sign - "$C/Frameworks/libtinyasr.dylib" 2>/dev/null; codesign --force --sign - "$APP" 2>/dev/null
echo "Built $PWD/$APP"
