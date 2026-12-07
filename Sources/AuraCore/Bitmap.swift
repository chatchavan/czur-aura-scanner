import CoreGraphics
import Foundation
import ImageIO

public struct PixelRect: Sendable, Equatable {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

/// 8-bit RGBX bitmap (4 bytes per pixel, last byte unused).
extension Bitmap {
    /// Resampled to `round(height * factor)` rows, linear between rows (the width is unchanged).
    public func scaledVertically(by factor: Double) -> Bitmap {
        let nh = max(1, Int((Double(height) * factor).rounded()))
        guard nh != height else { return self }
        var out = [UInt8](repeating: 0, count: width * nh * 4)
        let rowBytes = width * 4
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<nh {
                    let sy = min(max((Double(y) + 0.5) / factor - 0.5, 0), Double(height - 1))
                    let y0 = Int(sy), y1 = min(y0 + 1, height - 1)
                    let t = Float(sy - Double(y0))
                    let a = y0 * rowBytes, b = y1 * rowBytes, o = y * rowBytes
                    for i in 0..<rowBytes {
                        dst[o + i] = UInt8(Float(src[a + i]) * (1 - t) + Float(src[b + i]) * t + 0.5)
                    }
                }
            }
        }
        return Bitmap(width: width, height: nh, pixels: out)
    }
}

public struct Bitmap: Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height * 4)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// A bitmap filled with one grey level.
    public init(width: Int, height: Int, grey: UInt8) {
        self.init(width: width, height: height, pixels: [UInt8](repeating: grey, count: width * height * 4))
    }

    public static func load(_ url: URL) throws -> Bitmap {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw ScanError.scannerFailed("Cannot read image \(url.lastPathComponent)") }
        return try Bitmap(cgImage: image)
    }

    public init(cgImage image: CGImage) throws {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw ScanError.scannerFailed("Cannot create bitmap context") }
        self.init(width: w, height: h, pixels: buf)
    }

    /// Luminance (0-255) of the pixel at byte offset `i` (= (y*width+x)*4).
    @inline(__always)
    public func luma(at i: Int) -> Int {
        (Int(pixels[i]) * 77 + Int(pixels[i + 1]) * 151 + Int(pixels[i + 2]) * 28) >> 8
    }

    /// Brightest channel (HSV value).
    public func value(at i: Int) -> Int { Int(max(pixels[i], pixels[i + 1], pixels[i + 2])) }

    public func cropped(to r: PixelRect) -> Bitmap {
        let rect = PixelRect(
            x: max(0, r.x), y: max(0, r.y),
            width: min(r.width, width - max(0, r.x)), height: min(r.height, height - max(0, r.y)))
        if rect == PixelRect(x: 0, y: 0, width: width, height: height) { return self }
        var out = [UInt8](repeating: 0, count: rect.width * rect.height * 4)
        for row in 0..<rect.height {
            let src = ((rect.y + row) * width + rect.x) * 4
            let dst = row * rect.width * 4
            out.replaceSubrange(dst..<dst + rect.width * 4, with: pixels[src..<src + rect.width * 4])
        }
        return Bitmap(width: rect.width, height: rect.height, pixels: out)
    }

    public func cgImage(gray: Bool = false) -> CGImage? {
        if gray { return grayCGImage() }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func grayCGImage() -> CGImage? {
        var g = [UInt8](repeating: 0, count: width * height)
        for p in 0..<(width * height) { g[p] = UInt8(luma(at: p * 4)) }
        guard let provider = CGDataProvider(data: Data(g) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
