// Builds the Marin Trail Project app icon from Resources/icon/topo-original.png (white topo
// contour lines on black): the lines become a sky-blue → mint gradient over a deep ocean-blue →
// forest-green background, on a macOS-style rounded square.
//
// Run with: ./tools/make_icon.sh

import AppKit
import CoreGraphics

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let iconDir = root.appendingPathComponent("Resources/icon")

// Palette: each gradient runs top-left → bottom-right.
let backgroundColors = [CGColor(srgbRed: 0.05, green: 0.20, blue: 0.38, alpha: 1),   // ocean blue
                        CGColor(srgbRed: 0.03, green: 0.24, blue: 0.27, alpha: 1),   // deep teal
                        CGColor(srgbRed: 0.04, green: 0.29, blue: 0.20, alpha: 1)]   // forest green
let lineColors = [CGColor(srgbRed: 0.60, green: 0.84, blue: 1.00, alpha: 1),         // sky blue
                  CGColor(srgbRed: 0.62, green: 0.93, blue: 0.84, alpha: 1),         // seafoam
                  CGColor(srgbRed: 0.68, green: 0.95, blue: 0.62, alpha: 1)]         // mint green

// MARK: - Contour mask from the source

let source = NSImage(contentsOf: iconDir.appendingPathComponent("topo-original.png"))!
    .cgImage(forProposedRect: nil, context: nil, hints: nil)!
let w = source.width, h = source.height
let gray = CGColorSpaceCreateDeviceGray()
let srcCtx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                       space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
srcCtx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
let px = srcCtx.data!.bindMemory(to: UInt8.self, capacity: w * h)

// The artwork sits inside a black frame; crop to the square spanned by the lines.
var minX = w, maxX = 0, minY = h, maxY = 0
for y in 0..<h { for x in 0..<w where px[y * w + x] > 128 {
    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
} }
let side = min(maxX - minX, maxY - minY)
let crop = srcCtx.makeImage()!.cropping(to: CGRect(x: (minX + maxX - side) / 2, y: (minY + maxY - side) / 2,
                                                   width: side, height: side))!

// MARK: - App icon (1024 × 1024, macOS rounded-square grid)

let size = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let icon = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                     space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
icon.interpolationQuality = .high

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: [0, 0.5, 1])!
}
let topLeft = CGPoint(x: body.minX, y: body.maxY), bottomRight = CGPoint(x: body.maxX, y: body.minY)

// Soft drop shadow, as on standard macOS icons.
icon.saveGState()
icon.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.35))
icon.addPath(shape)
icon.setFillColor(backgroundColors[1])
icon.fillPath()
icon.restoreGState()

icon.saveGState()
icon.addPath(shape)
icon.clip()
icon.drawLinearGradient(gradient(backgroundColors), start: topLeft, end: bottomRight, options: [])
// Gentle light from the top-left keeps the background from looking flat.
icon.drawRadialGradient(
    CGGradient(colorsSpace: rgb, colors: [CGColor(gray: 1, alpha: 0.10), CGColor(gray: 1, alpha: 0)] as CFArray,
               locations: [0, 1])!,
    startCenter: CGPoint(x: body.minX + 200, y: body.maxY - 200), startRadius: 0,
    endCenter: CGPoint(x: body.minX + 200, y: body.maxY - 200), endRadius: 760, options: [])
// Contour lines: the source's brightness is the mask for the line gradient.
icon.clip(to: body, mask: crop)
icon.drawLinearGradient(gradient(lineColors), start: topLeft, end: bottomRight, options: [])
icon.restoreGState()

let out = iconDir.appendingPathComponent("AppIcon-1024.png")
let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, icon.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("Wrote \(out.path)")
