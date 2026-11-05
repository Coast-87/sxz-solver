#!/bin/bash
# makeicon.sh —— 从 Resources/AppIcon.svg 生成 AppIcon.icns
# 依赖：Google Chrome（把 SVG 渲染成 PNG）+ sips + iconutil（系统自带）
set -euo pipefail
cd "$(dirname "$0")/.."

SVG="Resources/AppIcon.svg"
ICNS="Resources/AppIcon.icns"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

[ -f "$SVG" ] || { echo "缺少 $SVG"; exit 1; }
[ -x "$CHROME" ] || { echo "需要 Google Chrome 来渲染 SVG（或改用 rsvg-convert）"; exit 1; }

cat > "$TMP/icon.html" <<'HTML'
<!doctype html><meta charset="utf-8">
<style>html,body{margin:0;padding:0;background:transparent;width:1024px;height:1024px;overflow:hidden}
svg{display:block}</style>
HTML
cat "$SVG" >> "$TMP/icon.html"

echo "==> 渲染 1024px PNG"
"$CHROME" --headless=new --disable-gpu --hide-scrollbars \
  --default-background-color=00000000 --window-size=1024,1024 \
  --screenshot="$TMP/icon-1024.png" "file://$TMP/icon.html" >/dev/null 2>&1

ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size "$TMP/icon-1024.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  [ $double -le 1024 ] && sips -z $double $double "$TMP/icon-1024.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done

echo "==> 打包 icns"
iconutil -c icns "$ICONSET" -o "$ICNS"
cp "$TMP/icon-1024.png" Resources/AppIcon-1024.png
echo "==> 完成: $ICNS ($(du -h "$ICNS" | cut -f1))  预览: Resources/AppIcon-1024.png"
