// Renders the app icon: Lucide's "scan-line" as the frame with "book-open-text" inside, white on a dark-blue
// macOS-style tile with the same light gradient as SnapScan's icon. Sources: scripts/icon/*.svg (ISC, see README there).
// Usage: swift scripts/make-icon.swift <output.icns> [preview-512.png]   (writes via an .iconset and iconutil)
import AppKit

let iconDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("icon")

/// The `d` attributes of the `<path>` elements of a Lucide SVG (24 x 24 grid).
func paths(_ name: String) -> [String] {
    let svg = try! String(contentsOf: iconDir.appendingPathComponent(name), encoding: .utf8)
    let re = try! NSRegularExpression(pattern: #"<path d="([^"]+)""#)
    return re.matches(in: svg, range: NSRange(svg.startIndex..., in: svg)).map { String(svg[Range($0.range(at: 1), in: svg)!]) }
}

// scan-line = four corner brackets + the horizontal line "M7 12h10"; draw the line last, over the book.
let scan = paths("scan-line.svg")
let frame = scan.filter { !$0.contains("12h") }
let line = scan.filter { $0.contains("12h") }
let book = paths("book-open-text.svg")
let bookScale = 0.66
let bookShift = 12 * (1 - bookScale)   // x; y centres the book between its text marks (y 9, 13) so the scan line runs between them
func group(_ ds: [String], _ attrs: String) -> String {
    "<g \(attrs)>" + ds.map { "<path d=\"\($0)\"/>" }.joined() + "</g>"
}
let glyphSVG = """
<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke-linecap="round" stroke-linejoin="round">
\(group(frame, "stroke=\"#ffffff\" stroke-width=\"1.6\""))
\(group(book, "stroke=\"#ffffff\" stroke-width=\"\(1.25 / bookScale)\" transform=\"translate(\(bookShift) \(12 - 11 * bookScale)) scale(\(bookScale))\""))
\(group(line, "stroke=\"#11306b\" stroke-width=\"2.0\""))
\(group(line, "stroke=\"#7fd8ff\" stroke-width=\"1.0\""))
</svg>
"""
let glyph = NSImage(data: glyphSVG.data(using: .utf8)!)!

func render(size: Int) -> Data {
    let s = CGFloat(size)
    let image = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        // macOS icon grid: the tile is 824/1024 of the canvas, centred, with a soft shadow.
        let tile = NSRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = s * 14 / 1024
        shadow.shadowOffset = NSSize(width: 0, height: -s * 8 / 1024)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        let path = NSBezierPath(roundedRect: tile, xRadius: s * 185 / 1024, yRadius: s * 185 / 1024)
        NSColor(red: 0.07, green: 0.19, blue: 0.45, alpha: 1).setFill()   // dark blue (SnapScan: teal)
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        // A light top-to-bottom gradient on the tile.
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSGradient(starting: NSColor(white: 1, alpha: 0.16), ending: NSColor(white: 0, alpha: 0.10))?.draw(in: tile, angle: -90)
        NSGraphicsContext.restoreGraphicsState()

        // The glyph: the 24-unit grid spans 64 % of the canvas.
        let g = s * 0.64
        glyph.draw(in: NSRect(x: (s - g) / 2, y: (s - g) / 2, width: g, height: g))
        return true
    }
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: s, height: s))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns")
if CommandLine.arguments.count > 2 {
    try render(size: 512).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
let iconset = out.deletingPathExtension().appendingPathExtension("iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try render(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
print("Wrote \(out.path) (status \(p.terminationStatus))")
