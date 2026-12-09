#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Block"
APP_DIR="$ROOT_DIR/dist/${APP_NAME}.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"
ENTITLEMENTS="$ROOT_DIR/scripts/Jarvis.entitlements"

echo "==> Building release binaries (Block + block-mcp)..."
cd "$ROOT_DIR"
swift build -c release

echo "==> Packaging ${APP_DIR}..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

cp "$ROOT_DIR/.build/release/JarvisApp" "$MACOS_DIR/Block"
cp "$ROOT_DIR/.build/release/jarvis-mcp" "$MACOS_DIR/block-mcp"
cp "$ROOT_DIR/scripts/parakeet_worker.py" "$RES_DIR/parakeet_worker.py"
chmod +x "$MACOS_DIR/Block" "$MACOS_DIR/block-mcp" "$RES_DIR/parakeet_worker.py"

if [[ -d "$ROOT_DIR/Resources/Fonts" ]]; then
  mkdir -p "$RES_DIR/Fonts"
  cp "$ROOT_DIR/Resources/Fonts/"*.ttf "$RES_DIR/Fonts/" 2>/dev/null || true
  cp "$ROOT_DIR/Resources/Fonts/"*.txt "$RES_DIR/Fonts/" 2>/dev/null || true
fi

echo "==> Building vector macOS squircle AppIcon.icns (2:1 dimetric Block mark)..."
SQUIRCLE_PNG="/tmp/BlockAppIcon1024.png"
swift - "$SQUIRCLE_PNG" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let outPath = CommandLine.arguments[1]
let canvasSize = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: canvasSize,
    pixelsHigh: canvasSize,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

// Flip to top-down coordinates so geometry matches SwiftUI Canvas 1:1
ctx.translateBy(x: 0, y: CGFloat(canvasSize))
ctx.scaleBy(x: 1, y: -1)

// Apple HIG macOS icon safe area: 824x824 centered squircle with radius 185
let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let squirclePath = CGPath(roundedRect: iconRect, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Subtle drop shadow under squircle (y-flipped -> +18 is downward)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 18), blur: 32, color: NSColor.black.withAlphaComponent(0.45).cgColor)
ctx.setFillColor(NSColor(red: 0x0B/255.0, green: 0x0B/255.0, blue: 0x0D/255.0, alpha: 1).cgColor)
ctx.addPath(squirclePath)
ctx.fillPath()
ctx.restoreGState()

// Dark obsidian gradient squircle background (#1C1C1F -> #0B0B0D)
ctx.saveGState()
ctx.addPath(squirclePath)
ctx.clip()
let cs = CGColorSpaceCreateDeviceRGB()
let grad = CGGradient(
    colorsSpace: cs,
    colors: [
        NSColor(red: 0x1C/255.0, green: 0x1C/255.0, blue: 0x1F/255.0, alpha: 1).cgColor,
        NSColor(red: 0x0B/255.0, green: 0x0B/255.0, blue: 0x0D/255.0, alpha: 1).cgColor
    ] as CFArray,
    locations: [0, 1]
)!
ctx.drawLinearGradient(
    grad,
    start: CGPoint(x: iconRect.midX, y: iconRect.minY),
    end: CGPoint(x: iconRect.midX, y: iconRect.maxY),
    options: []
)

// Pure vector 2:1 dimetric 3-face seamed Block cube (560x560 mark box -> cube width ~420px, uniform 35px seams)
let markSize: CGFloat = 560
let markRect = CGRect(
    x: iconRect.midX - markSize / 2.0,
    y: iconRect.midY - markSize / 2.0,
    width: markSize,
    height: markSize
)
let s = markSize / 24.0
let ox = markRect.minX
let oy = markRect.minY
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }

func roundedPolygon(_ pts: [CGPoint], radius: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let n = pts.count
    for i in 0..<n {
        let prev = pts[(i - 1 + n) % n]
        let curr = pts[i]
        let next = pts[(i + 1) % n]
        let v1 = CGPoint(x: prev.x - curr.x, y: prev.y - curr.y)
        let v2 = CGPoint(x: next.x - curr.x, y: next.y - curr.y)
        let l1 = hypot(v1.x, v1.y)
        let l2 = hypot(v2.x, v2.y)
        let r = min(radius, min(l1, l2) * 0.35)
        let pStart = CGPoint(x: curr.x + v1.x / l1 * r, y: curr.y + v1.y / l1 * r)
        let pEnd = CGPoint(x: curr.x + v2.x / l2 * r, y: curr.y + v2.y / l2 * r)
        if i == 0 { p.move(to: pStart) } else { p.addLine(to: pStart) }
        p.addQuadCurve(to: pEnd, control: curr)
    }
    p.closeSubpath()
    return p
}

