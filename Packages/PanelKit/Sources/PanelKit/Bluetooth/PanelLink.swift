import CoreBluetooth
import Foundation

public struct DiscoveredPanel: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
}

public enum PanelLinkError: Error, LocalizedError {
    case bluetoothUnavailable(String)
    case notConnected
    case notFound
    case characteristicsMissing
    case timeout(String)
    case disconnected

    public var errorDescription: String? {
        switch self {
        case .bluetoothUnavailable(let why): return "Bluetooth isn't available: \(why)."
        case .notConnected: return "Not connected to the panel."
        case .notFound: return "The panel wasn't found. Is it on and nearby?"
        case .characteristicsMissing: return "This device doesn't look like an iPixel panel."
        case .timeout(let what): return "The panel didn't answer (\(what))."
        case .disconnected: return "The panel disconnected."
        }
    }
}

/// One Bluetooth connection to an iPixel panel, on iPhone or Mac.
///
/// Everything runs on the main actor; CoreBluetooth calls back on the main
/// queue and continuations bridge it to async/await.
@MainActor
public final class PanelLink: NSObject, ObservableObject {
    public enum State: Equatable {
        case off
        case idle
        case scanning
        case connecting
        case connected
    }

    @Published public private(set) var state: State = .off
    @Published public private(set) var discovered: [DiscoveredPanel] = []
    @Published public private(set) var deviceInfo: PanelDeviceInfo?
    @Published public private(set) var connectedName: String?
    /// Upload progress from 0 to 1 while an upload runs.
    @Published public private(set) var uploadProgress: Double?

