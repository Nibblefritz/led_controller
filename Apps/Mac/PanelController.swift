import Foundation
import PanelKit
import SwiftUI

/// The Mac's always-on brain: keeps the panel connected, fetches weather
/// and scores, decides what to show, and uploads only when it changes.
@MainActor
final class PanelController: ObservableObject {
    let link = PanelLink()
    let library = MediaLibrary()
    private let settingsStore = SettingsStore()
    private let espn = ESPNClient()
    private let weatherProvider = WeatherProvider()
    let logos = LogoStore()

    @Published var settings: ControllerSettings { didSet { settingsStore.save(settings); settingsChanged() } }
    @Published private(set) var decision = SchedulerDecision(content: .weather, reason: "Starting up")
    @Published private(set) var preview: PixelAnimation = .blank
    @Published private(set) var games: [League: [Game]] = [:]
    @Published private(set) var teams: [League: [Team]] = [:]
    @Published private(set) var weather: WeatherSnapshot?
    @Published private(set) var lastError: String?
    @Published private(set) var lastUploadNote: String?
    @Published var pickedGameID: String?
    @Published private(set) var phoneHoldUntil: Date?
    @Published private(set) var releasedToPhone = false
    @Published var diagnosticsLog: [String] = []
    @Published private(set) var usage: [UsageSection] = []
    @Published private(set) var usageFetchedAt: Date?

    private var lastFetch: [League: Date] = [:]
    private var weatherFetchedAt: Date?
    private var finalSeenAt: [String: Date] = [:]
    private var lastScores: [String: (Int, Int)] = [:]
    private var celebrationQueue: [PixelAnimation] = []
    private var celebrationUntil: Date?
    private var lastUploaded: Data?
    private var panelPoweredOn: Bool?
    private var releaseDeadline: Date?
    private var nextReconnect = Date.distantPast
    private var reconnectDelay: TimeInterval = 5
    private var loop: Task<Void, Never>?
    private var server: RemoteServer?
    private var activity: NSObjectProtocol?
    private var tickRunning = false

    init() {
        settings = SettingsStore().load()
    }

    // MARK: Lifecycle

