#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

echo "==> Building MosaicLabApp in release mode..."
cd "$PACKAGE_DIR"
swift build -c release

SANDBOX_MODE=0
APP_BASE_NAME=""
for arg in "$@"; do
    case "$arg" in
        --sandbox)
            SANDBOX_MODE=1
            ;;
        *)
            if [ -z "$APP_BASE_NAME" ]; then
                APP_BASE_NAME="$arg"
            fi
            ;;
    esac
done
APP_BASE_NAME="${APP_BASE_NAME:-MosaicLab}"
APP_NAME="${APP_BASE_NAME}.app"
APP_DIR="$PACKAGE_DIR/build/$APP_NAME"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

BUNDLE_ID="com.carlomontec.mosaiclab"
DISPLAY_NAME="$APP_BASE_NAME"
if [ "$APP_BASE_NAME" != "MosaicLab" ]; then
    CLEAN_SUFFIX=$(echo "$APP_BASE_NAME" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')
    BUNDLE_ID="com.carlomontec.mosaiclab.${CLEAN_SUFFIX}"
fi

echo "==> Preparing $APP_NAME bundle structure ($BUNDLE_ID)..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"

# Copy binary
echo "==> Copying binary..."
cp "$PACKAGE_DIR/.build/release/MosaicLabApp" "$MACOS_DIR/MosaicLab"
chmod +x "$MACOS_DIR/MosaicLab"

# Copy Icon if available
ICON_SRC="$PACKAGE_DIR/docs/AppIcon.icns"
if [ -f "$ICON_SRC" ]; then
    echo "==> Copying Application Icon..."
    cp "$ICON_SRC" "$RESOURCES_DIR/AppIcon.icns"
fi

# Copy Privacy Manifest if available
PRIVACY_SRC="$PACKAGE_DIR/AppStore/PrivacyInfo.xcprivacy"
if [ -f "$PRIVACY_SRC" ]; then
    echo "==> Copying PrivacyInfo.xcprivacy..."
    cp "$PRIVACY_SRC" "$RESOURCES_DIR/PrivacyInfo.xcprivacy"
fi

# Write Info.plist
echo "==> Generating Info.plist..."
cat << EOF > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MosaicLab</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$DISPLAY_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.3.0</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.photography</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSPhotoLibraryUsageDescription</key>
    <string>MosaicLab needs access to your Photos library to use your pictures as mosaic tiles.</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>MosaicLab Project</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>mosaiclab</string>
            </array>
            <key>CFBundleTypeIconFile</key>
            <string>AppIcon</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.carlomontec.mosaiclab.project</string>
            </array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.carlomontec.mosaiclab.project</string>
            <key>UTTypeDescription</key>
            <string>MosaicLab Project</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>com.pkware.zip-archive</string>
                <string>public.data</string>
                <string>public.content</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>mosaiclab</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
EOF

ENTITLEMENTS_FILE="$PACKAGE_DIR/AppStore/MosaicLab.entitlements"
if [ "$SANDBOX_MODE" -eq 1 ] && [ -f "$ENTITLEMENTS_FILE" ]; then
    echo "==> Signing application bundle (ad-hoc with App Sandbox entitlements)..."
    codesign --force --deep --entitlements "$ENTITLEMENTS_FILE" --sign - "$APP_DIR"
else
    echo "==> Signing application bundle (ad-hoc)..."
    codesign --force --deep --sign - "$APP_DIR"
fi

# Copy to package root for convenience
rm -rf "$PACKAGE_DIR/$APP_NAME"
cp -R "$APP_DIR" "$PACKAGE_DIR/$APP_NAME"

echo "==> Successfully created $APP_NAME!"
echo "    Location: $PACKAGE_DIR/$APP_NAME"
echo "    You can launch it via: open \"$PACKAGE_DIR/$APP_NAME\""
