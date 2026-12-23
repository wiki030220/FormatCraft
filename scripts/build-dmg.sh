#!/bin/zsh
# 构建 build/格转.app 并打包分享用 DMG 到 ~/Downloads/格转-<version>-AppleSilicon.dmg（不覆盖历史版本）
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/Resources/Info.plist")
APP="$ROOT/build/格转.app"
DMG_OUT="$HOME/Downloads/格转-${VERSION}-AppleSilicon.dmg"
STAGE="$ROOT/build/dmg-stage"

"$ROOT/scripts/build-app.sh"

echo "▸ 准备 DMG 内容（版本 $VERSION）"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/格转.app"
ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/安装说明.txt" <<EOF
格转（FormatCraft）${VERSION} — 安装与使用说明

1. 安装方法
   将「格转.app」拖到右侧「Applications」文件夹即可完成安装。

2. 支持设备与系统
   - 系统要求：macOS 14.0 或更高版本
   - 芯片架构：Apple Silicon（ARM64），包括 M 系列芯片以及搭载 A18 Pro 芯片的 MacBook Neo 等 Apple 芯片机型。

3. 首次打开说明（本地签名版本）
   当前安装包使用本地签名，尚未经过 Apple 官方公证（Notarization）。
   如首次双击时 macOS 提示无法验证开发者，请勿关闭系统 Gatekeeper：
   - 可在「访达」中右键点击「格转.app」选择「打开」，或在「系统设置 → 隐私与安全性」底部点击「仍要打开」。

4. 可选外部引擎
   - 核心视频、音频、图片、PDF、字幕、Markdown、OCR 均已内置或调用系统能力，无需联网即可使用。
   - Word / Excel / PPT 转 PDF 默认调用本机 Pages / Numbers / Keynote（首次会请求系统自动化权限），也可安装 LibreOffice 获得后台高保真转换。
   - 如需 EPUB 与 MOBI / AZW3 互转，可自行安装 Calibre 后重启格转。
EOF

cat > "$STAGE/第三方组件与许可说明.txt" <<EOF
格转（FormatCraft）${VERSION} — 第三方组件与许可说明

1. 内置 FFmpeg
   应用包内（Contents/Resources/bin/ffmpeg）附带静态编译的 ARM64 FFmpeg 7.1，包含 libx264、libx265、libmp3lame、libwebp、libopus、libass 等编码库。
   完整许可证见应用包内 Contents/Resources/bin/FFMPEG-LICENSE。
   重要提示：如面向公众正式公开分发本软件，请务必核对并满足 FFmpeg 及其 GPL/LGPL 编码库对应的源代码提供与许可声明要求。

2. 系统框架
   使用 macOS 原生 SwiftUI、AppKit、ImageIO、CoreGraphics、PDFKit、Vision、AVFoundation、AVKit 框架。

3. 可选外部软件（不包含在本安装包中）
   Apple iWork（Pages / Numbers / Keynote）、LibreOffice、Calibre。
EOF

echo "▸ 生成 DMG：$DMG_OUT"
rm -f "$DMG_OUT"
hdiutil create -volname "格转 ${VERSION}" -srcfolder "$STAGE" -ov -format UDZO "$DMG_OUT" >/dev/null
rm -rf "$STAGE"

ls -lh "$DMG_OUT"
echo "✓ DMG 已生成：$DMG_OUT"
