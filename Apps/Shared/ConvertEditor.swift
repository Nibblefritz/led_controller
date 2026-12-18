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

/// Side-by-side previews of both conversion modes, with crop, zoom and
/// pixel-art strength controls. The user taps the version they want.
struct ConvertEditor: View {
    @ObservedObject var model: ConversionModel

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                ForEach(ConversionMode.allCases) { mode in
                    Button {
                        model.settings.mode = mode
                    } label: {
                        VStack(spacing: 6) {
                            LEDPreview(animation: mode == .pixelArt ? model.pixelArt : model.shrunk)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(model.settings.mode == mode ? Color.accentColor : .clear, lineWidth: 3)
                                )
                            Label(mode.title, systemImage: model.settings.mode == mode ? "checkmark.circle.fill" : "circle")
                                .font(.subheadline.weight(.medium))
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .overlay(alignment: .top) {
                if model.isWorking { ProgressView().controlSize(.small).padding(6) }
            }

            Text(model.summary).font(.caption).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                LabeledSlider(title: "Zoom", value: $model.settings.crop.zoom, range: 1...4)
                LabeledSlider(title: "Left ↔ right", value: $model.settings.crop.centerX, range: 0...1)
                LabeledSlider(title: "Up ↕ down", value: $model.settings.crop.centerY, range: 0...1)
                LabeledSlider(title: "Photo ↔ chunky pixels", value: $model.settings.pixelStrength, range: 0...1)
                    .opacity(model.settings.mode == .pixelArt ? 1 : 0.4)
                    .disabled(model.settings.mode != .pixelArt)
                LabeledSlider(title: "Contrast: soft ↔ separated colours", value: $model.settings.separation, range: 0...1)
                LabeledSlider(title: "Shadows: darker ↔ lifted", value: $model.settings.shadows, range: -1...1)
                LabeledSlider(title: "Highlights: toned down ↔ brighter", value: $model.settings.highlights, range: -1...1)
            }
        }
        .onChange(of: model.settings.crop) { _, _ in model.rebuild() }
        .onChange(of: model.settings.pixelStrength) { _, _ in model.rebuild() }
        .onChange(of: model.settings.separation) { _, _ in model.rebuild() }
        .onChange(of: model.settings.shadows) { _, _ in model.rebuild() }
        .onChange(of: model.settings.highlights) { _, _ in model.rebuild() }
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
