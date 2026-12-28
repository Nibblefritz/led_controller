import PanelKit
import SwiftUI

/// Draws panel frames as round LEDs on black, animating if needed.
struct LEDPreview: View {
    var animation: PixelAnimation
    var dotGap: CGFloat = 0.18
    /// When the animation began, for ones tied to the clock. Otherwise loops
    /// run freely.
    var startedAt: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.03, paused: animation.isStill)) { context in
            let ms = Int(max(0, startedAt.map { context.date.timeIntervalSince($0) } ?? context.date.timeIntervalSinceReferenceDate) * 1000)
            Canvas { ctx, size in
                let img = animation.frame(at: ms)
                let cell = min(size.width / CGFloat(img.width), size.height / CGFloat(img.height))
                let ox = (size.width - cell * CGFloat(img.width)) / 2
                let oy = (size.height - cell * CGFloat(img.height)) / 2
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                let inset = cell * dotGap / 2
                for y in 0..<img.height {
                    for x in 0..<img.width {
                        let p = img[x, y]
                        let rect = CGRect(x: ox + CGFloat(x) * cell + inset, y: oy + CGFloat(y) * cell + inset, width: cell - inset * 2, height: cell - inset * 2)
                        let lit = p.maxChannel > 6
                        let color = lit
                            ? Color(red: Double(p.r) / 255, green: Double(p.g) / 255, blue: Double(p.b) / 255)
                            : Color(white: 0.09)
                        ctx.fill(Path(ellipseIn: rect), with: .color(color))
                    }
                }
            }
        }
        .aspectRatio(CGFloat(animation.width) / CGFloat(max(1, animation.height)), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("LED panel preview")
    }
}

extension PixelAnimation {
    static let blank = PixelAnimation(still: PixelImage())
}
