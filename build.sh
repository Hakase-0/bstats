#!/bin/bash
set -euo pipefail

# Build bstats as a proper macOS .app bundle
# Usage: ./build.sh [--release] [--install] [--zip]
#   --release   Build with optimizations
#   --install   Copy to /Applications after building
#   --zip       Create a release .zip for distribution (use with --release)

MODE="debug"
EXTRA_FLAGS=""
INSTALL=false
CREATE_ZIP=false
for arg in "$@"; do
    case "$arg" in
        --release) MODE="release"; EXTRA_FLAGS="-c release" ;;
        --install) INSTALL=true ;;
        --zip)     CREATE_ZIP=true ;;
    esac
done

APP_NAME="bstats"
BUNDLE_DIR="build/${APP_NAME}.app"
CONTENTS="${BUNDLE_DIR}/Contents"
MACOS="${CONTENTS}/MacOS"
RESOURCES="${CONTENTS}/Resources"
INSTALL_DIR="/Applications/${APP_NAME}.app"

echo "Building ${APP_NAME} (${MODE})..."
swift build ${EXTRA_FLAGS} 2>&1

echo "Packaging .app bundle..."
rm -rf "${BUNDLE_DIR}"
mkdir -p "${MACOS}" "${RESOURCES}"

# Copy main binary
BINARY_PATH=".build/${MODE}/${APP_NAME}"
if [[ ! -f "${BINARY_PATH}" ]]; then
    BINARY_PATH=$(find .build -name "${APP_NAME}" -type f -perm +111 | grep "${MODE}" | head -1)
fi
cp "${BINARY_PATH}" "${MACOS}/${APP_NAME}"

# Copy fan helper binary
HELPER_PATH=".build/${MODE}/bstats-fan-helper"
if [[ ! -f "${HELPER_PATH}" ]]; then
    HELPER_PATH=$(find .build -name "bstats-fan-helper" -type f -perm +111 | grep "${MODE}" | head -1)
fi
if [[ -n "${HELPER_PATH}" && -f "${HELPER_PATH}" ]]; then
    cp "${HELPER_PATH}" "${MACOS}/bstats-fan-helper"
fi

# Copy Info.plist
cp Resources/Info.plist "${CONTENTS}/Info.plist"

# Copy icon
if [[ -f Resources/bstats.icns ]]; then
    cp Resources/bstats.icns "${RESOURCES}/bstats.icns"
fi

# Create entitlements
cat > "${CONTENTS}/entitlements.plist" <<'ENTITLEMENTS'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key>
    <false/>
</dict>
</plist>
ENTITLEMENTS

# Ad-hoc sign
codesign --force --sign - "${BUNDLE_DIR}" 2>/dev/null || true

echo ""
echo "Done! App bundle created at: ${BUNDLE_DIR}"

# Install to /Applications if requested or if already installed there
if [[ "$INSTALL" == true ]] || [[ -d "${INSTALL_DIR}" ]]; then
    echo "Installing to /Applications..."
    # Quit running instance if any
    pkill -x "${APP_NAME}" 2>/dev/null && sleep 1 || true
    rm -rf "${INSTALL_DIR}"
    cp -R "${BUNDLE_DIR}" "${INSTALL_DIR}"
    echo "Installed to ${INSTALL_DIR}"
    echo ""
    echo "To run:  open ${INSTALL_DIR}"
else
    echo ""
    echo "To run:  open ${BUNDLE_DIR}"
    echo "To install: ./build.sh --install"
fi

# Create release zip if requested
if [[ "$CREATE_ZIP" == true ]]; then
    VERSION=$(defaults read "$(pwd)/${BUNDLE_DIR}/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo "0.0.0")
    ZIP_NAME="bstats-v${VERSION}-macOS.zip"
    echo "Creating release zip: ${ZIP_NAME}..."
    cd build && zip -r -y "../${ZIP_NAME}" "${APP_NAME}.app" && cd ..
    echo "Release zip created: ${ZIP_NAME} ($(du -h "${ZIP_NAME}" | cut -f1))"
    echo ""
    echo "Upload this to a GitHub Release tagged v${VERSION}:"
    echo "  gh release create v${VERSION} ${ZIP_NAME} --title \"v${VERSION}\" --notes \"Release v${VERSION}\""
fi
