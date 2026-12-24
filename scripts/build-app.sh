#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Wallpaper Mac"
BUNDLE_ID="com.wallpaper.mac"
VERSION="${VERSION:-2.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-200}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

PACKAGE_ARTIFACTS="${PACKAGE_ARTIFACTS:-1}"
ARCH_MODE="${ARCH_MODE:-universal}" # universal | native

echo "==> Building Wallpaper Mac v${VERSION} (${ARCH_MODE})..."
cd "$ROOT_DIR"

if [[ "$ARCH_MODE" == "universal" ]]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/WallpaperMac"
else
  swift build -c release
  BIN_PATH="$(swift build -c release --show-bin-path)/WallpaperMac"
fi

if [[ ! -f "$BIN_PATH" ]]; then
  echo "ERROR: Built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Generating native AppIcon.icns..."
ICON_WORK="$(mktemp -d)"
trap 'rm -rf "$ICON_WORK"' EXIT
ICONSET_DIR="$ICON_WORK/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let outDir = CommandLine.arguments[1]

func renderIcon(pixelSize: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }

    let s = CGFloat(pixelSize)
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225

    // Clip to macOS squircle-like rounded rect
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.addPath(path)
    ctx.clip()

    // Rich midnight aurora gradient background
    let colors = [
        NSColor(calibratedRed: 0.09, green: 0.13, blue: 0.28, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.17, green: 0.25, blue: 0.56, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.36, green: 0.22, blue: 0.62, alpha: 1.0).cgColor
    ] as CFArray
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY),
            options: []
        )
    }

    // Glowing cyan/teal aurora orb
    let orbColors = [
        NSColor(calibratedRed: 0.22, green: 0.85, blue: 0.92, alpha: 0.72).cgColor,
        NSColor(calibratedRed: 0.22, green: 0.85, blue: 0.92, alpha: 0.0).cgColor
    ] as CFArray
    if let orb = CGGradient(colorsSpace: colorSpace, colors: orbColors, locations: [0.0, 1.0]) {
        let center = CGPoint(x: rect.minX + rect.width * 0.68, y: rect.minY + rect.height * 0.68)
        ctx.drawRadialGradient(orb, startCenter: center, startRadius: 0, endCenter: center, endRadius: rect.width * 0.45, options: [])
    }

    // Stylized layered mountain silhouette (wallpaper motif)
    let backMountain = CGMutablePath()
    backMountain.move(to: CGPoint(x: rect.minX, y: rect.minY))
    backMountain.addLine(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.36))
    backMountain.addLine(to: CGPoint(x: rect.minX + rect.width * 0.34, y: rect.minY + rect.height * 0.54))
    backMountain.addLine(to: CGPoint(x: rect.minX + rect.width * 0.62, y: rect.minY + rect.height * 0.34))
    backMountain.addLine(to: CGPoint(x: rect.minX + rect.width * 0.84, y: rect.minY + rect.height * 0.48))
    backMountain.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.36))
    backMountain.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    backMountain.closeSubpath()
    ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.26, alpha: 0.65).cgColor)
    ctx.addPath(backMountain)
    ctx.fillPath()

    let frontMountain = CGMutablePath()
    frontMountain.move(to: CGPoint(x: rect.minX, y: rect.minY))
    frontMountain.addLine(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.24))
    frontMountain.addLine(to: CGPoint(x: rect.minX + rect.width * 0.28, y: rect.minY + rect.height * 0.40))
    frontMountain.addLine(to: CGPoint(x: rect.minX + rect.width * 0.56, y: rect.minY + rect.height * 0.20))
    frontMountain.addLine(to: CGPoint(x: rect.minX + rect.width * 0.78, y: rect.minY + rect.height * 0.34))
    frontMountain.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.22))
    frontMountain.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    frontMountain.closeSubpath()
    ctx.setFillColor(NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.16, alpha: 0.88).cgColor)
    ctx.addPath(frontMountain)
    ctx.fillPath()

    // Crisp luminous play badge (dynamic live wallpaper symbol)
    let badgeCenter = CGPoint(x: rect.midX, y: rect.midY + rect.height * 0.06)
    let badgeR = rect.width * 0.18
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.20).cgColor)
    ctx.fillEllipse(in: CGRect(x: badgeCenter.x - badgeR, y: badgeCenter.y - badgeR, width: badgeR * 2, height: badgeR * 2))
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.72).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.014))
    ctx.strokeEllipse(in: CGRect(x: badgeCenter.x - badgeR, y: badgeCenter.y - badgeR, width: badgeR * 2, height: badgeR * 2))

    let tri = CGMutablePath()
    let triR = badgeR * 0.46
    tri.move(to: CGPoint(x: badgeCenter.x - triR * 0.55, y: badgeCenter.y + triR * 0.88))
    tri.addLine(to: CGPoint(x: badgeCenter.x + triR * 1.05, y: badgeCenter.y))
    tri.addLine(to: CGPoint(x: badgeCenter.x - triR * 0.55, y: badgeCenter.y - triR * 0.88))
    tri.closeSubpath()
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    ctx.addPath(tri)
    ctx.fillPath()

    // Subtle glass inner border
    ctx.addPath(path)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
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

for (name, size) in specs {
    if let data = renderIcon(pixelSize: size) {
        try data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
    }
}
SWIFT

iconutil -c icns "$ICONSET_DIR" -o "$ICON_WORK/AppIcon.icns"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/WallpaperMac"
strip -x "$MACOS_DIR/WallpaperMac" || true
chmod +x "$MACOS_DIR/WallpaperMac"
cp "$ICON_WORK/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
cp "$ROOT_DIR/Sources/WallpaperMacCore/Resources/online-wallpapers.json" "$RESOURCES_DIR/online-wallpapers.json"

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>WallpaperMac</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Wallpaper Mac. MIT License.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
EOF

echo "==> Ad-hoc code signing..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Bundle info:"
file "$MACOS_DIR/WallpaperMac"
du -sh "$APP_BUNDLE"

if [[ "$PACKAGE_ARTIFACTS" == "1" ]]; then
  ZIP_PATH="$DIST_DIR/Wallpaper-Mac-${VERSION}-universal.zip"
  DMG_PATH="$DIST_DIR/Wallpaper-Mac-${VERSION}-universal.dmg"
  DMG_STAGE="$ICON_WORK/dmg_stage"

  echo "==> Creating ZIP archive: $ZIP_PATH"
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

  echo "==> Creating DMG installer: $DMG_PATH"
  rm -f "$DMG_PATH"
  mkdir -p "$DMG_STAGE"
  cp -R "$APP_BUNDLE" "$DMG_STAGE/"
  ln -s /Applications "$DMG_STAGE/Applications"
  hdiutil create -volname "${APP_NAME} ${VERSION}" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null

  echo "==> Packaged deliverables:"
  ls -lh "$ZIP_PATH" "$DMG_PATH"
fi