let d: CGFloat = 0.75
let k: CGFloat = d * sqrt(5.0) / 2.0
let cr: CGFloat = 0.75 * s

let topPts = [
    pt(12, 2.5),
    pt(21 - k, 7.0 - 0.5 * k),
    pt(12, 11.5 - k),
    pt(3 + k, 7.0 - 0.5 * k)
]
let leftPts = [
    pt(3, 7.0 + k),
    pt(12 - d, 11.5 - 0.5 * d + k),
    pt(12 - d, 21.5 - 0.5 * d),
    pt(3, 17.0)
]
let rightPts = [
    pt(12 + d, 11.5 - 0.5 * d + k),
    pt(21, 7.0 + k),
    pt(21, 17.0),
    pt(12 + d, 21.5 - 0.5 * d)
]

ctx.setFillColor(NSColor(red: 0xF5/255.0, green: 0xF5/255.0, blue: 0xF7/255.0, alpha: 1).cgColor)
ctx.addPath(roundedPolygon(topPts, radius: cr))
ctx.fillPath()

ctx.setFillColor(NSColor(red: 0x8E/255.0, green: 0x8E/255.0, blue: 0x93/255.0, alpha: 1).cgColor)
ctx.addPath(roundedPolygon(leftPts, radius: cr))
ctx.fillPath()

ctx.setFillColor(NSColor(red: 0x48/255.0, green: 0x48/255.0, blue: 0x4A/255.0, alpha: 1).cgColor)
ctx.addPath(roundedPolygon(rightPts, radius: cr))
ctx.fillPath()
ctx.restoreGState()

// Hairline specular inner rim
ctx.saveGState()
ctx.addPath(squirclePath)
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
ctx.setLineWidth(2.5)
ctx.strokePath()
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()
let data = rep.representation(using: .png, properties: [:])!
try data.write(to: URL(fileURLWithPath: outPath))
SWIFT

ICONSET="/tmp/BlockAppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for sz in 16 32 128 256 512; do
  sips -s format png -z "$sz" "$sz" "$SQUIRCLE_PNG" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sz2=$((sz * 2))
  sips -s format png -z "$sz2" "$sz2" "$SQUIRCLE_PNG" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RES_DIR/AppIcon.icns"
rm -rf "$ICONSET" "$SQUIRCLE_PNG"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleDisplayName</key>
    <string>Block</string>
    <key>CFBundleExecutable</key>
    <string>Block</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.alexkornev.block</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Block</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.4.0</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Доступ к микрофону нужен для локальных голосовых команд, диктовки и встреч Block на устройстве.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Локальное распознавание речи нужно для мгновенного выполнения голосовых команд Block без интернета.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>Доступ к системному звуку нужен для локального живого транскрипта встреч и созвонов по спикерам без облаков и ботов.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Доступ к захвату окна нужен для локального распознавания текста под курсором и голосовых баг-пакетов.</string>
    <key>ATSApplicationFontsPath</key>
    <string>Fonts</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Sign nested executable first, then main bundle explicitly with audio-input entitlement
SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/{print $2; exit}')
if [[ -n "${SIGN_ID:-}" ]]; then
  echo "==> Signing nested block-mcp & Block.app with: $SIGN_ID"
  codesign --force --options runtime --sign "$SIGN_ID" "$MACOS_DIR/block-mcp"
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign "$SIGN_ID" "$APP_DIR"
else
  echo "==> Ad-hoc signing with entitlements..."
  codesign --force --sign - "$MACOS_DIR/block-mcp"
  codesign --force --entitlements "$ENTITLEMENTS" --sign - "$APP_DIR"
fi

echo "==> Verifying signature and audio-input entitlement..."
codesign --verify --deep --strict "$APP_DIR"
codesign -d --entitlements :- "$APP_DIR" 2>/dev/null | grep -q "com.apple.security.device.audio-input"

mkdir -p "$HOME/.local/bin"
ln -sfn "$MACOS_DIR/block-mcp" "$HOME/.local/bin/block-mcp"
echo "==> Updated symlink: $HOME/.local/bin/block-mcp -> $MACOS_DIR/block-mcp"

echo "==> Done: $APP_DIR"
ls -lh "$MACOS_DIR/Block" "$MACOS_DIR/block-mcp" "$HOME/.local/bin/block-mcp" "$RES_DIR/AppIcon.icns"
