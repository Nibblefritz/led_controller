import PanelKit
import SwiftUI

/// Holds an imported photo or GIF and its two converted versions.
@MainActor
final class ConversionModel: ObservableObject {
    let source: SourceMedia
    let name: String
    @Published var settings = ConversionSettings()
    @Published private(set) var pixelArt: PixelAnimation = .blank
    @Published private(set) var shrunk: PixelAnimation = .blank
    @Published private(set) var isWorking = false

    private var pending: Task<Void, Never>?

    init(source: SourceMedia, name: String) {
        self.source = source
        self.name = name
        rebuild()
    }

    var chosen: PixelAnimation { settings.mode == .pixelArt ? pixelArt : shrunk }

    var summary: String {
        if source.isAnimated {
            let seconds = Double(source.totalDuration) / 1000
            return "\(source.frames.count) frames, \(String(format: "%.1f", seconds)) s"
        }
        return "\(source.width)×\(source.height) photo"
    }

    /// Re-runs both conversions off the main thread, debounced.
    func rebuild() {
        pending?.cancel()
        let src = source
        var art = settings
        art.mode = .pixelArt
        var fit = settings
        fit.mode = .shrinkToFit
        isWorking = true
        pending = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            if Task.isCancelled { return }
            let (a, b) = await Task.detached(priority: .userInitiated) {
                (ImageConverter.convert(src, settings: art), ImageConverter.convert(src, settings: fit))
            }.value
            if Task.isCancelled { return }
            pixelArt = a
            shrunk = b
            isWorking = false
        }
    }

    /// The chosen version, encoded to fit the panel's limit.
    func encoded(limit: Int?) throws -> GIFBudget.Result {
        try GIFBudget.encode(chosen, maxBytes: limit)
    }
}

/// A big preview of the chosen version, small previews to pick a mode (and
/// the original for comparison), and the crop, zoom and tone sliders.
/// Wide spaces (the Mac editor window) put the sliders in a column beside
/// the preview; narrow ones (iPhone) stack them underneath.
struct ConvertEditor: View {
    @ObservedObject var model: ConversionModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                bigPreview
                    .frame(minWidth: 520, maxWidth: 640)
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 16) {
                    pickers
                    sliders
                }
                .frame(width: 320)
            }
            .frame(minWidth: 880)

            VStack(spacing: 16) {
                bigPreview
                pickers
                sliders
            }
        }
        .onChange(of: model.settings.crop) { _, _ in model.rebuild() }
        .onChange(of: model.settings.pixelStrength) { _, _ in model.rebuild() }
        .onChange(of: model.settings.separation) { _, _ in model.rebuild() }
        .onChange(of: model.settings.shadows) { _, _ in model.rebuild() }
        .onChange(of: model.settings.highlights) { _, _ in model.rebuild() }
        .onChange(of: model.settings.darkBackground) { _, _ in model.rebuild() }
        .onChange(of: model.settings.saturation) { _, _ in model.rebuild() }
    }

    private var bigPreview: some View {
        VStack(spacing: 6) {
            LEDPreview(animation: model.chosen)
                .overlay(alignment: .topTrailing) {
                    if model.isWorking { ProgressView().controlSize(.small).padding(10) }
                }
            Text("\(model.settings.mode.title) · \(model.summary)")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var pickers: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 4) {
                SourcePreview(source: model.source)
                Text("Original").font(.caption)
            }
            ForEach(ConversionMode.allCases) { mode in
                Button {
                    model.settings.mode = mode
                } label: {
                    VStack(spacing: 4) {
                        LEDPreview(animation: mode == .pixelArt ? model.pixelArt : model.shrunk)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(model.settings.mode == mode ? Color.accentColor : .clear, lineWidth: 3)
                            )
                        Label(mode.title, systemImage: model.settings.mode == mode ? "checkmark.circle.fill" : "circle")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var sliders: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledSlider(title: "Light background → black: off ↔ more", value: $model.settings.darkBackground, range: 0...1)
            LabeledSlider(title: "Zoom", value: $model.settings.crop.zoom, range: 1...4)
            LabeledSlider(title: "Left ↔ right", value: $model.settings.crop.centerX, range: 0...1)
            LabeledSlider(title: "Up ↕ down", value: $model.settings.crop.centerY, range: 0...1)
            LabeledSlider(title: "Photo ↔ chunky pixels", value: $model.settings.pixelStrength, range: 0...1)
                .opacity(model.settings.mode == .pixelArt ? 1 : 0.4)
                .disabled(model.settings.mode != .pixelArt)
            LabeledSlider(title: "Contrast: soft ↔ separated colours", value: $model.settings.separation, range: 0...1)
            LabeledSlider(title: "Shadows: darker ↔ lifted", value: $model.settings.shadows, range: -1...1)
            LabeledSlider(title: "Highlights: toned down ↔ brighter", value: $model.settings.highlights, range: -1...1)
            LabeledSlider(title: "Saturation: grey ↔ vivid colours", value: $model.settings.saturation, range: -1...1)
        }
    }
}

/// The imported photo or GIF as it is, animated, for comparison.
struct SourcePreview: View {
    let source: SourceMedia

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.03, paused: !source.isAnimated)) { context in
            if let frame = frame(at: Int(context.date.timeIntervalSinceReferenceDate * 1000)) {
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Original picture")
    }

    private func frame(at ms: Int) -> CGImage? {
        guard !source.frames.isEmpty else { return nil }
        let total = source.totalDuration
        guard source.isAnimated, total > 0 else { return source.frames[0] }
        var t = ms % total
        for (i, d) in source.delays.enumerated() {
            if t < d { return source.frames[min(i, source.frames.count - 1)] }
            t -= d
        }
        return source.frames.last
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Slider(value: $value, in: range)
        }
    }
}
