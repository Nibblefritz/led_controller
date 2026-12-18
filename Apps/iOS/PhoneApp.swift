import PanelKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@main
struct LEDPanelPhoneApp: App {
    @StateObject private var sender = PhoneSender()

    var body: some Scene {
        WindowGroup {
            TabView {
                CreateTab().tabItem { Label("Create", systemImage: "wand.and.stars") }
                AIGIFTab().tabItem { Label("AI GIF", systemImage: "sparkles") }
                SavedTab().tabItem { Label("Saved", systemImage: "square.grid.2x2") }
                GamesTab().tabItem { Label("Games", systemImage: "sportscourt") }
                PanelTab().tabItem { Label("Panel", systemImage: "dot.radiowaves.left.and.right") }
            }
            .environmentObject(sender)
            .onAppear { sender.start() }
        }
    }
}

// MARK: Create

struct CreateTab: View {
    @EnvironmentObject var sender: PhoneSender
    @State private var pick: PhotosPickerItem?
    @State private var importingFile = false
    @State private var model: ConversionModel?
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    HStack {
                        PhotosPicker(selection: $pick, matching: .any(of: [.images, .livePhotos])) {
                            Label("Photos", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.borderedProminent)
                        Button {
                            importingFile = true
                        } label: {
                            Label("Files", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                    }
                    if let error { Text(error).foregroundStyle(.orange).font(.callout) }

                    if let model {
                        ConvertEditor(model: model)
                        SendBar(model: model, saved: $saved)
                    } else {
                        Text("Pick a photo or GIF. You'll see it as pixel art and as a straight shrink, side by side, and choose.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    }
                }
                .padding()
            }
            .navigationTitle("Create")
            .onChange(of: pick) { _, item in
                guard let item else { return }
                Task { await load(item) }
            }
            .fileImporter(isPresented: $importingFile, allowedContentTypes: [.image, .gif]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    open(try Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func load(_ item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { throw ImageCodecError.unreadable }
            open(data, name: "Photo")
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func open(_ data: Data, name: String) {
        do {
            model = ConversionModel(source: try ImageCodec.decode(data), name: name)
            error = nil
            saved = false
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct SendBar: View {
    @EnvironmentObject var sender: PhoneSender
    @ObservedObject var model: ConversionModel
    @Binding var saved: Bool

    var body: some View {
        VStack(spacing: 10) {
            Button {
                Task { await sender.send(model.chosen) }
            } label: {
                Label("Send to panel", systemImage: "paperplane.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(sender.isSending || model.isWorking)

            HStack {
                Button(saved ? "Saved" : "Save on phone") {
                    if let enc = try? model.encoded(limit: sender.gifLimit) {
                        _ = try? sender.library.add(name: model.name, data: enc.data, isAnimated: !enc.animation.isStill)
                        saved = true
                    }
                }
                .disabled(saved)
                if sender.remote.isMacAvailable {
                    Button("Save to Mac") {
                        Task { await sender.saveToMac(name: model.name, anim: model.chosen) }
                    }
                }
            }
            .buttonStyle(.bordered)

            SendStatus()
        }
    }
}

struct SendStatus: View {
    @EnvironmentObject var sender: PhoneSender

    var body: some View {
        VStack(spacing: 6) {
            if let step = sender.step {
                HStack { ProgressView(); Text(step) }.font(.callout)
                if let p = sender.link.uploadProgress { ProgressView(value: p) }
            } else if let r = sender.lastResult {
                Text(r).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Saved

struct SavedTab: View {
    @EnvironmentObject var sender: PhoneSender

    var body: some View {
        NavigationStack {
            SavedGrid(library: sender.library)
                .navigationTitle("Saved")
        }
    }
}

struct SavedGrid: View {
    @EnvironmentObject var sender: PhoneSender
    @ObservedObject var library: MediaLibrary

    var body: some View {
        ScrollView {
            if library.items.isEmpty {
                Text("Things you save from Create show up here.").foregroundStyle(.secondary).padding(.top, 60)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                ForEach(library.items) { item in
                    SavedCell(item: item, data: library.data(for: item.id))
                }
            }
            .padding()
            SendStatus().padding()
        }
    }
}

struct SavedCell: View {
    @EnvironmentObject var sender: PhoneSender
    let item: MediaItem
    let data: Data?
    @State private var anim: PixelAnimation = .blank

    var body: some View {
        Menu {
            Button("Send to panel") { Task { await sender.send(anim) } }
            if sender.remote.isMacAvailable {
                Button("Save to Mac") { Task { await sender.saveToMac(name: item.name, anim: anim) } }
            }
            Button("Delete", role: .destructive) { sender.library.remove(item.id) }
        } label: {
            VStack(spacing: 4) {
                LEDPreview(animation: anim, dotGap: 0.1)
                Text(item.name).font(.caption).lineLimit(1).foregroundStyle(.primary)
            }
        }
        .task(id: item.id) {
            if let data, let a = try? ImageCodec.decodePanelGIF(data) { anim = a }
        }
    }
}

// MARK: Games

struct GamesTab: View {
    @EnvironmentObject var sender: PhoneSender
    @State private var league: League = .nhl
    @State private var games: [Game] = []
    @State private var loading = false
    @State private var note: String?
    private let espn = ESPNClient()
    private let logos = LogoStore()

    var body: some View {
        NavigationStack {
            List {
                Picker("League", selection: $league) {
                    ForEach(League.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
                if sender.remote.lastStatus?.pickedGameID != nil {
                    Button("Stop showing the picked game") {
                        Task { _ = await sender.pickGame(nil); await sender.remote.refreshStatus() }
                    }
                }
                ForEach(games) { g in
                    Button {
                        Task { await show(g) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text("\(g.away.team.abbreviation) \(g.away.score.map(String.init) ?? "")  @  \(g.home.team.abbreviation) \(g.home.score.map(String.init) ?? "")")
                                    .font(.system(.body, design: .monospaced))
                                Text(g.statusLine()).font(.caption).foregroundStyle(g.state == .live ? .red : .secondary)
                            }
                            Spacer()
                            if sender.remote.lastStatus?.pickedGameID == g.id {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            .overlay { if loading && games.isEmpty { ProgressView() } }
            .refreshable { await load() }
            .navigationTitle("Games")
            .task(id: league) { await load() }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            games = try await espn.scoreboard(league)
            note = games.isEmpty ? "No \(league.title) games right now." : nil
        } catch {
            note = "Couldn't load games: \(error.localizedDescription)"
        }
    }

    /// With the Mac around, the Mac keeps the score updated. Without it, the
    /// phone sends the current score once.
    private func show(_ g: Game) async {
        if await sender.pickGame(g) {
            note = "The Mac is showing \(g.name) and will keep the score updated."
            await sender.remote.refreshStatus()
            return
        }
        let away = await logos.logo(for: g.away.team)
        let home = await logos.logo(for: g.home.team)
        await sender.send(ScoreboardRenderer.single(g, awayLogo: away, homeLogo: home))
        note = "Sent the current score. Without the Mac it won't update on its own."
    }
}

// MARK: Panel

struct PanelTab: View {
    @EnvironmentObject var sender: PhoneSender

    var body: some View {
        NavigationStack {
            PanelTabInner(link: sender.link, remote: sender.remote)
                .navigationTitle("Panel")
        }
    }
}

struct PanelTabInner: View {
    @EnvironmentObject var sender: PhoneSender
    @ObservedObject var link: PanelLink
    @ObservedObject var remote: RemoteClient

    var body: some View {
        Form {
            Section("Mac") {
                if let name = remote.macName {
                    Label(name, systemImage: "desktopcomputer")
                    if let s = remote.lastStatus {
                        Text(s.reason)
                        if let until = s.holdUntil {
                            Text("Holding your picture until \(until.formatted(date: .omitted, time: .shortened))").font(.caption)
                        }
                        if !s.panelConnected { Text("The Mac isn't connected to the panel right now.").font(.caption).foregroundStyle(.orange) }
                    }
                    Button("Resume schedule") { Task { await sender.resumeSchedule(); await remote.refreshStatus() } }
                } else {
                    Text("No Mac found on this Wi-Fi. The phone will connect to the panel directly.")
                        .foregroundStyle(.secondary)
                }
            }
            if remote.macName != nil, let s = remote.lastStatus, let lists = s.playlists, !lists.isEmpty {
                Section {
                    ForEach(lists) { p in
                        Button {
                            Task { await sender.playPlaylist(p.id) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(p.name).foregroundStyle(.primary)
                                    Text(p.itemCount == 1 ? "1 item" : "\(p.itemCount) items")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if p.id == s.activePlaylistID {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Playlists")
                } footer: {
                    Text("Tap one to switch what the Mac cycles through. Make and edit playlists on the Mac.")
                }
            }
            Section("Panel") {
                Text(stateText)
                if link.state != .connected {
                    Button(link.state == .scanning ? "Stop looking" : "Look for panels") {
                        link.state == .scanning ? link.stopScan() : link.startScan()
                    }
                    ForEach(link.discovered) { p in
                        Button("Use \(p.name)") {
                            Task {
                                try? await link.connect(id: p.id)
                                await link.disconnect() // remember it, then free it for the Mac
                            }
                        }
                    }
                }
                Text("The phone only connects while sending, then hands the panel back to the Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SendStatus()
        }
        .refreshable { await remote.refreshStatus() }
        .task { await remote.refreshStatus() }
    }

    var stateText: String {
        switch link.state {
        case .connected: return "Connected to \(link.connectedName ?? "panel")"
        case .connecting: return "Connecting…"
        case .scanning: return "Looking for panels…"
        case .idle: return link.rememberedPanelID == nil ? "No panel chosen yet (the first one found is used)" : "Ready"
        case .off: return "Bluetooth is off or not allowed"
        }
    }
}

// MARK: AI GIF

struct AIGIFTab: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                GIFMakerView { model in
                    AIGIFActions(model: model)
                }
                .padding()
            }
            .navigationTitle("AI GIF")
        }
    }
}

struct AIGIFActions: View {
    @ObservedObject var model: ConversionModel
    @State private var saved = false

    var body: some View {
        SendBar(model: model, saved: $saved)
            .onChange(of: model.name) { _, _ in saved = false }
    }
}