    /// Remembered so the app reconnects to the same panel.
    public var rememberedPanelID: UUID? {
        get { UserDefaults.standard.string(forKey: "PanelLink.rememberedID").flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "PanelLink.rememberedID") }
    }

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?

    private var poweredOnWaiters: [CheckedContinuation<Void, Error>] = []
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var discoverContinuation: CheckedContinuation<Void, Error>?
    private var writeContinuation: CheckedContinuation<Void, Error>?
    private var notifyWaiter: ((Data) -> Bool)?
    private var notifyContinuation: CheckedContinuation<Data, Error>?
    private var busy = false
    private var connectAttempt: Task<Void, Error>?

    /// Called when the panel drops the connection unexpectedly.
    public var onUnexpectedDisconnect: (() -> Void)?

    public override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: Scanning

    public func startScan() {
        guard central.state == .poweredOn else { return }
        // Keep the list if a scan is already running (yours or the app's).
        if state != .scanning { discovered = [] }
        // Looking for other panels must not make a live link look dropped.
        if state == .idle { state = .scanning }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    public func stopScan() {
        central.stopScan()
        if state == .scanning { state = .idle }
    }

    // MARK: Connecting

    /// Connects to the remembered panel, scanning for any iPixel panel if
    /// none is remembered or it can't be found.
    public func connectAutomatically(timeout: TimeInterval = 12) async throws {
        try await oneConnectAtATime {
            try await self.waitForPoweredOn()
            if self.state == .connected { return }
            if let id = self.rememberedPanelID, let known = self.central.retrievePeripherals(withIdentifiers: [id]).first {
                self.peripherals[id] = known
                do {
                    try await self.performConnect(id: id, timeout: timeout)
                    return
                } catch {
                    // Fall through to scanning.
                }
            }
            self.startScan()
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let match = self.discovered.first(where: { $0.id == self.rememberedPanelID }) ?? self.discovered.first {
                    self.stopScan()
                    try await self.performConnect(id: match.id, timeout: timeout)
                    return
                }
                try await Task.sleep(nanoseconds: 300_000_000)
            }
            self.stopScan()
            throw PanelLinkError.notFound
        }
    }

    public func connect(id: UUID, timeout: TimeInterval = 12) async throws {
        try await oneConnectAtATime {
            if self.state == .connected {
                if self.peripheral?.identifier == id { return }
                await self.disconnect()
            }
            try await self.performConnect(id: id, timeout: timeout)
        }
    }

    /// Connection attempts must not overlap: a second one would take over the
    /// first one's peripheral and continuations, and its failure would tear
    /// down a link that had just come up. Later callers wait their turn.
    private func oneConnectAtATime(_ body: @escaping @MainActor () async throws -> Void) async throws {
        while let running = connectAttempt { _ = try? await running.value }
        let attempt = Task { @MainActor in
            defer { self.connectAttempt = nil }
            try await body()
        }
        connectAttempt = attempt
        try await attempt.value
    }

    private func performConnect(id: UUID, timeout: TimeInterval) async throws {
        try await waitForPoweredOn()
        guard let p = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first else {
            throw PanelLinkError.notFound
        }
        stopScan()
        peripheral = p
        p.delegate = self
        state = .connecting
        do {
            try await withTimeout(timeout, "connect") {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    self.connectContinuation = c
                    self.central.connect(p, options: nil)
                }
            }
            try await withTimeout(timeout, "discover") {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    self.discoverContinuation = c
                    p.discoverServices(nil)
                }
            }
            state = .connected
            connectedName = p.name
            rememberedPanelID = id
        } catch {
            cleanUp()
            central.cancelPeripheralConnection(p)
            throw error
        }
        // Size info is nice to have; a panel that doesn't answer is still usable.
        if let info = try? await request(PanelProtocol.deviceInfoRequest(), timeout: 4) {
            deviceInfo = PanelDeviceInfo(response: info)
        }
    }

    public func disconnect() async {
        guard let p = peripheral else { return }
        let wasExpected = onUnexpectedDisconnect
        onUnexpectedDisconnect = nil
        central.cancelPeripheralConnection(p)
        // Give CoreBluetooth a moment to tear the link down before another device connects.
        for _ in 0..<20 where state != .idle {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        cleanUp()
        onUnexpectedDisconnect = wasExpected
    }

    // MARK: Commands

    /// Sends a short command that the panel doesn't acknowledge.
    public func send(_ command: Data) async throws {
        try await exclusive {
            for chunk in PanelProtocol.chunks(of: command) { try await write(chunk) }
        }
    }

    /// Sends a command and returns the panel's reply.
    public func request(_ command: Data, timeout: TimeInterval = 4) async throws -> Data {
        try await exclusive {
            try await withTimeout(timeout, "reply") {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
                    self.notifyWaiter = { _ in true }
                    self.notifyContinuation = c
                    Task { @MainActor in
                        do {
                            for chunk in PanelProtocol.chunks(of: command) { try await self.write(chunk) }
                        } catch {
                            self.finishNotify(.failure(error))
                        }
                    }
                }
            }
        }
    }

    public func setPower(_ on: Bool) async throws { try await send(PanelProtocol.power(on: on)) }
    public func setBrightness(_ level: Int) async throws { try await send(PanelProtocol.brightness(level)) }

    /// Uploads a PNG (still) or GIF (animation) and shows it right away.
    /// Each 12 KB window must be acknowledged before the next is sent.
    public func upload(_ file: Data, kind: PanelProtocol.ImageKind, saveSlot: Int = 0) async throws {
        let windows = PanelProtocol.imageWindows(file, kind: kind, saveSlot: saveSlot)
        try await exclusive {
            defer { self.uploadProgress = nil }
            self.uploadProgress = 0
            let sent = Counter()
            for window in windows {
                _ = try await withTimeout(8, "upload acknowledgement") {
                    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
                        self.notifyWaiter = { data in
                            let ack = PanelProtocol.parseAck(data)
                            return ack == .window || ack == .complete
                        }
                        self.notifyContinuation = c
                        Task { @MainActor in
                            do {
                                for chunk in PanelProtocol.chunks(of: window) {
                                    try await self.write(chunk)
                                    sent.value += chunk.count
                                    self.uploadProgress = Double(sent.value) / Double(max(1, file.count))
                                }
                            } catch {
                                self.finishNotify(.failure(error))
                            }
                        }
                    }
                }
            }
        }
    }

    /// Uploads a rendered animation (PNG if it has one frame).
    public func upload(_ encoded: GIFBudget.Result) async throws {
        try await upload(encoded.data, kind: encoded.animation.isStill ? .png : .gif)
    }

    // MARK: Internals

    private func exclusive<T>(_ body: () async throws -> T) async throws -> T {
        guard state == .connected, peripheral != nil, writeChar != nil else { throw PanelLinkError.notConnected }
        while busy { try await Task.sleep(nanoseconds: 20_000_000) }
        busy = true
        defer { busy = false }
        return try await body()
    }

    private func write(_ chunk: Data) async throws {
        guard let p = peripheral, let ch = writeChar else { throw PanelLinkError.notConnected }
        try await withTimeout(5, "write") {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                self.writeContinuation = c
                p.writeValue(chunk, for: ch, type: .withResponse)
            }
        }
    }

    private func finishNotify(_ result: Result<Data, Error>) {
        guard let c = notifyContinuation else { return }
        notifyContinuation = nil
        notifyWaiter = nil
        c.resume(with: result)
    }

    private func waitForPoweredOn() async throws {
        switch central.state {
        case .poweredOn: return
        case .unauthorized: throw PanelLinkError.bluetoothUnavailable("permission was denied in Settings")
        case .unsupported: throw PanelLinkError.bluetoothUnavailable("this device has no Bluetooth LE")
        case .poweredOff: throw PanelLinkError.bluetoothUnavailable("Bluetooth is turned off")
        default:
            try await withTimeout(5, "Bluetooth start-up") {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    self.poweredOnWaiters.append(c)
                }
            }
        }
    }

    private func cleanUp() {
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        deviceInfo = nil
        connectedName = nil
        if central.state == .poweredOn { state = .idle }
        let err = PanelLinkError.disconnected
        connectContinuation?.resume(throwing: err); connectContinuation = nil
        discoverContinuation?.resume(throwing: err); discoverContinuation = nil
        writeContinuation?.resume(throwing: err); writeContinuation = nil
        finishNotify(.failure(err))
    }

    /// Runs `body`, failing with `.timeout` if it takes too long. On timeout
    /// any pending continuation is failed so `body` returns.
    private func withTimeout<T>(_ seconds: TimeInterval, _ what: String, _ body: @escaping () async throws -> T) async throws -> T {
        let finished = Flag()
        let timer = Task { @MainActor in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !finished.value else { return }
            let err = PanelLinkError.timeout(what)
            self.connectContinuation?.resume(throwing: err); self.connectContinuation = nil
            self.discoverContinuation?.resume(throwing: err); self.discoverContinuation = nil
            self.writeContinuation?.resume(throwing: err); self.writeContinuation = nil
            self.finishNotify(.failure(err))
            let waiters = self.poweredOnWaiters
            self.poweredOnWaiters = []
            waiters.forEach { $0.resume(throwing: err) }
        }
        defer {
            finished.value = true
            timer.cancel()
        }
        return try await body()
    }
}

