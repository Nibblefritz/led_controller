import Combine
import Foundation
import PanelKit

/// Sends things from the phone straight to the panel over Bluetooth,
/// taking turns with the Mac: the Mac lets go, the phone uploads, then the
/// Mac takes the panel back and keeps the upload on screen for the hold time.
@MainActor
final class PhoneSender: ObservableObject {
    let link = PanelLink()
    let remote = RemoteClient()
    let library = MediaLibrary()

    @Published private(set) var step: String?
    @Published private(set) var lastResult: String?
    @Published private(set) var isSending = false

    var gifLimit: Int { remote.lastStatus?.gifByteLimit ?? 200 * 1024 }

    private var forwarders: Set<AnyCancellable> = []

    init() {
        // Views watch the sender; pass along changes from the parts it owns.
        link.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwarders)
        remote.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwarders)
        library.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwarders)
    }

    func start() {
        remote.startBrowsing()
        Task { await remote.refreshStatus() }
    }

    func send(_ anim: PixelAnimation) async {
        guard !isSending else { return }
        isSending = true
        defer { isSending = false; step = nil }
        do {
            let encoded = try GIFBudget.encode(anim, maxBytes: gifLimit)
            guard encoded.fits else {
                lastResult = "Too big for the panel even after shrinking. Try a shorter GIF."
                return
            }
            try await sendEncoded(encoded)
            lastResult = "Sent" + (encoded.changes.isEmpty ? "." : " (\(encoded.changes.joined(separator: ", ")).")
        } catch {
            lastResult = "Didn't send: \(error.localizedDescription)"
        }
    }

    private func sendEncoded(_ encoded: GIFBudget.Result) async throws {
        var macHandedOver = false
        if remote.isMacAvailable {
            step = "Asking the Mac to let go of the panel…"
            if case .released? = try? await remote.request(.requestRelease, timeout: 8) {
                macHandedOver = true
                // Let the Mac's Bluetooth link finish closing.
                try await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        do {
            step = "Connecting to the panel…"
            try await link.connectAutomatically(timeout: 15)
            step = "Uploading…"
            try await link.upload(encoded)
            await link.disconnect()
            if macHandedOver {
                step = "Handing the panel back to the Mac…"
                _ = try? await remote.request(.uploadDone)
            }
        } catch {
            await link.disconnect()
            if macHandedOver { _ = try? await remote.request(.resumeSchedule) }
            throw error
        }
    }

    func resumeSchedule() async {
        if case .status? = try? await remote.request(.resumeSchedule) {
            lastResult = "The Mac is back on its schedule."
        } else {
            lastResult = "Couldn't reach the Mac."
        }
    }

    func pickGame(_ game: Game?) async -> Bool {
        guard remote.isMacAvailable else { return false }
        if case .status? = try? await remote.request(.pickGame(game?.id)) { return true }
        return false
    }

    /// Switches the Mac's idle rotation to another of its saved playlists.
    func playPlaylist(_ id: UUID) async {
        switch try? await remote.request(.playPlaylist(id)) {
        case .status?: lastResult = nil
        case .failure(let why)?: lastResult = why
        default: lastResult = "Couldn't reach the Mac."
        }
        await remote.refreshStatus()
    }

    /// Copies a picture to the Mac's library. Whether it joins the idle
    /// rotation is switched on the Mac.
    func saveToMac(name: String, anim: PixelAnimation) async {
        do {
            let encoded = try GIFBudget.encode(anim, maxBytes: gifLimit)
            let reply = try await remote.request(.saveToMac(name: name, data: encoded.data, isAnimated: !encoded.animation.isStill), timeout: 20)
            lastResult = reply == .ok ? "Saved on the Mac. Switch it on there to add it to the rotation." : "The Mac couldn't save it."
        } catch {
            lastResult = "Couldn't reach the Mac: \(error.localizedDescription)"
        }
    }
}
