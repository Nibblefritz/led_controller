import CoreGraphics
import Foundation

/// The two ways a photo or GIF can be turned into panel pixels.
public enum ConversionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Cropped to fill, punchier colours, small palette: reads well across a room.
    case pixelArt
    /// The whole picture scaled down as-is, with black bars if needed.
    case shrinkToFit

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .pixelArt: return "Pixel art"
        case .shrinkToFit: return "Shrink to fit"
        }
    }
}

public struct ConversionSettings: Equatable, Codable, Sendable {
    public var mode: ConversionMode
    public var crop: CropSpec
    /// 0 = close to the photo, 1 = chunky pixel art. Pixel-art mode only.
    public var pixelStrength: Double
    /// 0 = colours as they are, 1 = strongest contrast and colour
    /// separation, so details stand out. Both modes.
    public var separation: Double
    /// -1 = darker shadows, 0 = unchanged, 1 = lifted shadows. Both modes.
    public var shadows: Double
    /// -1 = toned-down highlights, 0 = unchanged, 1 = brighter. Both modes.
    public var highlights: Double
    /// 0 = off. Above 0, a light or white background turns black (off on
    /// the panel); higher catches more off-white and soft edges. Both modes.
    public var darkBackground: Double
    /// -1 = grey, 0 = unchanged, 1 = much stronger colours. Both modes.
    public var saturation: Double

    public init(mode: ConversionMode = .pixelArt, crop: CropSpec = .centered, pixelStrength: Double = 0.5,
                separation: Double = 0, shadows: Double = 0, highlights: Double = 0, darkBackground: Double = 0, saturation: Double = 0) {
        self.mode = mode
        self.crop = crop
        self.pixelStrength = pixelStrength
        self.separation = separation
        self.shadows = shadows
        self.highlights = highlights
        self.darkBackground = darkBackground
        self.saturation = saturation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decode(ConversionMode.self, forKey: .mode)
        crop = try c.decode(CropSpec.self, forKey: .crop)
        pixelStrength = try c.decode(Double.self, forKey: .pixelStrength)
        separation = try c.decodeIfPresent(Double.self, forKey: .separation) ?? 0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        darkBackground = try c.decodeIfPresent(Double.self, forKey: .darkBackground) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
    }
}

public enum ImageConverter {
    public static func convert(_ media: SourceMedia, settings: ConversionSettings, width: Int = 32, height: Int = 32) -> PixelAnimation {
        let placement: Placement = settings.mode == .pixelArt ? .fill : .fit
        let frames = media.frames.map { Resampler.render($0, width: width, height: height, placement: placement, crop: settings.crop) }
        var anim = PixelAnimation(frames: frames, delays: media.delays)
        // First, so contrast and tone work only on the subject.
        anim = BackgroundDarkener.apply(anim, amount: settings.darkBackground)
        // Before punch-up and palette reduction, so the palette gets picked
        // from colours that are already pulled apart.
        anim = ColorSeparation.apply(anim, amount: settings.separation)
        // After contrast, whose stretch would otherwise undo a shadow lift.
        anim = ShadowsHighlights.apply(anim, shadows: settings.shadows, highlights: settings.highlights)
        anim = Saturation.apply(anim, amount: settings.saturation)

        if settings.mode == .pixelArt {
            let s = max(0, min(1, settings.pixelStrength))
            anim = anim.mapFrames { punchUp($0, strength: s) }
            let colors = Int((24 - 19 * s).rounded()) // 24 colours down to 5
            anim = Quantizer.reduce(anim, colors: colors)
        }
        return anim
    }

    /// Raises saturation and contrast; LEDs wash out muted photo colours.
    static func punchUp(_ img: PixelImage, strength s: Double) -> PixelImage {
        let sat = 1 + 0.7 * s
        let con = 1 + 0.45 * s
        var out = img
        for i in out.pixels.indices {
            let p = out.pixels[i]
            var r = Double(p.r), g = Double(p.g), b = Double(p.b)
            let l = 0.299 * r + 0.587 * g + 0.114 * b
            r = l + (r - l) * sat
            g = l + (g - l) * sat
            b = l + (b - l) * sat
            r = (r - 128) * con + 128
            g = (g - 128) * con + 128
            b = (b - 128) * con + 128
            out.pixels[i] = RGB(r: Int(r), g: Int(g), b: Int(b))
        }
        return out
    }
}

/// Fits an animation under the panel's upload size limit without
/// shortening it: fewer colours first, then fewer frames with longer delays.
public enum GIFBudget {
    public struct Result {
        public var data: Data
        public var animation: PixelAnimation
        public var fits: Bool
        /// Plain-language notes on what was changed, for the UI.
        public var changes: [String]

        public init(data: Data, animation: PixelAnimation, fits: Bool, changes: [String]) {
            self.data = data
            self.animation = animation
            self.fits = fits
            self.changes = changes
        }
    }

    public static func encode(_ anim: PixelAnimation, maxBytes: Int?) throws -> Result {
        let base = anim.mergingDuplicateFrames()
        if base.isStill {
            let data = try ImageCodec.encodePNG(base.frames[0])
            return Result(data: data, animation: base, fits: maxBytes.map { data.count <= $0 } ?? true, changes: [])
        }
        var data = try ImageCodec.encodeGIF(base)
        guard let limit = maxBytes, data.count > limit else {
            return Result(data: data, animation: base, fits: true, changes: [])
        }

        let attempts: [(colors: Int?, step: Int)] = [
            (64, 1), (32, 1), (16, 1), (32, 2), (16, 2), (16, 3), (12, 4), (8, 6), (8, 8),
        ]
        var last = base
        for a in attempts {
            var candidate = base.decimated(step: a.step)
            if let c = a.colors { candidate = Quantizer.reduce(candidate, colors: c).mergingDuplicateFrames() }
            data = try ImageCodec.encodeGIF(candidate)
            last = candidate
            if data.count <= limit {
                var notes: [String] = []
                if let c = a.colors { notes.append("Reduced to \(c) colours") }
                if a.step > 1 { notes.append("Kept 1 in \(a.step) frames (same total length)") }
                return Result(data: data, animation: candidate, fits: true, changes: notes)
            }
        }
        return Result(data: data, animation: last, fits: false, changes: ["Too big for the panel even after shrinking"])
    }
}
