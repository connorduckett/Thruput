#!/bin/zsh
# Builds build/Thruput.app for Apple silicon and Intel. --fast builds this Mac's architecture only. --install copies it to /Applications.
set -euo pipefail
cd "${0:A:h}/.."
APP=build/Thruput.app; VERSION=$(cat VERSION); BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1); BINS=()
if [[ " $* " == *" --fast "* ]]; then
  swift build -c release --product Thruput; BINS=(.build/release/Thruput)
else   # separate scratch folders so both can build at once
  swift build -c release --product Thruput --triple arm64-apple-macosx14.0 --scratch-path .build/a & A=$!
  swift build -c release --product Thruput --triple x86_64-apple-macosx14.0 --scratch-path .build/x & X=$!
  wait $A; wait $X; BINS=(.build/a/release/Thruput .build/x/release/Thruput)
fi
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/Thruput"
strip -S -x "$APP/Contents/MacOS/Thruput"   # no symbols or build paths in what we ship
SET=build/AppIcon.iconset; rm -rf "$SET"; mkdir -p "$SET"; swiftc -O scripts/make-icon.swift -o build/make-icon
for s in 16 32 128 256 512; do build/make-icon "$SET/icon_${s}x${s}.png" $s; build/make-icon "$SET/icon_${s}x${s}@2x.png" $((s*2)); done
iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns"
# The stem separation model, compiled so the app can load it straight away
swiftc -O scripts/compile-model.swift -o build/compile-model; build/compile-model Models/Stems.mlpackage "$APP/Contents/Resources/Stems.mlmodelc"; cp Models/LICENSE-Demucs.txt "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Thruput</string>
  <key>CFBundleDisplayName</key><string>Thruput</string>
  <key>CFBundleIdentifier</key><string>app.thruput.Thruput</string>
  <key>CFBundleExecutable</key><string>Thruput</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Thruput records and monitors the audio inputs you choose.</string>
  <key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeName</key><string>Thruput Session</string><key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Owner</string><key>LSItemContentTypes</key><array><string>app.thruput.session</string></array></dict></array>
  <key>UTExportedTypeDeclarations</key><array><dict><key>UTTypeIdentifier</key><string>app.thruput.session</string><key>UTTypeDescription</key><string>Thruput Session</string><key>UTTypeConformsTo</key><array><string>public.data</string></array><key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>thruput</string></array></dict></dict></array>
</dict></plist>
PLIST
codesign --force --sign - "$APP"; echo "Built $APP $VERSION ($(lipo -archs "$APP/Contents/MacOS/Thruput"))"
if [[ " $* " == *" --install "* ]]; then rm -rf /Applications/Thruput.app; cp -R "$APP" /Applications/; open /Applications/Thruput.app; fi
