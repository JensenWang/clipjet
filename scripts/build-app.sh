#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DIST_DIR="${REPO_ROOT}/dist"
APP_BUNDLE="${DIST_DIR}/ClipJet.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${REPO_ROOT}"

echo "Building ClipJetApp and clipjet-cli (release via SwiftPM)..."
swift build -c release --product ClipJetApp
swift build -c release --product clipjet-cli

BIN_DIR="$(swift build -c release --show-bin-path)"
APP_BIN="${BIN_DIR}/ClipJetApp"
CLI_BIN="${BIN_DIR}/clipjet-cli"

if [[ ! -f "${APP_BIN}" ]]; then
    echo "Error: built ClipJetApp binary not found at ${APP_BIN}" >&2
    exit 1
fi
if [[ ! -f "${CLI_BIN}" ]]; then
    echo "Error: built clipjet-cli binary not found at ${CLI_BIN}" >&2
    exit 1
fi

echo "Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${APP_BIN}" "${MACOS_DIR}/ClipJetApp"
cp "${CLI_BIN}" "${MACOS_DIR}/clipjet-cli"
chmod +x "${MACOS_DIR}/ClipJetApp" "${MACOS_DIR}/clipjet-cli"

cp "${CLI_BIN}" "${DIST_DIR}/clipjet-cli"
chmod +x "${DIST_DIR}/clipjet-cli"

echo "Generating AppIcon.icns..."
swift "${SCRIPT_DIR}/generate-icon.swift" "${RESOURCES_DIR}/AppIcon.icns"

echo "Writing Info.plist..."
cat > "${CONTENTS_DIR}/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>ClipJet</string>
    <key>CFBundleExecutable</key>
    <string>ClipJetApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.clipjet.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ClipJet</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "Ad-hoc signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "Done:"
ls -lh "${MACOS_DIR}/ClipJetApp" "${DIST_DIR}/clipjet-cli" "${RESOURCES_DIR}/AppIcon.icns"
