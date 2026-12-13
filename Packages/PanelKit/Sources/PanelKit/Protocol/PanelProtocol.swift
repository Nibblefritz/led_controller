import Foundation

/// Byte-level encoding of the iPixel Color Bluetooth protocol.
///
/// The command layouts come from the MIT-licensed `pypixelcolor` project
/// (https://github.com/lucagoc/pypixelcolor), which reverse-engineered the
/// official app. Every command is a little-endian length-prefixed frame
/// written to characteristic FA02; the panel acknowledges on FA03.
public enum PanelProtocol {
    public static let writeCharacteristic = "FA02"
    public static let notifyCharacteristic = "FA03"

    /// BLE writes are split into chunks of this many bytes.
    public static let chunkSize = 244
    /// Image payloads are split into windows of this many bytes; the panel
    /// acknowledges each window.
    public static let windowSize = 12 * 1024

    // MARK: Simple commands

    /// Asks for device info and sets the clock at the same time.
    public static func deviceInfoRequest(date: Date = Date(), calendar: Calendar = .current) -> Data {
        let c = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Data([8, 0, 1, 0x80, UInt8(c.hour ?? 0), UInt8(c.minute ?? 0), UInt8(c.second ?? 0), 0])
    }

    public static func power(on: Bool) -> Data {
        Data([5, 0, 7, 1, on ? 1 : 0])
    }

    /// Brightness from 0 to 100.
    public static func brightness(_ level: Int) -> Data {
        Data([5, 0, 4, 0x80, UInt8(max(0, min(100, level)))])
    }

    public static func showSlot(_ slot: Int) -> Data {
        Data([7, 0, 8, 0x80, 1, 0, UInt8(clamping: slot)])
    }

    public static func deleteSlot(_ slot: Int) -> Data {
        Data([7, 0, 2, 1, 1, 0, UInt8(clamping: slot)])
    }

    /// "DIY" mode lets single pixels be drawn live with `pixel(...)`.
    public static func diyMode(_ enabled: Bool) -> Data {
        Data([5, 0, 4, 1, enabled ? 1 : 0])
    }

    public static func pixel(x: Int, y: Int, color: RGB) -> Data {
        Data([10, 0, 5, 1, 0, color.r, color.g, color.b, UInt8(clamping: x), UInt8(clamping: y)])
    }

    // MARK: Image upload

    public enum ImageKind {
        case png
        case gif
    }

    /// Splits an encoded PNG or GIF into acknowledged windows.
    /// - Parameter saveSlot: 0 shows the image without saving it; 1 or more
    ///   stores it in that slot on the panel.
    public static func imageWindows(_ file: Data, kind: ImageKind, saveSlot: Int = 0) -> [Data] {
        let bytes = [UInt8](file)
        let size = UInt32(bytes.count).littleEndianBytes
        let crc = CRC32.checksum(bytes).littleEndianBytes
        var windows: [Data] = []
        var position = 0
        var index = 0
        while position < bytes.count {
            let end = min(position + windowSize, bytes.count)
            let option: UInt8 = index == 0 ? 0x00 : 0x02
            var frame: [UInt8]
            switch kind {
            case .gif:
                frame = [0x03, 0x00, option] + size + crc + [0x02, UInt8(clamping: saveSlot)]
            case .png:
                frame = [0x02, 0x00, option] + size + crc + [0x00, UInt8(clamping: saveSlot)]
            }
            frame += bytes[position..<end]
            let length = UInt16(2 + frame.count).littleEndianBytes
            windows.append(Data(length + frame))
            position = end
            index += 1
        }
        return windows
    }

    /// Splits one window into BLE-sized writes.
    public static func chunks(of window: Data, size: Int = chunkSize) -> [Data] {
        stride(from: 0, to: window.count, by: size).map { start in
            window.subdata(in: start..<min(start + size, window.count))
        }
    }

    // MARK: Notifications

    public enum Ack: Equatable {
        case window
        case complete
        case other
    }

    public static func parseAck(_ data: Data) -> Ack {
        let b = [UInt8](data)
        guard b.count >= 5, b[0] == 0x05 else { return .other }
        switch b[4] {
        case 0, 1: return .window
        case 3: return .complete
        default: return .other
        }
    }
}

/// What the panel reports about itself after `deviceInfoRequest`.
public struct PanelDeviceInfo: Equatable, Sendable {
    public var deviceType: UInt8
    public var width: Int
    public var height: Int

    static let sizes: [UInt8: (Int, Int)] = [
        128: (64, 64), 129: (32, 32), 130: (32, 16), 131: (64, 16), 132: (96, 16),
        133: (64, 20), 134: (128, 32), 135: (144, 16), 136: (192, 16), 137: (48, 24),
        138: (64, 32), 139: (96, 32), 140: (128, 32), 141: (96, 32), 142: (160, 32),
        143: (192, 32), 144: (256, 32), 145: (320, 32), 146: (384, 32), 147: (448, 32),
    ]

    public init?(response: Data) {
        let b = [UInt8](response)
        guard b.count >= 5 else { return nil }
        deviceType = b[4]
        let size = Self.sizes[b[4]] ?? (32, 32)
        width = size.0
        height = size.1
    }
}

extension FixedWidthInteger {
    var littleEndianBytes: [UInt8] {
        withUnsafeBytes(of: self.littleEndian) { Array($0) }
    }
}
