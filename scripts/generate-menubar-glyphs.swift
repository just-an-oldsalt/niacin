import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Generates the Niacin menu bar glyph: a vitamin capsule set on a diagonal,
// split by a seam across its short axis. Two variants mirroring the
// outline/filled convention of SF Symbols (cup.and.saucer / .fill):
//
//   outline — stroked capsule + seam line  (idle: system may sleep)
//   filled  — solid capsule, seam knocked out as a gap (active: staying awake)
//
// Both render on an identical canvas so the menu bar doesn't shift on toggle.
// Pure black + alpha: these are template images, macOS tints them.

let canvas: CGFloat = 18          // menu bar glyphs sit comfortably at 18pt
let capsuleLength: CGFloat = 15.5
let capsuleWidth: CGFloat = 7.2
let strokeWidth: CGFloat = 1.4
let seamGap: CGFloat = 1.5        // width of the knocked-out seam on the filled variant
let angle: CGFloat = -.pi / 4     // lower-left to upper-right

// Stadium (fully rounded rect) centred on the origin, long axis along x.
func capsulePath() -> CGPath {
    let r = capsuleWidth / 2
    let rect = CGRect(x: -capsuleLength / 2, y: -capsuleWidth / 2,
                      width: capsuleLength, height: capsuleWidth)
    return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
}

func draw(filled: Bool, in ctx: CGContext) {
    ctx.saveGState()
    ctx.translateBy(x: canvas / 2, y: canvas / 2)
    ctx.rotate(by: angle)
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))

    let path = capsulePath()
    let half = capsuleWidth        // enough to clear the rounded cap

    if filled {
        // Fill each half separately, leaving `seamGap` of empty canvas between
        // them. Clipping rather than blend-mode erasure keeps this valid PDF.
        for sign in [CGFloat(-1), CGFloat(1)] {
            ctx.saveGState()
            let clip = sign < 0
                ? CGRect(x: -capsuleLength, y: -half, width: capsuleLength - seamGap / 2, height: half * 2)
                : CGRect(x: seamGap / 2, y: -half, width: capsuleLength, height: half * 2)
            ctx.clip(to: clip)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()
        }
    } else {
        ctx.setLineWidth(strokeWidth)
        ctx.addPath(path)
        ctx.strokePath()
        // Seam: a full-width rule across the short axis.
        ctx.move(to: CGPoint(x: 0, y: -capsuleWidth / 2 + strokeWidth / 2))
        ctx.addLine(to: CGPoint(x: 0, y: capsuleWidth / 2 - strokeWidth / 2))
        ctx.strokePath()
    }
    ctx.restoreGState()
}

func writePDF(filled: Bool, to url: URL) {
    var box = CGRect(x: 0, y: 0, width: canvas, height: canvas)
    guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else {
        fatalError("could not open PDF context at \(url.path)")
    }
    ctx.beginPDFPage(nil)
    draw(filled: filled, in: ctx)
    ctx.endPDFPage()
    ctx.closePDF()
}

// Preview renders so the glyph can be eyeballed at real menu bar size.
func writePNG(filled: Bool, pixels: Int, to url: URL) {
    let scale = CGFloat(pixels) / canvas
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels,
                              bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
    // White ground so the black template glyph is visible in the preview.
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    ctx.scaleBy(x: scale, y: scale)
    draw(filled: filled, in: ctx)
    guard let image = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

// Usage: swift scripts/generate-menubar-glyphs.swift <output-dir>
// Regenerate into a scratch dir, eyeball the preview PNGs, then copy
// capsule.pdf / capsule-fill.pdf into the matching .imageset folders under
// niacin/Assets.xcassets/.
let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

for (name, filled) in [("capsule", false), ("capsule-fill", true)] {
    writePDF(filled: filled, to: outDir.appendingPathComponent("\(name).pdf"))
    for px in [16, 18, 36, 128] {
        writePNG(filled: filled, pixels: px, to: outDir.appendingPathComponent("preview-\(name)-\(px).png"))
    }
}
print("wrote glyphs to \(outDir.path)")
