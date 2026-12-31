import CoreLocation
import PanelKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: Now showing

struct NowShowingView: View {
    @EnvironmentObject var controller: PanelController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 24) {
                    LEDPreview(animation: controller.preview, startedAt: controller.previewStartedAt).frame(width: 320, height: 320)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(controller.decision.reason).font(.title2.weight(.semibold))
                        ConnectionBadge()
                        HStack {
                            PlaylistPicker()
                            GamePicker()
                        }
                        if !controller.skippedGameIDs.isEmpty {
                            Text("Your team's game is set aside for what you chose. Resume schedule to bring it back.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let note = controller.lastUploadNote {
                            Text(note).font(.caption).foregroundStyle(.secondary)
                        }
                        if let until = controller.phoneHoldUntil {
                            Text("Holding the phone's picture until \(until.formatted(date: .omitted, time: .shortened))")
                                .font(.callout)
                        }
                        if let err = controller.lastError {
                            Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                        }
                        HStack {
                            Button("Refresh now") { controller.refreshNow() }
                            if controller.phoneHoldUntil != nil || !controller.skippedGameIDs.isEmpty {
                                Button("Resume schedule") { controller.resumeSchedule() }
                            }
                            if controller.pickedGameID != nil {
                                Button("Stop showing picked game") { controller.pick(nil) }
                            }
                            if controller.newYearPinned {
                                Button("Stop showing countdown") { controller.pinNewYear(false) }
                            }
                            if controller.newYearTest != nil {
                                Button("Stop test") { controller.stopNewYearTest() }
                            }
                            if controller.goalLampTestUntil != nil {
                                Button("Stop goal lamp test") { controller.stopGoalLampTest() }
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Now showing")
        .task {
            for league in League.allCases where controller.games[league] == nil { await controller.fetchGames(league) }
        }
    }
}

// MARK: Pictures

struct PicturesView: View {
    @EnvironmentObject var controller: PanelController
    @State private var importing = false
    @State private var editing: ConversionModel?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Button {
                        importing = true
                    } label: {
                        Label("Import photo or GIF…", systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.large)
                    if let error { Text(error).foregroundStyle(.orange) }
                }
                Text("Saved").font(.headline)
                Text("Switch on the ones you want in the playing playlist (\(controller.settings.activePlaylist?.name ?? "none")). Use Playlists to add them to others.")
                    .font(.caption).foregroundStyle(.secondary)
                LibraryGrid(library: controller.library, inRotation: { item in
                    Binding(get: { controller.isInRotation(item.id) }, set: { controller.setInRotation(item, $0) })
                }) { item, action in
                    switch action {
                    case .show:
                        if let data = controller.library.data(for: item.id), let anim = try? ImageCodec.decodePanelGIF(data) {
                            controller.sendNow(anim)
                        }
                    case .delete:
                        controller.settings.removeMediaEverywhere(item.id)
                        controller.library.remove(item.id)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Pictures & GIFs")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .gif]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let media = try ImageCodec.decode(try Data(contentsOf: url))
                editing = ConversionModel(source: media, name: url.deletingPathExtension().lastPathComponent)
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
        .sheet(item: $editing) { model in
            MacEditorSheet(model: model)
        }
    }
}

extension ConversionModel: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}

struct MacEditorSheet: View {
    @EnvironmentObject var controller: PanelController
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: ConversionModel
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.name).font(.title3.weight(.semibold))
            ConvertEditor(model: model)
            Text("Saved pictures stay out of your playlists until you switch them on or add them.")
                .font(.caption).foregroundStyle(.secondary)
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Show now") {
                    controller.sendNow(model.chosen)
                }
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(minWidth: 1080, idealWidth: 1240, minHeight: 740, idealHeight: 860)
    }

    private func save() {
        do {
            let encoded = try model.encoded(limit: controller.settings.gifByteLimit)
            if !encoded.fits {
                message = "This is too big for the panel even after shrinking. Try a shorter GIF."
                return
            }
            try controller.library.add(name: model.name, data: encoded.data, isAnimated: !encoded.animation.isStill)
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}

enum LibraryAction { case show, delete }

struct LibraryGrid: View {
    @ObservedObject var library: MediaLibrary
    var inRotation: (MediaItem) -> Binding<Bool>
    var onAction: (MediaItem, LibraryAction) -> Void

    var body: some View {
        if library.items.isEmpty {
            Text("Nothing saved yet.").foregroundStyle(.secondary)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 14)], spacing: 14) {
                ForEach(library.items) { item in
                    VStack(spacing: 4) {
                        SavedPreview(data: library.data(for: item.id))
                            .frame(width: 120, height: 120)
                        Text(item.name).font(.caption).lineLimit(1)
                        Toggle("In rotation", isOn: inRotation(item))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.caption2)
                    }
                    .contextMenu {
                        Button("Show now") { onAction(item, .show) }
                        Button("Delete", role: .destructive) { onAction(item, .delete) }
                    }
                    .onTapGesture(count: 2) { onAction(item, .show) }
                }
            }
        }
    }
}

