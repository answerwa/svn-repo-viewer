#!/bin/bash
set -e

# ============================================================
# SvnRepoViewer 独立 .app 打包脚本
# 依赖：Xcode Command Line Tools（xcode-select --install）+ svn（可选，运行时才需要）
# ============================================================

# 1. 编译 Release 二进制
echo "==> swift build -c release"
swift build -c release

# 2. 构建 .app 目录结构
APP_NAME="SvnRepoViewer"
BUNDLE_DIR="./dist/${APP_NAME}.app/Contents"
echo "==> 清理旧的 ${APP_NAME}.app"
rm -rf "./dist/${APP_NAME}.app"
mkdir -p "${BUNDLE_DIR}/MacOS"
mkdir -p "${BUNDLE_DIR}/Resources"

# 3. 拷贝二进制
echo "==> 拷贝二进制到 ${BUNDLE_DIR}/MacOS/"
cp .build/release/${APP_NAME} "${BUNDLE_DIR}/MacOS/"

# 4. 拷贝应用图标到 Resources（图标来源于 Resources/AppIcon.icns）
echo "==> 拷贝图标到 ${BUNDLE_DIR}/Resources/"
cp Resources/AppIcon.icns "${BUNDLE_DIR}/Resources/AppIcon.icns"

# 5. 生成 Info.plist
echo "==> 生成 Info.plist"
cat <<EOF > "${BUNDLE_DIR}/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.${APP_NAME}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>NSHumanReadableCopyright</key>
    <string>Local</string>
</dict>
</plist>
EOF

# 6. Ad-hoc 签名（Apple Silicon 直接运行所需）
echo "==> Ad-hoc 签名"
codesign --force --sign - "./dist/${APP_NAME}.app"

echo ""
echo "构建成功：./dist/${APP_NAME}.app"
echo "  运行：open dist/${APP_NAME}.app"
