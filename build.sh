#!/bin/zsh
# Builds dist/Katagami.app
set -e
cd "$(dirname "$0")"
swift build -c release --product Katagami
APP=dist/Katagami.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp .build/release/Katagami "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Katagami</string>
<key>CFBundleIdentifier</key><string>com.watchanlab.katagami</string>
<key>CFBundleName</key><string>Katagami</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>com.watchanlab.katagami.pattern</string>
<key>UTTypeDescription</key><string>Katagami Pattern</string>
<key>UTTypeConformsTo</key><array><string>public.json</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>katagami</string></array></dict>
</dict></array>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Katagami Pattern</string><key>CFBundleTypeRole</key><string>Editor</string>
<key>LSItemContentTypes</key><array><string>com.watchanlab.katagami.pattern</string></array>
</dict></array>
</dict></plist>
P
codesign --force --sign - "$APP" 2>/dev/null
echo "Built: $PWD/$APP"