struct SavedPreview: View {
    let data: Data?
    @State private var anim: PixelAnimation = .blank

    var body: some View {
        LEDPreview(animation: anim, dotGap: 0.1)
            .task(id: data) {
                if let data, let a = try? ImageCodec.decodePanelGIF(data) { anim = a }
            }
    }
}

// MARK: Sports

struct SportsView: View {
    @EnvironmentObject var controller: PanelController
    @State private var league: League = .nhl
    @State private var addingTeam: Team.ID?

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Teams you follow").font(.headline)
                Text("When one of these plays, the panel switches to the game on its own.")
                    .font(.caption).foregroundStyle(.secondary)
                List {
                    ForEach(controller.settings.followedTeams) { team in
                        HStack {
                            Text(team.abbreviation).font(.system(.body, design: .monospaced)).foregroundStyle(Color(team.displayColor))
                            Text(team.name)
                            Spacer()
                            Text(team.league.title).font(.caption).foregroundStyle(.secondary)
                            Button {
                                controller.settings.followedTeams.removeAll { $0.id == team.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Stop following")
                        }
                    }
                }
                .frame(minHeight: 140)
                HStack {
                    Picker("Add", selection: $addingTeam) {
                        Text("Add a \(league.title) team…").tag(Team.ID?.none)
                        ForEach(controller.teams[league] ?? []) { t in
                            Text(t.name).tag(Team.ID?.some(t.id))
                        }
                    }
                    .onChange(of: addingTeam) { _, id in
                        guard let id, let t = controller.teams[league]?.first(where: { $0.id == id }) else { return }
                        if !controller.settings.followedTeams.contains(t) { controller.settings.followedTeams.append(t) }
                        addingTeam = nil
                    }
                }
            }
            .padding()
            .frame(minWidth: 280)

            VStack(alignment: .leading, spacing: 12) {
                Picker("League", selection: $league) {
                    ForEach(League.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                List(controller.games[league] ?? []) { g in
                    GameRow(game: g, picked: controller.pickedGameID == g.id) {
                        controller.pick(controller.pickedGameID == g.id ? nil : g)
                    }
                }
                .overlay {
                    if (controller.games[league] ?? []).isEmpty {
                        Text("No games loaded for \(league.title) yet.").foregroundStyle(.secondary)
                    }
                }
                Text("Picking a game overrides everything until it ends, you pick none, or you choose a playlist or picture.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .frame(minWidth: 360)
            .task(id: league) { await controller.fetchGames(league) }
        }
        .navigationTitle("Sports")
        .task { await controller.loadTeamsIfNeeded() }
    }
}

struct GameRow: View {
    let game: Game
    let picked: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(game.away.team.abbreviation) \(game.away.score.map(String.init) ?? "")  @  \(game.home.team.abbreviation) \(game.home.score.map(String.init) ?? "")")
                    .font(.system(.body, design: .monospaced))
                Text(game.statusLine()).font(.caption).foregroundStyle(game.state == .live ? .red : .secondary)
            }
            Spacer()
            Button(picked ? "Showing" : "Show on panel", action: action)
                .buttonStyle(.bordered)
                .tint(picked ? .green : nil)
        }
    }
}

