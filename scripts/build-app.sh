#!/bin/zsh
# 构建可双击运行的 build/格转.app
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
APP="$ROOT/build/格转.app"
FFMPEG="$ROOT/Vendor/bin/ffmpeg"
if [[ ! -x "$FFMPEG" ]]; then
  for cand in "${FORMATCRAFT_FFMPEG:-}" /opt/homebrew/bin/ffmpeg /usr/local/bin/ffmpeg "$(command -v ffmpeg 2>/dev/null || true)"; do
    if [[ -n "$cand" && -x "$cand" ]]; then FFMPEG="$cand"; break; fi
  done
fi
[[ -x "$FFMPEG" ]] || { echo "找不到 ffmpeg：请先安装（brew install ffmpeg）或放置静态二进制到 Vendor/bin/ffmpeg"; exit 1; }

echo "▸ 编译 release"
swift build -c release --product FormatCraftApp
BIN="$(swift build -c release --show-bin-path)/FormatCraftApp"

echo "▸ 生成图标"
ICON_WORK="$ROOT/build/icon"
rm -rf "$ICON_WORK"; mkdir -p "$ICON_WORK/AppIcon.iconset"
swift "$ROOT/scripts/make-icon.swift" "$ICON_WORK/icon_1024.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICON_WORK/icon_1024.png" --out "$ICON_WORK/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$ICON_WORK/icon_1024.png" --out "$ICON_WORK/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICON_WORK/AppIcon.iconset" -o "$ICON_WORK/AppIcon.icns"

echo "▸ 组装 .app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"
cp "$BIN" "$APP/Contents/MacOS/FormatCraft"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ICON_WORK/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$FFMPEG" "$APP/Contents/Resources/bin/ffmpeg"
[[ -f "$ROOT/Vendor/bin/FFMPEG-LICENSE" ]] && cp "$ROOT/Vendor/bin/FFMPEG-LICENSE" "$APP/Contents/Resources/bin/"
[[ -f "$ROOT/Vendor/bin/FFmpeg说明.txt" ]] && cp "$ROOT/Vendor/bin/FFmpeg说明.txt" "$APP/Contents/Resources/bin/"
chmod +x "$APP/Contents/Resources/bin/ffmpeg"
xattr -cr "$APP"

echo "▸ 本地签名（ad-hoc）"
codesign --force --sign - "$APP/Contents/Resources/bin/ffmpeg"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

du -sh "$APP"
echo "✓ 完成：$APP"