    func start() {
        guard loop == nil else { return }
        applyKeepAwake()
        startRemoteServer()
        link.onUnexpectedDisconnect = { [weak self] in
            self?.lastUploaded = nil
            self?.panelPoweredOn = nil
        }
        loop = Task { [weak self] in
            await self?.loadTeamsIfNeeded()
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    /// Stops App Nap from pausing the loop and, if chosen, keeps the Mac
    /// from idle-sleeping so live scores keep flowing.
    private func applyKeepAwake() {
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        activity = ProcessInfo.processInfo.beginActivity(
            options: settings.keepMacAwake ? .userInitiated : .userInitiatedAllowingIdleSystemSleep,
            reason: "Driving the LED panel"
        )
    }

    private func settingsChanged() {
        applyKeepAwake()
        lastUploaded = nil
        Task { await tick() }
    }

    private func startRemoteServer() {
        let s = RemoteServer { [weak self] message in
            guard let self else { return .failure("The Mac app is closing.") }
            return await self.handleRemote(message)
        }
        do {
            try s.start(name: Host.current().localizedName ?? "Mac")
            server = s
        } catch {
            lastError = "Couldn't start the phone connection: \(error.localizedDescription)"
        }
    }

    // MARK: Main loop

    func refreshNow() {
        lastFetch = [:]
        weatherFetchedAt = nil
        lastUploaded = nil
        Task { await tick() }
    }

    func tick() async {
        guard !tickRunning else { return }
        tickRunning = true
        defer { tickRunning = false }

        await refreshData()
        if let deadline = releaseDeadline, Date() > deadline {
            // The phone never said it finished; take the panel back.
            releasedToPhone = false
            releaseDeadline = nil
        }

        let mediaIDs = Set(library.items.map(\.id))
        let input = SchedulerInput(
            now: Date(),
            settings: settings,
            games: allGames,
            pickedGameID: pickedGameID,
            finalSeenAt: finalSeenAt,
            phoneHoldUntil: phoneHoldUntil,
            mediaExists: { mediaIDs.contains($0) }
        )
        var d = Scheduler.decide(input)
        if d.pickedGameExpired { pickedGameID = nil }
        if let until = phoneHoldUntil, until <= Date() { phoneHoldUntil = nil }

        // A celebration interrupts the game it belongs to for a few seconds.
        if let until = celebrationUntil, until > Date(), case .game = d.content {
            decision = SchedulerDecision(content: d.content, reason: "Celebrating!")
            return
        }
        celebrationUntil = nil
        if case .game = d.content, let party = celebrationQueue.first {
            celebrationQueue.removeFirst()
            d.reason = "Celebrating!"
            decision = d
            preview = party
            await push(party, force: true)
            celebrationUntil = Date().addingTimeInterval(Double(party.totalDuration) / 1000 * 2)
            return
        }
        celebrationQueue.removeAll()

        decision = d
        guard let anim = await render(d.content) else {
            if d.content == .off { await setPower(false) }
            return
        }
        preview = anim
        await push(anim, force: false)
    }

    var allGames: [Game] { games.values.flatMap { $0 } }

    func render(_ content: PanelContent) async -> PixelAnimation? {
        switch content {
        case .off, .phoneHold:
            return nil
        case .weather:
            guard let w = weather else { return nil }
            return WeatherScene.render(w, unit: settings.temperatureUnit)
        case .multiScore:
            let pool = allGames.filter { settings.multiScoreLeagues.contains($0.league) && Calendar.current.isDateInToday($0.date) }
            let ranked = pool.filter { $0.league != .ncaaf || $0.home.rank != nil || $0.away.rank != nil || settings.followedTeams.contains(where: $0.involves) }
            return ScoreboardRenderer.multi(ScoreboardRenderer.multiScoreOrder(ranked, followed: settings.followedTeams))
        case .game(let id):
            guard let g = allGames.first(where: { $0.id == id }) else { return nil }
            let away = await logos.logo(for: g.away.team)
            let home = await logos.logo(for: g.home.team)
            return ScoreboardRenderer.single(g, awayLogo: away, homeLogo: home)
        case .media(let id):
            guard let data = library.data(for: id) else { return nil }
            return try? ImageCodec.decodePanelGIF(data)
        case .aiUsage:
            if usage.isEmpty { await refreshUsage() }
            return UsageRenderer.render(usage)
        case .aiUsageTool(let tool):
            if usage.isEmpty { await refreshUsage() }
            return UsageRenderer.render(usage, tool: tool)
        }
    }

    private func push(_ anim: PixelAnimation, force: Bool) async {
        guard !releasedToPhone else { return }
        guard await ensureConnected() else { return }
        await setPower(true)
        do {
            let encoded = try GIFBudget.encode(anim, maxBytes: settings.gifByteLimit)
            if !force, encoded.data == lastUploaded { return }
            try await link.upload(encoded)
            lastUploaded = encoded.data
            lastUploadNote = "Sent \(encoded.data.count / 1024) KB at \(Date().formatted(date: .omitted, time: .shortened))"
                + (encoded.changes.isEmpty ? "" : " (\(encoded.changes.joined(separator: ", ")))")
            lastError = nil
        } catch {
            lastError = "Upload failed: \(error.localizedDescription)"
            lastUploaded = nil
        }
    }

    private func setPower(_ on: Bool) async {
        guard panelPoweredOn != on, !releasedToPhone, await ensureConnected() else { return }
        do {
            try await link.setPower(on)
            panelPoweredOn = on
            if on {
                try await link.setBrightness(settings.brightness)
            } else {
                lastUploaded = nil
            }
        } catch {
            lastError = "Couldn't switch the panel \(on ? "on" : "off"): \(error.localizedDescription)"
        }
    }

    private func ensureConnected() async -> Bool {
        if link.state == .connected { return true }
        guard Date() >= nextReconnect else { return false }
        do {
            try await link.connectAutomatically()
            reconnectDelay = 5
            panelPoweredOn = nil
            lastUploaded = nil
            try? await link.setBrightness(settings.brightness)
            return true
        } catch {
            lastError = error.localizedDescription
            nextReconnect = Date().addingTimeInterval(reconnectDelay)
            reconnectDelay = min(60, reconnectDelay * 2)
            return false
        }
    }

    func applyBrightness() {
        Task { try? await link.setBrightness(settings.brightness) }
    }

    // MARK: Data

    private var neededLeagues: Set<League> {
        var s = Set(settings.followedTeams.map(\.league))
        s.formUnion(settings.multiScoreLeagues)
        if let p = pickedGameID, let l = League(rawValue: String(p.split(separator: ":").first ?? "")) { s.insert(l) }
        return s
    }

    private func refreshData() async {
        let now = Date()
        for league in neededLeagues {
            let list = games[league] ?? []
            let hot = list.contains { g in
                g.state == .live || (g.state == .pre && g.date.timeIntervalSince(now) < 45 * 60 && g.date > now.addingTimeInterval(-3 * 3600))
            }
            let interval: TimeInterval = hot ? 20 : 600
            if let last = lastFetch[league], now.timeIntervalSince(last) < interval { continue }
            do {
                let fresh = try await espn.scoreboard(league)
                lastFetch[league] = now
                noteChanges(old: list, new: fresh)
                games[league] = fresh
            } catch {
                lastFetch[league] = now.addingTimeInterval(-interval + 60) // retry in a minute
                lastError = "Couldn't load \(league.title) scores: \(error.localizedDescription)"
            }
        }
        let wantsUsage = settings.playlist.contains {
            if case .aiUsageTool = $0.kind { return true }
            return $0.kind == .aiUsage
        }
        if wantsUsage, usageFetchedAt.map({ now.timeIntervalSince($0) > 5 * 60 }) ?? true {
            await refreshUsage()
        }
        if weatherFetchedAt.map({ now.timeIntervalSince($0) > 12 * 60 }) ?? true {
            do {
                weather = try await weatherProvider.current(at: settings.location)
                weatherFetchedAt = now
            } catch {
                weatherFetchedAt = now.addingTimeInterval(-11 * 60) // retry in a minute
                lastError = "Couldn't load the weather: \(error.localizedDescription)"
            }
        }
    }

    /// Spots finals (to linger) and followed-team scores (to celebrate).
    private func noteChanges(old: [Game], new: [Game]) {
        for g in new {
            if g.state == .final, finalSeenAt[g.id] == nil {
                let watchedItEnd = old.contains { $0.id == g.id && $0.state != .final }
                finalSeenAt[g.id] = Scheduler.finalTime(of: g, watchedItEnd: watchedItEnd, now: Date())
            }
            let scores = (g.away.score ?? 0, g.home.score ?? 0)
            defer { lastScores[g.id] = scores }
            guard settings.celebrations, g.state == .live, let before = lastScores[g.id] else { continue }
            for (team, delta) in [(g.away.team, scores.0 - before.0), (g.home.team, scores.1 - before.1)] where delta > 0 {
                let mine = settings.followedTeams.contains { $0.league == team.league && $0.espnID == team.espnID }
                guard mine else { continue }
                Task {
                    let logo = await logos.logo(for: team)
                    celebrationQueue.append(ScoreboardRenderer.celebration(team: team, logo: logo, kind: .from(league: team.league, points: delta)))
                }
            }
        }
    }

    func refreshUsage() async {
        usage = await UsageReaders.readAll()
        usageFetchedAt = Date()
    }

    func loadTeamsIfNeeded() async {
        for league in League.allCases where teams[league] == nil {
            if let list = try? await espn.teams(league) { teams[league] = list }
        }
        if settings.followedTeams.isEmpty {
            let all = teams.values.flatMap { $0 }
            let defaults = ControllerSettings.matchDefaultTeams(in: all)
            if !defaults.isEmpty { settings.followedTeams = defaults }
        }
    }

    func fetchGames(_ league: League) async {
        if let fresh = try? await espn.scoreboard(league) {
            noteChanges(old: games[league] ?? [], new: fresh)
            games[league] = fresh
            lastFetch[league] = Date()
        }
    }

    func pick(_ game: Game?) {
        pickedGameID = game?.id
        lastUploaded = nil
        Task { await tick() }
    }

    /// Switches the idle rotation to another saved playlist.
    func play(playlist id: UUID) {
        guard settings.playlists.contains(where: { $0.id == id }), settings.activePlaylist?.id != id else { return }
        settings.activePlaylistID = id
    }

    /// Whether a saved picture is in the playlist that's playing.
    func isInRotation(_ id: UUID) -> Bool {
        settings.playlist.contains { $0.kind == .media(id) }
    }

    func setInRotation(_ item: MediaItem, _ on: Bool) {
        settings.playlist.removeAll { $0.kind == .media(item.id) }
        if on { settings.playlist.append(PlaylistItem(kind: .media(item.id), seconds: item.isAnimated ? 30 : 20)) }
    }

    func resumeSchedule() {
        phoneHoldUntil = nil
        lastUploaded = nil
        Task { await tick() }
    }

    func sendNow(_ anim: PixelAnimation) {
        preview = anim
        Task {
            await push(anim, force: true)
            phoneHoldUntil = Date().addingTimeInterval(Double(settings.phoneHoldMinutes * 60))
        }
    }

    // MARK: Phone

    var status: RemoteStatus {
        RemoteStatus(
            reason: decision.reason,
            panelConnected: link.state == .connected,
            pickedGameID: pickedGameID,
            holdUntil: phoneHoldUntil,
            nightModeActive: settings.nightMode.isActive(at: Date()),
            gifByteLimit: settings.gifByteLimit,
            playlists: settings.playlists.map(PlaylistSummary.init),
            activePlaylistID: settings.activePlaylist?.id
        )
    }

    func handleRemote(_ m: RemoteMessage) async -> RemoteMessage {
        switch m {
        case .requestRelease:
            releasedToPhone = true
            releaseDeadline = Date().addingTimeInterval(180)
            await link.disconnect()
            return .released
        case .uploadDone:
            releasedToPhone = false
            releaseDeadline = nil
            phoneHoldUntil = Date().addingTimeInterval(Double(settings.phoneHoldMinutes * 60))
            lastUploaded = nil
            panelPoweredOn = nil
            nextReconnect = .distantPast
            Task { await tick() }
            return .status(status)
        case .resumeSchedule:
            releasedToPhone = false
            resumeSchedule()
            return .status(status)
        case .pickGame(let id):
            pickedGameID = id
            if let id, let l = League(rawValue: String(id.split(separator: ":").first ?? "")) {
                await fetchGames(l)
            }
            lastUploaded = nil
            Task { await tick() }
            return .status(status)
        case .playPlaylist(let id):
            guard settings.playlists.contains(where: { $0.id == id }) else { return .failure("That playlist is gone from the Mac.") }
            play(playlist: id)
            return .status(status)
        case .saveToMac(let name, let data, let animated):
            do {
                try library.add(name: name, data: data, isAnimated: animated)
                return .ok
            } catch {
                return .failure(error.localizedDescription)
            }
        case .getStatus:
            return .status(status)
        case .released, .status, .ok, .failure:
            return .failure("Unexpected message")
        }
    }

    // MARK: Diagnostics

    private func log(_ s: String) {
        diagnosticsLog.append("\(Date().formatted(date: .omitted, time: .standard))  \(s)")
    }

    /// Uploads ever larger GIFs until the panel refuses one, and remembers
    /// the largest that worked. Takes a minute or two.
    func measureGIFLimit() async {
        log("GIF size test starting")
        guard await ensureConnected() else { log("Not connected"); return }
        var best: Int?
        for kb in [16, 32, 64, 96, 128, 192, 256, 384, 512, 768] {
            let anim = Diagnostics.noiseAnimation(targetBytes: kb * 1024)
            guard let data = try? ImageCodec.encodeGIF(anim) else { continue }
            do {
                try await link.upload(data, kind: .gif)
                best = data.count
                log("\(data.count / 1024) KB: accepted")
            } catch {
                log("\(data.count / 1024) KB: refused (\(error.localizedDescription))")
                break
            }
        }
        if let best {
            settings.measuredGIFLimit = best
            log("Largest accepted: \(best / 1024) KB. Saved as the upload limit.")
        }
        // The panel may need a reconnect after a refused upload.
        await link.disconnect()
        lastUploaded = nil
        nextReconnect = .distantPast
    }

    /// Times live pixel drawing to see whether streaming frames is practical.
    func measureStreaming() async {
        log("Live drawing test starting")
        guard await ensureConnected() else { log("Not connected"); return }
        do {
            try await link.send(PanelProtocol.diyMode(true))
            let start = Date()
            var count = 0
            for y in 0..<8 {
                for x in 0..<32 {
                    try await link.send(PanelProtocol.pixel(x: x, y: y, color: RGB(r: x * 8, g: 255 - y * 30, b: 128)))
                    count += 1
                }
            }
            let secs = Date().timeIntervalSince(start)
            let perSecond = Double(count) / max(0.001, secs)
            let fullFrame = 1024 / perSecond
            log(String(format: "%.0f pixels per second; a full new frame would take %.1f s", perSecond, fullFrame))
            log(fullFrame < 0.5 ? "Fast enough for live animation." : "Too slow for live animation; keep using looping GIFs.")
            try await link.send(PanelProtocol.diyMode(false))
        } catch {
            log("Failed: \(error.localizedDescription)")
        }
        lastUploaded = nil
    }
}

enum Diagnostics {
    /// Random-noise frames compress badly, so the GIF size is predictable.
    static func noiseAnimation(targetBytes: Int) -> PixelAnimation {
        let frames = max(1, targetBytes / 1500)
        var seed: UInt64 = 7
        func next() -> UInt8 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: seed >> 33)
        }
        let imgs = (0..<frames).map { _ -> PixelImage in
            var img = PixelImage()
            for i in img.pixels.indices { img.pixels[i] = RGB(next() & 0xF0, next() & 0xF0, next() & 0xC0) }
            return img
        }
        return PixelAnimation(frames: imgs, delays: Array(repeating: 100, count: frames))
    }
}