extension Color {
    init(_ rgb: RGB) {
        self.init(red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255)
    }
}

// MARK: Playlists

struct PlaylistsView: View {
    @EnvironmentObject var controller: PanelController
    @State private var selection: UUID?
    @State private var renaming: UUID?
    @State private var newName = ""
    @State private var confirmDelete: Playlist?

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 8) {
                List(selection: $selection) {
                    ForEach(controller.settings.playlists) { p in
                        PlaylistRow(playlist: p, isPlaying: controller.settings.activePlaylist?.id == p.id) {
                            controller.play(playlist: p.id)
                        }
                        .tag(p.id)
                        .contextMenu {
                            Button("Play now") { controller.play(playlist: p.id) }
                            Button("Rename…") { startRename(p) }
                            Button("Duplicate") { duplicate(p) }
                            Divider()
                            Button("Delete…", role: .destructive) { confirmDelete = p }
                                .disabled(controller.settings.playlists.count < 2)
                        }
                    }
                    .onMove { controller.settings.playlists.move(fromOffsets: $0, toOffset: $1) }
                }
                HStack(spacing: 6) {
                    Button {
                        let p = controller.settings.addPlaylist(name: "New playlist")
                        selection = p.id
                        startRename(p)
                    } label: { Image(systemName: "plus") }
                    .help("New empty playlist")
                    Button {
                        if let p = selected { duplicate(p) }
                    } label: { Image(systemName: "plus.square.on.square") }
                    .help("Duplicate")
                    .disabled(selected == nil)
                    Button {
                        confirmDelete = selected
                    } label: { Image(systemName: "minus") }
                    .help("Delete")
                    .disabled(selected == nil || controller.settings.playlists.count < 2)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .frame(minWidth: 200, idealWidth: 220, maxWidth: 300)

            Group {
                if let p = selected {
                    PlaylistEditor(playlist: binding(for: p.id),
                                   isPlaying: controller.settings.activePlaylist?.id == p.id,
                                   rename: { startRename(p) })
                } else {
                    Text("Pick a playlist on the left.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 420)
        }
        .navigationTitle("Playlists")
        .onAppear { if selection == nil { selection = controller.settings.activePlaylist?.id } }
        .alert("Rename playlist", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") { finishRename() }
        }
        .confirmationDialog("Delete \"\(confirmDelete?.name ?? "")\"?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let p = confirmDelete {
                    controller.settings.removePlaylist(p.id)
                    if selection == p.id { selection = controller.settings.activePlaylist?.id }
                }
                confirmDelete = nil
            }
        } message: {
            Text("Saved pictures stay in Pictures & GIFs.")
        }
    }

    var selectedIndex: Int? {
        guard let selection else { return nil }
        return controller.settings.playlists.firstIndex { $0.id == selection }
    }

    var selected: Playlist? { selectedIndex.map { controller.settings.playlists[$0] } }

    /// Looks the playlist up by id on every read and write, so deleting or
    /// reordering playlists can't leave the editor pointing at the wrong one.
    func binding(for id: UUID) -> Binding<Playlist> {
        Binding(
            get: { controller.settings.playlists.first { $0.id == id } ?? Playlist(id: id, name: "") },
            set: { new in
                if let i = controller.settings.playlists.firstIndex(where: { $0.id == id }) {
                    controller.settings.playlists[i] = new
                }
            }
        )
    }

    func startRename(_ p: Playlist) {
        newName = p.name
        renaming = p.id
    }

    func finishRename() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        if let id = renaming, !name.isEmpty, let i = controller.settings.playlists.firstIndex(where: { $0.id == id }) {
            controller.settings.playlists[i].name = name
        }
        renaming = nil
    }

    func duplicate(_ p: Playlist) {
        let copy = controller.settings.addPlaylist(name: "\(p.name) copy", copying: p)
        selection = copy.id
    }
}

