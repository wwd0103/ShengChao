#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="声潮"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "build/${APP_NAME}.app/Contents/Info.plist" 2>/dev/null || echo 1.5.0.0)"
DMG_BASE="ShengChao-${VERSION}"
VOL_NAME="${APP_NAME}"
STAGING="build/dmg-staging"
RW_DMG="build/rw.dmg"
FINAL_DMG="build/${DMG_BASE}.dmg"
BG_IMG="build/dmg-background.png"

echo "==> 确保 app 已构建"
[ -d "build/${APP_NAME}.app" ] || ./build.sh

echo "==> 生成 DMG 背景图"
if [ ! -x build/mkdmgbg ]; then
    swiftc -O -sdk "${SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk}" tools/mkdmgbg.swift -o build/mkdmgbg 2>/dev/null || true
fi
if [ -x build/mkdmgbg ] && ./build/mkdmgbg "${BG_IMG}" "${VERSION}"; then
    HAVE_BG=1
else
    echo "    （背景生成失败，使用无背景布局）"
    HAVE_BG=0
fi

echo "==> 准备 staging（app + Applications 软链）"
rm -rf "${STAGING}"
mkdir -p "${STAGING}"
cp -R "build/${APP_NAME}.app" "${STAGING}/"
ln -s /Applications "${STAGING}/Applications"

echo "==> 创建读写 DMG"
rm -f "${RW_DMG}" "${FINAL_DMG}"
hdiutil create -volname "${VOL_NAME}" -srcfolder "${STAGING}" -ov -format UDRW -size 200m "${RW_DMG}" >/dev/null

echo "==> 挂载并布置图标"
MOUNT_DIR=$(hdiutil attach "${RW_DMG}" -nobrowse -readwrite -noverify -noautoopen | grep -o '/Volumes/.*' | tail -1)
echo "    mounted at ${MOUNT_DIR}"

if [ "${HAVE_BG}" = "1" ]; then
    mkdir -p "${MOUNT_DIR}/.background"
    cp "${BG_IMG}" "${MOUNT_DIR}/.background/background.png"
fi

osascript <<EOF || echo "    (AppleScript 布局失败，保留默认布局)"
tell application "Finder"
    tell disk "${VOL_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {100, 100, 760, 500}
        set theViewOptions to the icon view options of container window
        set arrangement of theViewOptions to not arranged
        set icon size of theViewOptions to 96
        set background picture of theViewOptions to file ".background:background.png"
        set position of item "${APP_NAME}.app" of container window to {160, 190}
        set position of item "Applications" of container window to {410, 190}
        update without registering applications
        close
    end tell
end tell
EOF

echo "==> 卸载并转换为压缩 DMG"
hdiutil detach "${MOUNT_DIR}" -force >/dev/null
hdiutil convert "${RW_DMG}" -format UDZO -imagekey zlib-level=9 -o "${FINAL_DMG}" >/dev/null
rm -f "${RW_DMG}"

echo "==> 完成"
echo "DMG: ${FINAL_DMG}"
du -sh "${FINAL_DMG}"
