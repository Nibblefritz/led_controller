import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A decoded source image or animation at its original resolution.
public struct SourceMedia: @unchecked Sendable {
    public var frames: [CGImage]
    /// Milliseconds per frame.
    public var delays: [Int]

    public var isAnimated: Bool { frames.count > 1 }
    public var width: Int { frames.first?.width ?? 0 }
    public var height: Int { frames.first?.height ?? 0 }
    public var totalDuration: Int { delays.reduce(0, +) }

    public init(frames: [CGImage], delays: [Int]) {
        self.frames = frames
        self.delays = delays
    }
}

public enum ImageCodecError: Error, LocalizedError {
    case unreadable
    case encodeFailed

    public var errorDescription: String? {
        switch self {
        case .unreadable: return "That file couldn't be read as an image or GIF."
        case .encodeFailed: return "The image couldn't be encoded."
        }
    }
}

public enum ImageCodec {
    /// Decodes any image format ImageIO supports (JPEG, PNG, HEIC, GIF, WebP…),
    /// keeping every frame of an animated GIF or WebP.
    public static func decode(_ data: Data) throws -> SourceMedia {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { throw ImageCodecError.unreadable }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else { throw ImageCodecError.unreadable }
        var frames: [CGImage] = []
        var delays: [Int] = []
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        for i in 0..<count {
            guard let img = CGImageSourceCreateImageAtIndex(src, i, options) else { continue }
            frames.append(img)
            delays.append(frameDelay(src, index: i))
        }
        guard !frames.isEmpty else { throw ImageCodecError.unreadable }
        if frames.count == 1 {
            frames = [orientedImage(src, image: frames[0]) ?? frames[0]]
        }
        return SourceMedia(frames: frames, delays: delays)
    }

    private static func frameDelay(_ src: CGImageSource, index: Int) -> Int {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any] else { return 100 }
        let dicts: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
        ]
        for (dictKey, unclamped, clamped) in dicts {
            if let d = props[dictKey] as? [CFString: Any] {
                let seconds = (d[unclamped] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? (d[clamped] as? Double) ?? 0.1
                // Browsers treat very short delays as 100 ms; do the same.
                return seconds < 0.02 ? 100 : Int((seconds * 1000).rounded())
            }
        }
        return 100
    }

    /// Applies EXIF orientation so phone photos aren't sideways.
    private static func orientedImage(_ src: CGImageSource, image: CGImage) -> CGImage? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let raw = props[kCGImagePropertyOrientation] as? UInt32, raw != 1 else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(image.width, image.height),
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    // MARK: PixelImage <-> CGImage

    public static func cgImage(_ img: PixelImage) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: img.width * img.height * 4)
        for (i, p) in img.pixels.enumerated() {
            bytes[i * 4] = p.r
            bytes[i * 4 + 1] = p.g
            bytes[i * 4 + 2] = p.b
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    /// Reads an RGBA buffer, compositing any transparency onto black.
    static func pixelImage(rgba: [UInt8], width: Int, height: Int) -> PixelImage {
        var out = PixelImage(width: width, height: height)
        for i in 0..<(width * height) {
            // Premultiplied alpha, so straight copy composites onto black.
            out.pixels[i] = RGB(rgba[i * 4], rgba[i * 4 + 1], rgba[i * 4 + 2])
        }
        return out
    }

    // MARK: Encoding

    public static func encodePNG(_ img: PixelImage) throws -> Data {
        guard let cg = cgImage(img) else { throw ImageCodecError.encodeFailed }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw ImageCodecError.encodeFailed
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { throw ImageCodecError.encodeFailed }
        return out as Data
    }

    /// Encodes a looping GIF. ImageIO builds a palette per frame; frames we
    /// render already use few colours, so it stays lossless for them.
    public static func encodeGIF(_ anim: PixelAnimation) throws -> Data {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, anim.frames.count, nil) else {
            throw ImageCodecError.encodeFailed
        }
        let fileProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        CGImageDestinationSetProperties(dest, fileProps)
        for (frame, delay) in zip(anim.frames, anim.delays) {
            guard let cg = cgImage(frame) else { throw ImageCodecError.encodeFailed }
            let seconds = Double(max(20, delay)) / 1000
            let props = [kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: seconds,
                kCGImagePropertyGIFUnclampedDelayTime: seconds,
            ]] as CFDictionary
            CGImageDestinationAddImage(dest, cg, props)
        }
        guard CGImageDestinationFinalize(dest) else { throw ImageCodecError.encodeFailed }
        return out as Data
    }

    /// Reads a GIF we (or anyone) encoded back into panel frames, without
    /// resizing. Used for previews of saved items.
    public static func decodePanelGIF(_ data: Data) throws -> PixelAnimation {
        let media = try decode(data)
        let frames = media.frames.map { Resampler.render($0, width: $0.width, height: $0.height, placement: .stretch) }
        return PixelAnimation(frames: frames, delays: media.delays)
    }
}
