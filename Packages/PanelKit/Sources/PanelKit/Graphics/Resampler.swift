import CoreGraphics
import Foundation

/// Where the source sits in the panel frame.
public enum Placement: Equatable, Sendable {
    /// Whole image visible, black bars where the shape differs.
    case fit
    /// Fills the frame, cropping the overflow.
    case fill
    /// Ignores aspect ratio.
    case stretch
}

/// Zoom and pan chosen by the user. `centerX`/`centerY` are the point of the
/// source (0...1) that lands in the middle of the panel.
public struct CropSpec: Equatable, Codable, Sendable {
    public var zoom: Double
    public var centerX: Double
    public var centerY: Double

    public init(zoom: Double = 1, centerX: Double = 0.5, centerY: Double = 0.5) {
        self.zoom = zoom
        self.centerX = centerX
        self.centerY = centerY
    }

    public static let centered = CropSpec()
}

public enum Resampler {
    /// Renders `image` into a `width`×`height` pixel frame on black.
    public static func render(_ image: CGImage, width: Int, height: Int, placement: Placement, crop: CropSpec = .centered) -> PixelImage {
        let w = Double(image.width), h = Double(image.height)
        guard w > 0, h > 0 else { return PixelImage(width: width, height: height) }
        let W = Double(width), H = Double(height)

        var sx: Double, sy: Double
        switch placement {
        case .fit:
            sx = min(W / w, H / h) * crop.zoom
            sy = sx
        case .fill:
            sx = max(W / w, H / h) * crop.zoom
            sy = sx
        case .stretch:
            sx = W / w * crop.zoom
            sy = H / h * crop.zoom
        }
        let dw = w * sx, dh = h * sy
        var ox = W / 2 - crop.centerX * dw
        var oy = H / 2 - crop.centerY * dh
        // Never pan past the edge of the picture when it is larger than the frame.
        if dw >= W { ox = min(0, max(W - dw, ox)) } else { ox = (W - dw) / 2 }
        if dh >= H { oy = min(0, max(H - dh, oy)) } else { oy = (H - dh) / 2 }

        // Big reductions alias badly in one step, so shrink in two.
        var source = image
        let scale = min(sx, sy)
        if scale < 0.25 {
            let mid = min(1, scale * 4)
            if let reduced = downscale(image, width: max(1, Int(w * mid)), height: max(1, Int(h * mid))) {
                source = reduced
            }
        }

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        buffer.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .high
            // CoreGraphics' origin is bottom left.
            let rect = CGRect(x: ox, y: H - oy - dh, width: dw, height: dh)
            ctx.draw(source, in: rect)
        }
        return ImageCodec.pixelImage(rgba: buffer, width: width, height: height)
    }

    /// Renders with transparency kept, for logos: returns colours and alpha.
    public static func renderWithAlpha(_ image: CGImage, width: Int, height: Int) -> (PixelImage, [UInt8]) {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        let w = Double(image.width), h = Double(image.height)
        let s = min(Double(width) / w, Double(height) / h)
        let dw = w * s, dh = h * s
        var source = image
        if s < 0.25, let reduced = downscale(image, width: max(1, Int(w * s * 4)), height: max(1, Int(h * s * 4))) {
            source = reduced
        }
        buffer.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(source, in: CGRect(x: (Double(width) - dw) / 2, y: (Double(height) - dh) / 2, width: dw, height: dh))
        }
        var img = PixelImage(width: width, height: height)
        var alpha = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let a = buffer[i * 4 + 3]
            alpha[i] = a
            if a > 0 {
                // Un-premultiply so edge pixels keep their real colour.
                let f = 255.0 / Double(a)
                img.pixels[i] = RGB(r: Int(Double(buffer[i * 4]) * f), g: Int(Double(buffer[i * 4 + 1]) * f), b: Int(Double(buffer[i * 4 + 2]) * f))
            }
        }
        return (img, alpha)
    }

    static func downscale(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