struct PlaylistRow: View {
    let playlist: Playlist
    let isPlaying: Bool
    let play: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).fontWeight(isPlaying ? .semibold : .regular)
                Text(playlist.items.count == 1 ? "1 item" : "\(playlist.items.count) items")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if isPlaying {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.accentColor).help("Playing")
            } else {
                Button(action: play) { Image(systemName: "play.fill") }
                    .buttonStyle(.borderless)
                    .help("Play this playlist now")
            }
        }
        .padding(.vertical, 2)
    }
}

struct PlaylistEditor: View {
    @EnvironmentObject var controller: PanelController
    @Binding var playlist: Playlist
    let isPlaying: Bool
    let rename: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(playlist.name).font(.title2.weight(.semibold))
                Button("Rename…", action: rename).buttonStyle(.borderless)
                Spacer()
                if isPlaying {
                    Label("Playing now", systemImage: "speaker.wave.2.fill").foregroundStyle(Color.accentColor)
                } else {
                    Button {
                        controller.play(playlist: playlist.id)
                    } label: {
                        Label("Play now", systemImage: "play.fill")
                    }
                    .controlSize(.large)
                }
            }
            Text("The panel cycles through the playing playlist when no followed team is playing and night mode is off. Choosing a playlist (or showing an item) puts a game that's on now aside; later games still take over.")
                .foregroundStyle(.secondary)
            List {
                ForEach($playlist.items) { $item in
                    HStack {
                        Image(systemName: icon(item.kind))
                        Text(title(item.kind))
                        Spacer()
                        Stepper("\(item.seconds) s", value: $item.seconds, in: 5...600, step: 5)
                            .frame(width: 140)
                        Button {
                            controller.showNow(item.kind)
                        } label: { Image(systemName: "play.fill") }
                        .buttonStyle(.borderless)
                        .help("Show this on the panel now")
                        Button {
                            let id = item.id
                            playlist.items.removeAll { $0.id == id }
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove from this playlist")
                    }
                    .contextMenu {
                        Button("Show now") { controller.showNow(item.kind) }
                        Button("Remove from playlist", role: .destructive) {
                            let id = item.id
                            playlist.items.removeAll { $0.id == id }
                        }
                    }
                }
                .onMove { playlist.items.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { playlist.items.remove(atOffsets: $0) }
            }
            .overlay {
                if playlist.items.isEmpty {
                    Text("Empty. Add something below.").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Add weather") { playlist.items.append(PlaylistItem(kind: .weather, seconds: 60)) }
                Button("Add today's scores") { playlist.items.append(PlaylistItem(kind: .multiScore, seconds: 40)) }
                Menu("Add AI usage") {
                    Button("All tools, one screen each") { playlist.items.append(PlaylistItem(kind: .aiUsage, seconds: 21)) }
                    Divider()
                    ForEach(UsageTool.allCases, id: \.self) { tool in
                        Button("\(tool.title) only") { playlist.items.append(PlaylistItem(kind: .aiUsageTool(tool), seconds: 10)) }
                    }
                }
                .fixedSize()
                Button("Add New Year's countdown") { playlist.items.append(PlaylistItem(kind: .newYear, seconds: 30)) }
                Menu("Add saved picture") {
                    ForEach(controller.library.items) { item in
                        Button(item.name) {
                            playlist.items.append(PlaylistItem(kind: .media(item.id), seconds: item.isAnimated ? 30 : 20))
                        }
                    }
                }
                .fixedSize()
            }
            Text("Drag to reorder. ▶ shows an item now, ⊖ removes it. Today's scores are skipped when there are no games.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
    }

    func icon(_ k: PlaylistKind) -> String {
        switch k {
        case .weather: return "cloud.sun"
        case .multiScore: return "square.grid.2x2"
        case .media: return "photo"
        case .aiUsage, .aiUsageTool: return "gauge.with.dots.needle.50percent"
        case .newYear: return "party.popper"
        }
    }

    func title(_ k: PlaylistKind) -> String {
        switch k {
        case .weather: return "Weather"
        case .multiScore: return "Today's scores (4 at a time)"
        case .media(let id): return controller.library.items.first { $0.id == id }?.name ?? "Missing picture"
        case .aiUsage: return "AI usage (all tools, one screen each)"
        case .aiUsageTool(let tool): return "AI usage: \(tool.title)"
        case .newYear: return "New Year's countdown"
        }
    }
}

/// A quick switcher for the playing playlist, used on Now showing and the
/// menu bar.
struct PlaylistPicker: View {
    @EnvironmentObject var controller: PanelController

    var body: some View {
        Picker("Playlist", selection: Binding(
            get: { controller.settings.activePlaylist?.id ?? UUID() },
            set: { controller.play(playlist: $0) }
        )) {
            ForEach(controller.settings.playlists) { p in
                Text(p.name).tag(p.id)
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
    }
}

/// Puts any loaded game on the panel, over everything else.
struct GamePicker: View {
    @EnvironmentObject var controller: PanelController

    var body: some View {
        Menu(controller.pickedGameID == nil ? "Show a game" : "Showing a game") {
            if controller.pickedGameID != nil {
                Button("Stop showing the picked game") { controller.pick(nil) }
                Divider()
            }
            ForEach(League.allCases) { league in
                let list = (controller.games[league] ?? []).sorted(by: GamePicker.order)
                if !list.isEmpty {
                    Section(league.title) {
                        ForEach(list) { g in
                            Button {
                                controller.pick(g)
                            } label: {
                                if controller.pickedGameID == g.id {
                                    Label(label(g), systemImage: "checkmark")
                                } else {
                                    Text(label(g))
                                }
                            }
                        }
                    }
                }
            }
            if League.allCases.allSatisfy({ (controller.games[$0] ?? []).isEmpty }) {
                Text("No games loaded yet")
            }
        }
        .fixedSize()
    }

    func label(_ g: Game) -> String {
        "\(g.away.team.abbreviation) @ \(g.home.team.abbreviation) · \(g.statusLine())"
    }

    /// Live games first, then upcoming, then finals.
    static func order(_ a: Game, _ b: Game) -> Bool {
        func rank(_ g: Game) -> Int { g.state == .live ? 0 : (g.state == .pre ? 1 : 2) }
        return rank(a) != rank(b) ? rank(a) < rank(b) : a.date < b.date
    }
}

// MARK: Weather

struct WeatherSettingsView: View {
    @EnvironmentObject var controller: PanelController
    @State private var query = ""
    @State private var searching = false
    @State private var message: String?
    @State private var demo: SkyCondition?
    @State private var demoTemp: Double = 72

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 24) {
                    LEDPreview(animation: previewAnimation).frame(width: 260, height: 260)
                    VStack(alignment: .leading, spacing: 10) {
                        if let w = controller.weather {
                            Text("\(Int((controller.settings.temperatureUnit == .fahrenheit ? w.temperatureF : w.temperatureC).rounded()))\(controller.settings.temperatureUnit.symbol), \(w.condition.title)")
                                .font(.title2.weight(.semibold))
                            Text("\(controller.settings.location.name) · from \(w.source) at \(w.fetchedAt.formatted(date: .omitted, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                            if w.source == "Apple Weather" {
                                Link(" Weather", destination: URL(string: "https://weatherkit.apple.com/legal-attribution.html")!).font(.caption)
                            }
                        } else {
                            Text("Loading weather…").foregroundStyle(.secondary)
                        }
                        Picker("Units", selection: $controller.settings.temperatureUnit) {
                            Text("°F").tag(TemperatureUnit.fahrenheit)
                            Text("°C").tag(TemperatureUnit.celsius)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 140)
                    }
                }

                Text("Home location").font(.headline)
                HStack {
                    TextField("City or ZIP code", text: $query).frame(width: 260).onSubmit(search)
                    Button("Set", action: search).disabled(query.isEmpty || searching)
                    if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                }

                Text("Try every scene").font(.headline)
                HStack {
                    Picker("Scene", selection: $demo) {
                        Text("Live weather").tag(SkyCondition?.none)
                        ForEach(SkyCondition.allCases, id: \.self) { Text($0.title).tag(SkyCondition?.some($0)) }
                    }
                    .frame(width: 220)
                    Slider(value: $demoTemp, in: -10...105) { Text("Temp") }.frame(width: 200)
                    Text("\(Int(demoTemp))°F")
                    if demo != nil {
                        Button("Show on panel") { controller.sendNow(previewAnimation) }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Weather")
    }

    var previewAnimation: PixelAnimation {
        if let demo {
            let w = WeatherSnapshot(condition: demo, temperatureC: (demoTemp - 32) * 5 / 9, isDaylight: (7..<19).contains(Calendar.current.component(.hour, from: Date())))
            return WeatherScene.render(w, unit: controller.settings.temperatureUnit)
        }
        guard let w = controller.weather else { return .blank }
        return WeatherScene.render(w, unit: controller.settings.temperatureUnit)
    }

    func search() {
        searching = true
        CLGeocoder().geocodeAddressString(query) { places, error in
            searching = false
            guard let p = places?.first, let loc = p.location else {
                message = "Couldn't find \"\(query)\"."
                return
            }
            let name = [p.locality, p.administrativeArea].compactMap { $0 }.joined(separator: ", ")
            controller.settings.location = HomeLocation(name: name.isEmpty ? query : name, latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
            message = "Set to \(controller.settings.location.name)."
            controller.refreshNow()
        }
    }
}

// MARK: Schedule

struct ScheduleView: View {
    @EnvironmentObject var controller: PanelController

    var body: some View {
        Form {
            Section("Night mode") {
                Toggle("Turn the panel off at night", isOn: $controller.settings.nightMode.enabled)
                DatePicker("Off at", selection: minutesOfDay($controller.settings.nightMode.startMinute), displayedComponents: .hourAndMinute)
                DatePicker("On at", selection: minutesOfDay($controller.settings.nightMode.endMinute), displayedComponents: .hourAndMinute)
                Text("A live game for a team you follow (or a game you picked) keeps the panel on until the final.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Priorities") {
                Stepper("Keep a picture sent from the phone up for \(controller.settings.phoneHoldMinutes) min",
                        value: $controller.settings.phoneHoldMinutes, in: 5...480, step: 5)
                Stepper("Show a followed team's game \(controller.settings.pregameMinutes) min before it starts",
                        value: $controller.settings.pregameMinutes, in: 0...180, step: 5)
                Toggle("Celebrate when a followed team scores", isOn: $controller.settings.celebrations)
                Text("Hockey goals light a goal lamp in the scoring team's colour whenever that game fills the panel.")
                    .font(.caption).foregroundStyle(.secondary)
                GoalLampTestRow()
            }
            Section("Today's scores view") {
                ForEach(League.allCases) { l in
                    Toggle(l.title, isOn: Binding(
                        get: { controller.settings.multiScoreLeagues.contains(l) },
                        set: { on in
                            controller.settings.multiScoreLeagues.removeAll { $0 == l }
                            if on { controller.settings.multiScoreLeagues.append(l) }
                        }
                    ))
                }
                Text("College football shows ranked teams and the teams you follow.").font(.caption).foregroundStyle(.secondary)
            }
            Section("This Mac") {
                Toggle("Keep the Mac awake so scores keep updating", isOn: $controller.settings.keepMacAwake)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Schedule")
    }
}

/// Picks an NHL team and puts its goal lamp on the panel.
struct GoalLampTestRow: View {
    @EnvironmentObject var controller: PanelController
    @State private var teamID: Team.ID?

    var nhlTeams: [Team] { (controller.teams[.nhl] ?? []).sorted { $0.name < $1.name } }

    /// Your first followed hockey team, else the first in the list.
    var team: Team? {
        let all = nhlTeams
        if let id = teamID, let t = all.first(where: { $0.id == id }) { return t }
        return controller.settings.followedTeams.first { $0.league == .nhl } ?? all.first
    }

    var body: some View {
        HStack {
            Picker("Goal lamp", selection: Binding(get: { team?.id }, set: { teamID = $0 })) {
                ForEach(nhlTeams) { t in Text(t.name).tag(Team.ID?.some(t.id)) }
            }
            if let team {
                Circle().fill(Color(team.goalLampColor)).frame(width: 12, height: 12)
            }
            if controller.goalLampTestUntil != nil {
                Button("Stop") { controller.stopGoalLampTest() }
            } else {
                Button("Test goal lamp") { if let team { controller.testGoalLamp(team) } }
                    .disabled(team == nil)
            }
        }
        .task { await controller.loadTeamsIfNeeded() }
    }
}

/// A minutes-after-midnight setting as the date a time picker wants.
func minutesOfDay(_ b: Binding<Int>) -> Binding<Date> {
    Binding(
        get: { Calendar.current.date(bySettingHour: b.wrappedValue / 60, minute: b.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
        set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            b.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
    )
}

// MARK: Panel

struct PanelView: View {
    @EnvironmentObject var controller: PanelController

    var body: some View {
        PanelViewInner(link: controller.link)
    }
}

struct PanelViewInner: View {
    @EnvironmentObject var controller: PanelController
    @ObservedObject var link: PanelLink
    @State private var testing = false

    var body: some View {
        Form {
            Section("Connection") {
                ConnectionBadge()
                if let info = link.deviceInfo {
                    Text("Panel reports \(info.width)×\(info.height) (type \(info.deviceType))").font(.caption)
                }
                if let p = link.uploadProgress {
                    ProgressView(value: p) { Text("Uploading") }
                }
                HStack {
                    Button(link.state == .scanning ? "Stop looking" : "Look for panels") {
                        link.state == .scanning ? link.stopScan() : link.startScan()
                    }
                    if link.state == .connected {
                        Button("Disconnect") { Task { await link.disconnect() } }
                    }
                }
                ForEach(link.discovered) { p in
                    HStack {
                        Text(p.name)
                        Text("\(p.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Use this panel") {
                            Task {
                                try? await link.connect(id: p.id)
                                controller.refreshNow() // resend the picture, which also clears old errors
                            }
                        }
                    }
                }
            }
            Section("Display") {
                HStack {
                    Text("Brightness")
                    Slider(value: Binding(get: { Double(controller.settings.brightness) }, set: { controller.settings.brightness = Int($0) }), in: 5...100) { editing in
                        if !editing { controller.applyBrightness() }
                    }
                    Text("\(controller.settings.brightness)%").monospacedDigit().frame(width: 44)
                }
            }
            Section("Tests") {
                Text(controller.settings.measuredGIFLimit.map { "Largest GIF the panel accepted: \($0 / 1024) KB" }
                     ?? "GIF size limit not measured yet; using 200 KB.")
                HStack {
                    Button("Measure GIF size limit") {
                        testing = true
                        Task { await controller.measureGIFLimit(); testing = false }
                    }
                    Button("Test live drawing speed") {
                        testing = true
                        Task { await controller.measureStreaming(); testing = false }
                    }
                    if testing { ProgressView().controlSize(.small) }
                }
                .disabled(testing)
                ForEach(Array(controller.diagnosticsLog.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(.caption, design: .monospaced))
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Panel")
    }
}

// MARK: AI usage

struct UsageView: View {
    @EnvironmentObject var controller: PanelController
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    if let at = controller.usageFetchedAt {
                        Text("Checked at \(at.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                    }
                    Button("Check now") {
                        loading = true
                        Task { await controller.refreshUsage(); loading = false }
                    }
                    Button("Show all on panel") { controller.sendNow(UsageRenderer.render(controller.usage)) }
                    if loading { ProgressView().controlSize(.small) }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 20, alignment: .top)], alignment: .leading, spacing: 20) {
                    ForEach(UsageTool.allCases, id: \.self) { tool in
                        let s = controller.usage.first { $0.tool == tool }
                        VStack(alignment: .leading, spacing: 6) {
                            LEDPreview(animation: UsageRenderer.render(controller.usage, tool: tool)).frame(width: 200, height: 200)
                            Text(tool.title).font(.headline).foregroundStyle(Color(tool.color))
                            if let p = s?.problem {
                                Text(p).font(.caption).foregroundStyle(.orange)
                            }
                            ForEach(Array((s?.meters ?? []).enumerated()), id: \.offset) { _, m in
                                Text("\(m.label == "5H" ? "5-hour" : "Weekly"): \(Int((m.used * 100).rounded()))% used"
                                     + (m.resetsAt.map { ", resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""))
                                    .font(.callout)
                            }
                            Button("Show on panel") { controller.sendNow(UsageRenderer.render(controller.usage, tool: tool)) }
                        }
                    }
                }
                Text("Claude numbers come from your Claude Code sign-in; macOS asks once whether LED Panel may read it (choose Always Allow). Antigravity numbers come from the agy command-line tool. In a playlist, \"Add AI usage\" can add all tools (one screen each, taking turns) or one tool on its own, so each can be a separate item with its own time. Usage is checked every 5 minutes while any of them is in the playing playlist.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 560, alignment: .leading)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("AI usage")
        .task {
            if controller.usage.isEmpty { loading = true; await controller.refreshUsage(); loading = false }
        }
    }
}

// MARK: New Year's

struct NewYearView: View {
    @EnvironmentObject var controller: PanelController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 24) {
                    TimelineView(.periodic(from: .now, by: 0.2)) { context in
                        LEDPreview(animation: PixelAnimation(still: controller.newYearFrame(at: context.date)))
                    }
                    .frame(width: 320, height: 320)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(title).font(.title2.weight(.semibold))
                        ConnectionBadge()
                        if controller.newYearPinned {
                            Button("Stop showing countdown") { controller.pinNewYear(false) }
                        } else {
                            Button("Show on panel now") { controller.pinNewYear(true) }
                                .disabled(controller.newYearTest != nil)
                        }
                        if controller.newYearTest != nil {
                            Button("Stop test") { controller.stopNewYearTest() }
                        } else {
                            Button("Test from 30 seconds") { controller.startNewYearTest() }
                        }
                        Text(testNote).font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: 300, alignment: .leading)
                    }
                }
                Text("New Year's Eve").font(.headline)
                Toggle("Show the countdown by itself on December 31", isOn: $controller.settings.newYearTakeover)
                DatePicker("Starting at", selection: minutesOfDay($controller.settings.newYearStartMinute), displayedComponents: .hourAndMinute)
                    .fixedSize()
                    .disabled(!controller.settings.newYearTakeover)
                Text("It keeps the panel on through night mode until 12:10. A followed team's game still shows until the last 10 minutes, when the countdown takes over.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 560, alignment: .leading)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("New Year's")
    }

    var title: String {
        guard let test = controller.newYearTest else { return "Ball drop countdown" }
        return test.startedAt == nil ? "Sending the test to the panel…" : "Testing with a pretend clock"
    }

    var testNote: String {
        if let test = controller.newYearTest, test.previewOnly {
            return "The panel isn't connected, so this test is only on screen."
        }
        return "The test pretends it's 30 seconds to midnight, drops the ball at 10, sets off the fireworks, then goes back to normal."
    }
}

// MARK: AI GIF maker

struct AIGIFMakerMacView: View {
    var body: some View {
        ScrollView {
            GIFMakerView { model in
                AIGIFMacActions(model: model)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(24)
        }
        .navigationTitle("AI GIF maker")
    }
}

struct AIGIFMacActions: View {
    @EnvironmentObject var controller: PanelController
    @ObservedObject var model: ConversionModel
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Show now") { controller.sendNow(model.chosen) }
                Button("Save") {
                    do {
                        let encoded = try model.encoded(limit: controller.settings.gifByteLimit)
                        guard encoded.fits else { message = "Too big for the panel even after shrinking."; return }
                        try controller.library.add(name: model.name, data: encoded.data, isAnimated: !encoded.animation.isStill)
                        message = "Saved to Pictures & GIFs. Switch on \"In rotation\" there to add it to the playing playlist."
                    } catch {
                        message = error.localizedDescription
                    }
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
