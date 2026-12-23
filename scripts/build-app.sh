#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="心流"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "==> Building Xinliu (release)..."
cd "${ROOT_DIR}"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/Xinliu"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: Binary not found at ${BIN_PATH}"
  exit 1
fi

echo "==> Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/Xinliu"
cp "${ROOT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
chmod +x "${ROOT_DIR}/scripts/xinliu-notify.sh"

# Generate a clean native AppIcon.icns using Swift + AppKit + iconutil
ICONSET_DIR="${ROOT_DIR}/build/AppIcon.iconset"
rm -rf "${ICONSET_DIR}"
mkdir -p "${ICONSET_DIR}"

swift - "${ICONSET_DIR}" <<'SWIFT'
import AppKit

let outDir = CommandLine.arguments[1]
let sizes: [(String, CGFloat)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, size) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size),
        pixelsHigh: Int(size),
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

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let path = NSBezierPath(roundedRect: cardRect, xRadius: size * 0.22, yRadius: size * 0.22)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.07, green: 0.14, blue: 0.28, alpha: 1.0),
        NSColor(calibratedRed: 0.08, green: 0.42, blue: 0.68, alpha: 1.0),
        NSColor(calibratedRed: 0.14, green: 0.75, blue: 0.78, alpha: 1.0)
    ])!
    gradient.draw(in: path, angle: -45)

    // Draw flowing wave curve representing "心流"
    let wave = NSBezierPath()
    wave.lineWidth = max(1.5, size * 0.068)
    wave.lineCapStyle = .round
    wave.lineJoinStyle = .round
    wave.move(to: NSPoint(x: size * 0.22, y: size * 0.48))
    wave.curve(
        to: NSPoint(x: size * 0.50, y: size * 0.56),
        controlPoint1: NSPoint(x: size * 0.32, y: size * 0.72),
        controlPoint2: NSPoint(x: size * 0.40, y: size * 0.34)
    )
    wave.curve(
        to: NSPoint(x: size * 0.78, y: size * 0.52),
        controlPoint1: NSPoint(x: size * 0.60, y: size * 0.76),
        controlPoint2: NSPoint(x: size * 0.68, y: size * 0.36)
    )
    NSColor.white.withAlphaComponent(0.95).setStroke()
    wave.stroke()

    NSGraphicsContext.restoreGraphicsState()

    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
    }
}
SWIFT

if iconutil -c icns "${ICONSET_DIR}" -o "${RESOURCES_DIR}/AppIcon.icns" 2>/dev/null; then
  rm -rf "${ICONSET_DIR}"
else
  echo "Warning: iconutil skipped, continuing without custom icns"
  rm -rf "${ICONSET_DIR}"
fi

# Prefer stable Apple signing certificate so macOS Accessibility & Automation permissions persist across rebuilds
SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:|Apple Development:/ {print $2; exit}')"
if [[ -n "${SIGN_ID}" ]]; then
  echo "==> Signing ${APP_BUNDLE} with ${SIGN_ID}..."
  codesign --force --deep --timestamp=none --sign "${SIGN_ID}" "${APP_BUNDLE}"
else
  echo "==> Ad-hoc codesigning ${APP_BUNDLE}..."
  codesign --force --deep --sign - "${APP_BUNDLE}"
fi

echo "==> Done! Launch with:"
echo "    open \"${APP_BUNDLE}\""
