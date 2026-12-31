import PanelKit
import SwiftUI

@main
struct LEDPanelMacApp: App {
    @StateObject private var controller = PanelController()

    var body: some Scene {
        WindowGroup("LED Panel") {
            MacRootView()
                .environmentObject(controller)
                .frame(minWidth: 820, minHeight: 560)
                .onAppear { controller.start() }
        }

        MenuBarExtra {
            MenuBarPanel()
                .environmentObject(controller)
                .onAppear { controller.start() }
        } label: {
            Image(systemName: "square.grid.3x3.fill")
        }
        .menuBarExtraStyle(.window)
    }
}

enum MacSection: String, CaseIterable, Identifiable {
    case now = "Now showing"
    case pictures = "Pictures & GIFs"
    case aiGIF = "AI GIF maker"
    case sports = "Sports"
    case playlist = "Playlists"
    case weather = "Weather"
    case usage = "AI usage"
    case newYear = "New Year's"
    case schedule = "Schedule"
    case panel = "Panel"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .now: return "play.rectangle"
        case .pictures: return "photo.on.rectangle"
        case .aiGIF: return "sparkles"
        case .sports: return "sportscourt"
        case .playlist: return "list.bullet"
        case .weather: return "cloud.sun"
        case .usage: return "gauge.with.dots.needle.50percent"
        case .newYear: return "party.popper"
        case .schedule: return "moon.stars"
        case .panel: return "dot.radiowaves.left.and.right"
        }
    }
}

struct MacRootView: View {
    @State private var section: MacSection? = .now

    var body: some View {
        NavigationSplitView {
            List(MacSection.allCases, selection: $section) { s in
                Label(s.rawValue, systemImage: s.icon).tag(s)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            switch section ?? .now {
            case .now: NowShowingView()
            case .pictures: PicturesView()
            case .aiGIF: AIGIFMakerMacView()
            case .sports: SportsView()
            case .playlist: PlaylistsView()
            case .weather: WeatherSettingsView()
            case .usage: UsageView()
            case .newYear: NewYearView()
            case .schedule: ScheduleView()
            case .panel: PanelView()
            }
        }
    }
}

struct MenuBarPanel: View {
    @EnvironmentObject var controller: PanelController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LEDPreview(animation: controller.preview, startedAt: controller.previewStartedAt).frame(width: 220, height: 220)
            Text(controller.decision.reason).font(.headline)
            ConnectionBadge()
            PlaylistPicker()
            GamePicker()
            if controller.phoneHoldUntil != nil || !controller.skippedGameIDs.isEmpty || controller.pickedGameID != nil || controller.newYearPinned || controller.newYearTest != nil || controller.goalLampTestUntil != nil {
                Button("Resume schedule") {
                    controller.pick(nil)
                    controller.stopGoalLampTest()
                    controller.resumeSchedule()
                }
            }
            Divider()
            Button("Open LED Panel") { NSApp.activate(ignoringOtherApps: true) }
            Button("Quit") { NSApp.terminate(nil) }
        }
        .padding(14)
        .frame(width: 250)
    }
}

struct ConnectionBadge: View {
    @EnvironmentObject var controller: PanelController

    var body: some View { Inner(link: controller.link, released: controller.releasedToPhone) }

    struct Inner: View {
        @ObservedObject var link: PanelLink
        var released: Bool

        var body: some View {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        }

        var color: Color {
            if released { return .orange }
            switch link.state {
            case .connected: return .green
            case .connecting, .scanning: return .yellow
            default: return .red
            }
        }

        var text: String {
            if released { return "Phone is using the panel" }
            switch link.state {
            case .connected: return "Connected to \(link.connectedName ?? "panel")"
            case .connecting: return "Connecting…"
            case .scanning: return "Looking for the panel…"
            case .idle: return "Not connected"
            case .off: return "Bluetooth is off"
            }
        }
    }
}
