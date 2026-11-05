#!/bin/bash
# build.sh —— 编译并打包 SxzSolver.app
# 用法: ./build.sh [--install] [--dmg] [--debug]
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="SxzSolver"
BUNDLE_ID="com.sxz.solver"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macosx14.0"

INSTALL=false; DMG=false; TESTS=false; OPT="-O"
for a in "$@"; do
  case "$a" in
    --install) INSTALL=true ;;
    --dmg) DMG=true ;;
    --debug) OPT="-Onone -g" ;;
    --test) TESTS=true ;;
  esac
done

if $TESTS; then
  echo "==> 对齐层测试"
  swiftc -swift-version 5 Sources/Models.swift Sources/Parser.swift Sources/Logs.swift \
    Sources/SystemEvent.swift tools/test/main.swift -o tools/align-test
  ./tools/align-test || exit 1
  echo
  swiftc -swift-version 5 Sources/Models.swift Sources/Parser.swift Sources/Settings.swift \
    Sources/LLM.swift Sources/LLMQueue.swift tools/qtest/main.swift -o tools/qtest-run
  ./tools/qtest-run || exit 1
  echo
fi

echo "==> 清理"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> 生成 Info.plist"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundleExecutable</key><string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key><true/>
    <key>NSExceptionDomains</key>
    <dict>
      <key>127.0.0.1</key>
      <dict>
        <key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
        <key>NSIncludesSubdomains</key><true/>
      </dict>
      <key>localhost</key>
      <dict>
        <key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
        <key>NSIncludesSubdomains</key><true/>
      </dict>
    </dict>
  </dict>
</dict>
</plist>
PLIST

if [ -f Resources/AppIcon.icns ]; then
  echo "==> 复制图标"
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

echo "==> 收集源文件"
SOURCES=$(find Sources -name "*.swift" | sort)
echo "$SOURCES" | sed 's/^/    /'

echo "==> 编译"
swiftc $OPT \
  -swift-version 5 \
  -target "$TARGET" \
  -sdk "$SDK" \
  -parse-as-library \
  $SOURCES \
  -o "$APP/Contents/MacOS/$APP_NAME"

echo "==> 签名（ad-hoc）"
codesign --force --deep --sign - "$APP" 2>/dev/null || echo "    (签名跳过)"

echo "==> 完成: $APP"

if $DMG; then
  echo "==> 打包 DMG"
  rm -f "$BUILD_DIR/$APP_NAME.dmg"
  hdiutil create -volname "$APP_NAME" -srcfolder "$APP" -ov -format UDZO "$BUILD_DIR/$APP_NAME.dmg" >/dev/null
  echo "    产出: $BUILD_DIR/$APP_NAME.dmg"
fi

if $INSTALL; then
  echo "==> 安装到 /Applications"
  pkill -f "$APP_NAME.app/Contents/MacOS/$APP_NAME" 2>/dev/null || true
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/"
  xattr -dr com.apple.quarantine "/Applications/$APP_NAME.app" 2>/dev/null || true
  open "/Applications/$APP_NAME.app"
  echo "    已启动"
fi
