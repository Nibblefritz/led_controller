import CoreGraphics
import Foundation

/// Makes panel animations from a text description with Google's Gemini
/// image models ("Nano Banana"). Gemini draws every frame of the animation
/// as one sprite sheet in a single image, which keeps the frames
/// consistent; the app slices the sheet and converts it like any GIF.
public struct GeminiGIFMaker: Sendable {
    public enum Model: String, CaseIterable, Codable, Identifiable, Sendable {
        case flash = "gemini-3.1-flash-image"
        case lite = "gemini-3.1-flash-lite-image"
        case pro = "gemini-3-pro-image"

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .flash: return "Nano Banana 2 (balanced)"
            case .lite: return "Nano Banana 2 Lite (cheapest)"
            case .pro: return "Nano Banana Pro (best, priciest)"
            }
        }
    }

    public enum Layout: Int, CaseIterable, Codable, Identifiable, Sendable {
        case still = 1, four = 2, nine = 3, sixteen = 4

        public var id: Int { rawValue }
        /// Cells per side of the sprite sheet.
        public var side: Int { rawValue }
        public var frames: Int { rawValue * rawValue }
        public var title: String { self == .still ? "Still picture" : "\(frames) frames" }
    }

    public enum MakerError: Error, LocalizedError {
        case noKey
        case http(Int, String)
        case noImage(String?)

        public var errorDescription: String? {
            switch self {
            case .noKey: return "Add your Gemini API key first."
            case .http(let code, let body): return "Gemini returned an error (\(code)): \(body.prefix(200))"
            case .noImage(let text): return "Gemini didn't return a picture." + (text.map { " It said: \($0.prefix(200))" } ?? "")
            }
        }
    }

    public var apiKey: String
    public var model: Model
    public var session: URLSession

    public init(apiKey: String, model: Model = .flash, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.model = model
        self.session = session
    }

    /// The instruction sent to Gemini around the user's description.
    public static func prompt(for description: String, layout: Layout) -> String {
        let style = """
        Bold, simple pixel-art style meant to be shown on a tiny 32 by 32 LED matrix: \
        big clear shapes, thick outlines, few bright saturated colours, pure black background, \
        no text, no fine detail, subject centred and filling most of the frame.
        """
        if layout == .still {
            return "\(description). \(style) Square image."
        }
        let n = layout.frames
        return """
        A sprite sheet for a looping animation of: \(description).
        Exactly \(n) frames arranged in a \(layout.side) by \(layout.side) grid of equal square cells, \
        read left to right, top to bottom. Each cell shows the same subject at the same size and position, \
        advancing the motion a little each frame so that the last frame flows smoothly back into the first. \
        No borders, gaps, grid lines, numbers or labels between cells. \(style)
        """
    }

    /// Asks Gemini for the sprite sheet (or still) and returns it as frames.
    public func make(_ description: String, layout: Layout, frameDelay: Int) async throws -> SourceMedia {
        guard !apiKey.isEmpty else { throw MakerError.noKey }
        let sheet = try await generateImage(Self.prompt(for: description, layout: layout))
        guard let img = try ImageCodec.decode(sheet).frames.first else { throw MakerError.noImage(nil) }
        let frames = Self.slice(img, side: layout.side)
        return SourceMedia(frames: frames, delays: Array(repeating: frameDelay, count: frames.count))
    }

    /// Cuts an N×N sprite sheet into frames, trimming a sliver off each cell
    /// in case the model drew faint separators.
    public static func slice(_ sheet: CGImage, side: Int) -> [CGImage] {
        guard side > 1 else { return [sheet] }
        let cw = Double(sheet.width) / Double(side)
        let ch = Double(sheet.height) / Double(side)
        let inset = min(cw, ch) * 0.02
        var out: [CGImage] = []
        for row in 0..<side {
            for col in 0..<side {
                let rect = CGRect(x: Double(col) * cw + inset, y: Double(row) * ch + inset, width: cw - inset * 2, height: ch - inset * 2).integral
                if let cell = sheet.cropping(to: rect) { out.append(cell) }
            }
        }
        return out
    }

    func generateImage(_ prompt: String) async throws -> Data {
        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model.rawValue):generateContent")!
        var body: [String: Any] = [
            "contents": [["parts": [["text": prompt]]]],
            "generationConfig": [
                "responseModalities": ["IMAGE"],
                "imageConfig": ["aspectRatio": "1:1"],
            ],
        ]
        do {
            return try await post(url, body)
        } catch MakerError.http(400, _) {
            // Older or newer API shapes may reject imageConfig; ask plainly.
            body["generationConfig"] = ["responseModalities": ["TEXT", "IMAGE"]]
            return try await post(url, body)
        }
    }

    private func post(_ url: URL, _ body: [String: Any]) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw MakerError.http(code, String(data: data, encoding: .utf8) ?? "") }
        return try Self.extractImage(data)
    }

    /// Finds the last non-"thought" inline image in a generateContent reply.
    public static func extractImage(_ data: Data) throws -> Data {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MakerError.noImage(nil) }
        let candidates = root["candidates"] as? [[String: Any]] ?? []
        var image: Data?
        var text: String?
        for c in candidates {
            let parts = ((c["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            for p in parts {
                if (p["thought"] as? Bool) == true { continue }
                if let inline = (p["inlineData"] as? [String: Any]) ?? (p["inline_data"] as? [String: Any]),
                   let b64 = inline["data"] as? String, let d = Data(base64Encoded: b64) {
                    image = d
                }
                if let t = p["text"] as? String { text = t }
            }
        }
        guard let image else { throw MakerError.noImage(text) }
        return image
    }
}
