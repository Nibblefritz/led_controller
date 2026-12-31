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
    @Published private(set) var preview: PixelAnimation = .blank { didSet { previewStartedAt = nil } }
    /// Set when the preview has to run in step with the clock.
    @Published private(set) var previewStartedAt: Date?
    @Published private(set) var games: [League: [Game]] = [:]
    @Published private(set) var teams: [League: [Team]] = [:]
    @Published private(set) var weather: WeatherSnapshot?
    @Published private(set) var lastError: String?
    @Published private(set) var lastUploadNote: String?
    @Published var pickedGameID: String?
    @Published private(set) var phoneHoldUntil: Date?
    /// Followed-team games put aside because something was chosen by hand.
    @Published private(set) var skippedGameIDs: Set<String> = []
    @Published private(set) var releasedToPhone = false
    @Published var diagnosticsLog: [String] = []
    @Published private(set) var usage: [UsageSection] = []
    @Published private(set) var usageFetchedAt: Date?

    /// The New Year's countdown was put up by hand.
    @Published private(set) var newYearPinned = false
    @Published private(set) var newYearTest: NewYearTest?

    private var newYearClip: NewYearClip?
    /// Upload speed seen so far, to time countdown clips.
    private var secondsPerByte = 1.0 / 8000
    private var lastFetch: [League: Date] = [:]
    private var weatherFetchedAt: Date?
    private var finalSeenAt: [String: Date] = [:]
    private var lastScores: [String: (Int, Int)] = [:]
    /// Waiting celebrations. A goal lamp names its game and only plays
    /// while that game is the one on the panel.
    private var celebrationQueue: [(anim: PixelAnimation, hold: TimeInterval, gameID: String?)] = []
    private var celebrationUntil: Date?
    /// While set, a goal lamp test is on the panel and the schedule waits.
    @Published private(set) var goalLampTestUntil: Date?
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
            self?.newYearClip = nil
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

        if await runNewYearTest() { return }
        // A slow download must not hold up the last minutes to midnight.
        if !(decision.content == .newYear && isNearMidnight) { await refreshData() }
        guard newYearTest == nil else { return }
        if let until = goalLampTestUntil {
            if until > Date() { return }
            goalLampTestUntil = nil
            lastUploaded = nil
        }
        if let deadline = releaseDeadline, Date() > deadline {
            // The phone never said it finished; take the panel back.
            releasedToPhone = false
            releaseDeadline = nil
        }

        var d = Scheduler.decide(schedulerInput())
        if d.pickedGameExpired { pickedGameID = nil }
        if let until = phoneHoldUntil, until <= Date() { phoneHoldUntil = nil }

        // A celebration interrupts the game it belongs to for a few seconds.
        if let until = celebrationUntil, until > Date(), case .game = d.content {
            decision = SchedulerDecision(content: d.content, reason: "Celebrating!")
            return
        }
        celebrationUntil = nil
        if case .game(let shown) = d.content {
            celebrationQueue.removeAll { $0.gameID != nil && $0.gameID != shown }
            if let party = celebrationQueue.first {
                celebrationQueue.removeFirst()
                d.reason = party.gameID == nil ? "Celebrating!" : "Goal!"
                decision = d
                preview = party.anim
                await push(party.anim, force: true)
                celebrationUntil = Date().addingTimeInterval(party.hold)
                return
            }
        }
        celebrationQueue.removeAll()

        decision = d
        if d.content == .newYear {
            await showNewYear()
            return
        }
        newYearClip = nil
        guard let anim = await render(d.content) else {
            if d.content == .off { await setPower(false) }
            return
        }
        preview = anim
        await push(anim, force: false)
    }

    var allGames: [Game] { games.values.flatMap { $0 } }

    private func schedulerInput(now: Date = Date()) -> SchedulerInput {
        let mediaIDs = Set(library.items.map(\.id))
        return SchedulerInput(
            now: now,
            settings: settings,
            games: allGames,
            pickedGameID: pickedGameID,
            finalSeenAt: finalSeenAt,
            phoneHoldUntil: phoneHoldUntil,
            newYearPinned: newYearPinned,
            skippedGameIDs: skippedGameIDs,
            mediaExists: { mediaIDs.contains($0) }
        )
    }

    /// Something was chosen by hand (a playlist, or a picture to show now):
    /// it beats the followed-team games taking over right now, and any game
    /// picked by hand. Games that start later still take over as usual.
    private func chooseOverGames() {
        pickedGameID = nil
        skippedGameIDs.formUnion(Scheduler.takeoverGames(schedulerInput()).map(\.id))
    }

    func render(_ content: PanelContent) async -> PixelAnimation? {
        switch content {
        case .off, .phoneHold, .newYear: // the countdown sends its own timed clips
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
            try await upload(encoded)
        } catch {
            lastError = "Upload failed: \(error.localizedDescription)"
            lastUploaded = nil
        }
    }

    private func upload(_ encoded: GIFBudget.Result) async throws {
        try await link.upload(encoded)
        lastUploaded = encoded.data
        lastUploadNote = "Sent \(encoded.data.count / 1024) KB at \(Date().formatted(date: .omitted, time: .shortened))"
            + (encoded.changes.isEmpty ? "" : " (\(encoded.changes.joined(separator: ", ")))")
        lastError = nil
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
            // Don't leave an old "wasn't found" showing once we're connected.
            lastError = nil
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
                // Hockey: whoever scores gets the goal lamp, but only while
                // their game fills the panel.
                if g.league == .nhl {
                    if decision.content == .game(g.id) {
                        celebrationQueue.append((ScoreboardRenderer.goalLamp(team: team), ScoreboardRenderer.goalLampSeconds, g.id))
                    }
                    continue
                }
                let mine = settings.followedTeams.contains { $0.league == team.league && $0.espnID == team.espnID }
                guard mine else { continue }
                Task {
                    let logo = await logos.logo(for: team)
                    let party = ScoreboardRenderer.celebration(team: team, logo: logo, kind: .from(league: team.league, points: delta))
                    celebrationQueue.append((party, Double(party.totalDuration) / 1000 * 2, nil))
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
        if let game {
            // The game you picked replaces whatever was put up by hand.
            newYearPinned = false
            phoneHoldUntil = nil
            skippedGameIDs.remove(game.id)
        }
        lastUploaded = nil
        Task { await tick() }
    }

    /// Plays a saved playlist now, over any game on the panel. Choosing the
    /// one already playing also brings it back over a game.
    func play(playlist id: UUID) {
        guard settings.playlists.contains(where: { $0.id == id }) else { return }
        chooseOverGames()
        phoneHoldUntil = nil
        newYearPinned = false
        if settings.activePlaylist?.id != id {
            settings.activePlaylistID = id // saving the settings runs the schedule
        } else {
            lastUploaded = nil
            Task { await tick() }
        }
    }

    /// Shows one playlist item now, over any game, for the usual hold time.
    func showNow(_ kind: PlaylistKind) {
        if kind == .newYear { pinNewYear(true); return }
        let content: PanelContent
        switch kind {
        case .weather: content = .weather
        case .multiScore: content = .multiScore
        case .media(let id): content = .media(id)
        case .aiUsage: content = .aiUsage
        case .aiUsageTool(let tool): content = .aiUsageTool(tool)
        case .newYear: return
        }
        Task {
            if let anim = await render(content) { sendNow(anim) }
            else { lastError = "Nothing to show for that yet." }
        }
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
        skippedGameIDs = []
        newYearPinned = false
        newYearTest = nil
        lastUploaded = nil
        Task { await tick() }
    }

    func sendNow(_ anim: PixelAnimation) {
        chooseOverGames()
        newYearPinned = false
        newYearTest = nil
        newYearClip = nil
        preview = anim
        // Set before uploading so a tick meanwhile doesn't put the playlist back.
        phoneHoldUntil = Date().addingTimeInterval(Double(settings.phoneHoldMinutes * 60))
        Task { await push(anim, force: true) }
    }

    // MARK: Goal lamp test

    /// Puts a team's goal lamp up for as long as a real goal would, then
    /// hands the panel back to the schedule.
    func testGoalLamp(_ team: Team) {
        let lamp = ScoreboardRenderer.goalLamp(team: team)
        goalLampTestUntil = Date().addingTimeInterval(ScoreboardRenderer.goalLampSeconds)
        decision = SchedulerDecision(content: decision.content, reason: "Testing the \(team.abbreviation) goal lamp")
        preview = lamp
        Task {
            await push(lamp, force: true)
            try? await Task.sleep(nanoseconds: UInt64(ScoreboardRenderer.goalLampSeconds * 1_000_000_000) + 200_000_000)
            await tick()
        }
    }

    func stopGoalLampTest() {
        goalLampTestUntil = nil
        lastUploaded = nil
        Task { await tick() }
    }

    // MARK: New Year's

    /// A run of the countdown against a pretend clock.
    struct NewYearTest: Equatable {
        let id = UUID()
        /// Pretend midnight is 30 seconds after this; nil while uploading.
        var startedAt: Date?
        var previewOnly = false
    }

    static let newYearTestLead: TimeInterval = 30

    private var isNearMidnight: Bool {
        abs(NewYearCountdown.target(at: Date()).timeIntervalSinceNow) < 5 * 60
    }

    /// What the countdown looks like at a moment, following the pretend
    /// clock during a test.
    func newYearFrame(at now: Date) -> PixelImage {
        let real = NewYearCountdown.target(at: now)
        var remaining = real.timeIntervalSince(now)
        if let test = newYearTest {
            remaining = Self.newYearTestLead - (test.startedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0)
        }
        return NewYearRenderer.frame(remaining: remaining, year: Calendar.current.component(.year, from: real))
    }

    func pinNewYear(_ on: Bool) {
        newYearPinned = on
        if on {
            pickedGameID = nil
            phoneHoldUntil = nil
        }
        lastUploaded = nil
        Task { await tick() }
    }

    func startNewYearTest() {
        let test = NewYearTest()
        newYearTest = test
        Task {
            while tickRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            if newYearTest?.id == test.id { await tick() }
        }
    }

    func stopNewYearTest() {
        newYearTest = nil
        newYearClip = nil
        lastUploaded = nil
        Task { await tick() }
    }

    /// Starts or continues a test. Returns false when there's none, so the
    /// normal schedule carries on.
    private func runNewYearTest() async -> Bool {
        guard let test = newYearTest else { return false }
        if let started = test.startedAt {
            // Leave a few seconds of fireworks to cover the next upload.
            let end = Self.newYearTestLead + NewYearRenderer.finaleTail - 8
            if Date().timeIntervalSince(started) < end { return true }
            newYearTest = nil
            lastUploaded = nil
            return false
        }

        newYearClip = nil
        decision = SchedulerDecision(content: .newYear, reason: "Testing the New Year's countdown")
        let target = NewYearCountdown.target(at: Date())
        let clip = NewYearClip(start: target.addingTimeInterval(-Self.newYearTestLead), target: target)
        var sent = false
        if link.state == .connected, !releasedToPhone, let encoded = encodeNewYear(clip) {
            await setPower(true)
            sent = await sendNewYear(encoded)
        }
        guard newYearTest?.id == test.id else { return true } // stopped meanwhile
        // The pretend clock starts when the panel does, so they agree.
        let now = Date()
        newYearTest?.previewOnly = !sent
        newYearTest?.startedAt = now
        preview = NewYearRenderer.clip(clip)
        previewStartedAt = now
        return true
    }

    /// Keeps the real countdown on the panel, replacing its clip when due.
    private func showNewYear() async {
        let target = NewYearCountdown.target(at: Date())
        if let clip = newYearClip, !clip.needsReplacing(at: Date(), target: target) { return }

        // Connect first, so only the upload itself has to be predicted.
        let connected = releasedToPhone ? false : await ensureConnected()
        if connected { await setPower(true) }

        let started = Date()
        var clip = NewYearClip(start: started, target: target)
        clip.isCorrection = newYearClip.map { $0.needsReplacingOnlyForTiming(at: started, target: target) } ?? false
        guard connected, let draft = encodeNewYear(clip) else {
            newYearClip = nil
            showNewYearPreview(clip)
            return
        }
        // Start the clip at the time its upload should finish.
        let uploading = Date()
        let isCorrection = clip.isCorrection
        clip = NewYearClip(start: uploading.addingTimeInterval(Double(draft.data.count) * secondsPerByte), target: target)
        clip.isCorrection = isCorrection
        guard let encoded = encodeNewYear(clip) else { return }
        let sent = await sendNewYear(encoded)
        guard newYearTest == nil else { newYearClip = nil; return }
        if sent {
            clip.landedAt = Date()
            clip.uploadSeconds = Date().timeIntervalSince(uploading)
            newYearClip = clip
        } else {
            newYearClip = nil
        }
        showNewYearPreview(clip)
    }

    private func showNewYearPreview(_ clip: NewYearClip) {
        preview = NewYearRenderer.clip(clip)
        previewStartedAt = clip.start
    }

    /// Fits a clip to the panel's limit by moving the ball less smoothly,
    /// before giving up colours.
    private func encodeNewYear(_ clip: NewYearClip) -> GIFBudget.Result? {
        let limit = settings.gifByteLimit
        for fps in [5, 4, 2] {
            let anim = NewYearRenderer.clip(clip, fps: fps).mergingDuplicateFrames()
            if let data = try? ImageCodec.encodeGIF(anim), data.count <= limit {
                return GIFBudget.Result(data: data, animation: anim, fits: true, changes: [])
            }
        }
        return try? GIFBudget.encode(NewYearRenderer.clip(clip, fps: 2), maxBytes: limit)
    }

    private func sendNewYear(_ encoded: GIFBudget.Result) async -> Bool {
        let began = Date()
        do {
            try await upload(encoded)
            secondsPerByte = Date().timeIntervalSince(began) / Double(max(1, encoded.data.count))
            return true
        } catch {
            lastError = "Upload failed: \(error.localizedDescription)"
            lastUploaded = nil
            return false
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
            newYearClip = nil
            newYearTest = nil
            return .released
        case .uploadDone:
            releasedToPhone = false
            releaseDeadline = nil
            newYearPinned = false
            chooseOverGames()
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
            if let id {
                newYearPinned = false
                phoneHoldUntil = nil
                skippedGameIDs.remove(id)
            }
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