extension PanelLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                if state == .off { state = .idle }
                let waiters = poweredOnWaiters
                poweredOnWaiters = []
                waiters.forEach { $0.resume() }
            default:
                state = .off
                cleanUp()
            }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
            // iPixel panels advertise names like "LED_BLE_1A2B3C".
            guard name.uppercased().contains("LED") else { return }
            peripherals[peripheral.identifier] = peripheral
            let entry = DiscoveredPanel(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
            if let i = discovered.firstIndex(where: { $0.id == entry.id }) {
                discovered[i] = entry
            } else {
                discovered.append(entry)
            }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard peripheral == self.peripheral else { return }
            connectContinuation?.resume()
            connectContinuation = nil
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral == self.peripheral else { return }
            connectContinuation?.resume(throwing: error ?? PanelLinkError.notFound)
            connectContinuation = nil
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            // A late callback for a link already given up on must not tear
            // down the one that replaced it.
            guard peripheral == self.peripheral else { return }
            let wasConnected = state == .connected
            cleanUp()
            if wasConnected { onUnexpectedDisconnect?() }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral == self.peripheral else { return }
            if let error {
                discoverContinuation?.resume(throwing: error)
                discoverContinuation = nil
                return
            }
            for s in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: s) }
            if (peripheral.services ?? []).isEmpty {
                discoverContinuation?.resume(throwing: PanelLinkError.characteristicsMissing)
                discoverContinuation = nil
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral == self.peripheral else { return }
            for ch in service.characteristics ?? [] {
                if ch.uuid == CBUUID(string: PanelProtocol.writeCharacteristic) { writeChar = ch }
                if ch.uuid == CBUUID(string: PanelProtocol.notifyCharacteristic) {
                    notifyChar = ch
                    peripheral.setNotifyValue(true, for: ch)
                }
            }
            let allDone = (peripheral.services ?? []).allSatisfy { $0.characteristics != nil }
            if writeChar != nil && notifyChar != nil {
                discoverContinuation?.resume()
                discoverContinuation = nil
            } else if allDone {
                discoverContinuation?.resume(throwing: PanelLinkError.characteristicsMissing)
                discoverContinuation = nil
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral == self.peripheral else { return }
            if let error {
                writeContinuation?.resume(throwing: error)
            } else {
                writeContinuation?.resume()
            }
            writeContinuation = nil
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral == self.peripheral else { return }
            guard let data = characteristic.value, let waiter = notifyWaiter else { return }
            if waiter(data) { finishNotify(.success(data)) }
        }
    }
}

@MainActor private final class Flag {
    var value = false
}

@MainActor private final class Counter {
    var value = 0
}
