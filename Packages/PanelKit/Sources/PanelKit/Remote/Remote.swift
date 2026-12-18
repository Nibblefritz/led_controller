import Foundation
import Network

/// The iPhone and the Mac talk over the home Wi-Fi, found with Bonjour.
public enum RemoteService {
    public static let type = "_ledpanel._tcp"
}

public struct RemoteStatus: Codable, Equatable, Sendable {
    public var reason: String
    public var panelConnected: Bool
    public var pickedGameID: String?
    public var holdUntil: Date?
    public var nightModeActive: Bool
    /// Uploads bigger than this get shrunk; measured on the Mac.
    public var gifByteLimit: Int
    /// The Mac's saved playlists, so the phone can switch between them.
    /// Optional so an older Mac's status still reads.
    public var playlists: [PlaylistSummary]?
    public var activePlaylistID: UUID?

    public init(reason: String, panelConnected: Bool, pickedGameID: String?, holdUntil: Date?, nightModeActive: Bool, gifByteLimit: Int,
                playlists: [PlaylistSummary]? = nil, activePlaylistID: UUID? = nil) {
        self.reason = reason
        self.panelConnected = panelConnected
        self.pickedGameID = pickedGameID
        self.holdUntil = holdUntil
        self.nightModeActive = nightModeActive
        self.gifByteLimit = gifByteLimit
        self.playlists = playlists
        self.activePlaylistID = activePlaylistID
    }
}

public struct PlaylistSummary: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var itemCount: Int

    public init(_ p: Playlist) {
        id = p.id
        name = p.name
        itemCount = p.items.count
    }
}

public enum RemoteMessage: Codable, Equatable, Sendable {
    /// Phone → Mac: let go of the panel so the phone can connect.
    case requestRelease
    /// Mac → phone: the panel is free.
    case released
    /// Phone → Mac: upload finished; hold it on screen for the usual time.
    case uploadDone
    /// Phone → Mac: end the hold and go back to the schedule.
    case resumeSchedule
    /// Phone → Mac: show this game (nil clears the pick).
    case pickGame(String?)
    /// Phone → Mac: switch the idle rotation to this saved playlist.
    case playPlaylist(UUID)
    /// Phone → Mac: save a converted picture in the Mac's library. It joins
    /// the idle rotation only when switched on there.
    case saveToMac(name: String, data: Data, isAnimated: Bool)
    case getStatus
    case status(RemoteStatus)
    case ok
    case failure(String)
}

enum RemoteFraming {
    static func encode(_ m: RemoteMessage) throws -> Data {
        let body = try JSONEncoder().encode(m)
        var len = UInt32(body.count).bigEndian
        return Data(bytes: &len, count: 4) + body
    }

    /// Reads one length-prefixed message.
    static func receive(on c: NWConnection) async throws -> RemoteMessage {
        let header = try await read(c, 4)
        let n = header.reduce(0) { ($0 << 8) | Int($1) }
        guard n > 0, n < 32 * 1024 * 1024 else { throw RemoteError.badMessage }
        let body = try await read(c, n)
        return try JSONDecoder().decode(RemoteMessage.self, from: body)
    }

    static func read(_ c: NWConnection, _ n: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            c.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, done, error in
                if let error { cont.resume(throwing: error) }
                else if let data, data.count == n { cont.resume(returning: data) }
                else if done { cont.resume(throwing: RemoteError.closed) }
                else { cont.resume(throwing: RemoteError.badMessage) }
            }
        }
    }

    static func send(_ m: RemoteMessage, on c: NWConnection) async throws {
        let data = try encode(m)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            c.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }
}

public enum RemoteError: Error, LocalizedError {
    case closed, badMessage, noMac, timeout

    public var errorDescription: String? {
        switch self {
        case .closed: return "The Mac closed the connection."
        case .badMessage: return "Got a message that couldn't be read."
        case .noMac: return "No Mac found on this Wi-Fi."
        case .timeout: return "The Mac didn't answer."
        }
    }
}

// MARK: Mac side

/// Advertises the Mac on the local network and answers the phone.
public final class RemoteServer: @unchecked Sendable {
    public typealias Handler = @Sendable (RemoteMessage) async -> RemoteMessage
    private var listener: NWListener?
    private let handler: Handler
    private let queue = DispatchQueue(label: "RemoteServer")

    public init(handler: @escaping Handler) {
        self.handler = handler
    }

    public func start(name: String) throws {
        let l = try NWListener(using: .tcp)
        l.service = NWListener.Service(name: name, type: RemoteService.type)
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.stateUpdateHandler = { state in
            if case .failed = state { l.cancel() }
        }
        l.start(queue: queue)
        listener = l
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        let handler = self.handler
        Task {
            do {
                while true {
                    let m = try await RemoteFraming.receive(on: c)
                    let reply = await handler(m)
                    try await RemoteFraming.send(reply, on: c)
                }
            } catch {
                c.cancel()
            }
        }
    }
}

// MARK: Phone side

/// Finds the Mac with Bonjour and sends it requests, one at a time.
@MainActor
public final class RemoteClient: ObservableObject {
    @Published public private(set) var macName: String?
    @Published public private(set) var lastStatus: RemoteStatus?

    private var browser: NWBrowser?
    private var endpoint: NWEndpoint?
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "RemoteClient")
    private var busy = false

    public init() {}

    public func startBrowsing() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: RemoteService.type, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let first = results.first
            Task { @MainActor in
                guard let self else { return }
                if let first, case let .service(name, _, _, _) = first.endpoint {
                    if self.endpoint != first.endpoint { self.dropConnection() }
                    self.endpoint = first.endpoint
                    self.macName = name
                } else if first == nil {
                    self.endpoint = nil
                    self.macName = nil
                    self.dropConnection()
                }
            }
        }
        b.start(queue: queue)
        browser = b
    }

    public var isMacAvailable: Bool { endpoint != nil }

    private func dropConnection() {
        connection?.cancel()
        connection = nil
    }

    private func ready() async throws -> NWConnection {
        if let c = connection, c.state == .ready { return c }
        guard let ep = endpoint else { throw RemoteError.noMac }
        let c = NWConnection(to: ep, using: .tcp)
        connection = c
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let resumed = ResumeOnce()
            c.stateUpdateHandler = { state in
                switch state {
                case .ready: if resumed.claim() { cont.resume() }
                case .failed(let e), .waiting(let e): if resumed.claim() { cont.resume(throwing: e) }
                case .cancelled: if resumed.claim() { cont.resume(throwing: RemoteError.closed) }
                default: break
                }
            }
            c.start(queue: queue)
        }
        return c
    }

    /// Sends one message and waits for the Mac's answer.
    public func request(_ m: RemoteMessage, timeout: TimeInterval = 10) async throws -> RemoteMessage {
        while busy { try await Task.sleep(nanoseconds: 30_000_000) }
        busy = true
        defer { busy = false }
        do {
            let c = try await ready()
            let reply = try await withThrowingTaskGroup(of: RemoteMessage.self) { group in
                group.addTask {
                    try await RemoteFraming.send(m, on: c)
                    return try await RemoteFraming.receive(on: c)
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    throw RemoteError.timeout
                }
                let first = try await group.next()!
                group.cancelAll()
                return first
            }
            if case .status(let s) = reply { lastStatus = s }
            return reply
        } catch {
            dropConnection()
            throw error
        }
    }

    @discardableResult
    public func refreshStatus() async -> RemoteStatus? {
        guard isMacAvailable else { return nil }
        if case .status(let s)? = try? await request(.getStatus, timeout: 4) { return s }
        return nil
    }
}

final class ResumeOnce: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
