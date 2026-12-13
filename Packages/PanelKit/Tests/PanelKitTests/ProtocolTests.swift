import XCTest
@testable import PanelKit

final class ProtocolTests: XCTestCase {
    func testCRC32MatchesZlib() {
        XCTAssertEqual(CRC32.checksum(Array("123456789".utf8)), 0xCBF4_3926)
    }

    func testSimpleCommands() {
        XCTAssertEqual([UInt8](PanelProtocol.power(on: true)), [5, 0, 7, 1, 1])
        XCTAssertEqual([UInt8](PanelProtocol.power(on: false)), [5, 0, 7, 1, 0])
        XCTAssertEqual([UInt8](PanelProtocol.brightness(55)), [5, 0, 4, 0x80, 55])
        XCTAssertEqual([UInt8](PanelProtocol.brightness(400)), [5, 0, 4, 0x80, 100])
        XCTAssertEqual([UInt8](PanelProtocol.showSlot(3)), [7, 0, 8, 0x80, 1, 0, 3])
        XCTAssertEqual([UInt8](PanelProtocol.pixel(x: 4, y: 9, color: RGB(1, 2, 3))), [10, 0, 5, 1, 0, 1, 2, 3, 4, 9])
    }

    /// 15,360 bytes split into a 12 KB window and a 3 KB window, framed the
    /// same way pypixelcolor's `_build_send_plan` frames a GIF.
    func testGIFWindows() {
        let data = Data((0..<60).flatMap { _ in (0..<256).map { UInt8($0) } })
        let windows = PanelProtocol.imageWindows(data, kind: .gif)
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(Array(windows[0].prefix(15)), [0x0F, 0x30, 0x03, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x00, 0x33, 0x70, 0x31, 0x3E, 0x02, 0x00])
        XCTAssertEqual(windows[0].count, 2 + 13 + 12288)
        XCTAssertEqual(Array(windows[1].prefix(15)), [0x0F, 0x0C, 0x03, 0x00, 0x02, 0x00, 0x3C, 0x00, 0x00, 0x33, 0x70, 0x31, 0x3E, 0x02, 0x00])
        XCTAssertEqual(windows[1].count, 2 + 13 + 3072)
    }

    func testPNGHeaderAndSlot() {
        let w = PanelProtocol.imageWindows(Data([1, 2, 3]), kind: .png, saveSlot: 2)
        XCTAssertEqual(Array(w[0].prefix(15)), [18, 0, 0x02, 0x00, 0x00, 3, 0, 0, 0] + CRC32.checksum([1, 2, 3]).littleEndianBytes + [0x00, 2])
    }

    func testChunking() {
        let chunks = PanelProtocol.chunks(of: Data(count: 600))
        XCTAssertEqual(chunks.map(\.count), [244, 244, 112])
    }

    func testAcks() {
        XCTAssertEqual(PanelProtocol.parseAck(Data([5, 0, 0, 0, 1])), .window)
        XCTAssertEqual(PanelProtocol.parseAck(Data([5, 0, 0, 0, 3])), .complete)
        XCTAssertEqual(PanelProtocol.parseAck(Data([4, 0, 0, 0, 3])), .other)
    }

    func testDeviceInfo() {
        let info = PanelDeviceInfo(response: Data([0, 0, 0, 0, 129, 0]))
        XCTAssertEqual(info?.width, 32)
        XCTAssertEqual(info?.height, 32)
    }
}
