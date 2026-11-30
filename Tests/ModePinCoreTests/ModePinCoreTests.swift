import XCTest
@testable import ModePinCore

/// Samsung Odyssey G95NC through an HP Thunderbolt Dock G4's HDMI port
/// (serial numbers zeroed). The dock never offers 5120×1440.
let odysseyThroughDock = EDID(hexBytes("""
    00FFFFFFFFFFFF004C2DD0730000000005240103808C28782A4ED5AE4E45AA27
    0E505425CF00714F81C0810081809500A9C0B300D1C01A6800A0F0381F403020
    3A0078905100001A000000FD001E781EFF3C000A202020202020000000FC004F
    647973736579204739354E43000000FF00303030303030303030300A202001CF
    020357F0E2780247610010045F3F032309070783010000E2004FE305C0006B03
    0C0030009844280020016DD85DC4017880010000000000006D1A0000020F3078
    00048B067308E60605018B7300E30F0300E5018B849079565E00A0A0A0295030
    203500B9882100001A6FC200A0A0A0555030203500B9882100001A000000003D
    """))!

func hexBytes(_ hex: String) -> [UInt8] {
    let digits = Array(hex.filter(\.isHexDigit))
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! }
}

let ultrawide = DisplayMode(width: 5120, height: 1440, refresh: 60)

final class ModePinCoreTests: XCTestCase {
    func testParsesEDID() {
        XCTAssertEqual(odysseyThroughDock.name, "Odyssey G95NC")
        XCTAssertEqual(EDID(odysseyThroughDock.bytes + [UInt8](repeating: 0xAB, count: 128)), odysseyThroughDock, "ignores trailing bytes")
        XCTAssertNil(EDID([UInt8](repeating: 0, count: 128)))
    }

    func testParsesModes() {
        XCTAssertEqual(DisplayMode(parsing: "5120x1440@60"), ultrawide)
        XCTAssertEqual(DisplayMode(parsing: "5120 × 1440 @ 60Hz"), ultrawide)
        XCTAssertNil(DisplayMode(parsing: "5120x1440"))
        XCTAssertNil(DisplayMode(parsing: "0x0@60"))
    }

    /// Matches the VESA DMT reduced-blanking timings.
    func testReducedBlankingMatchesVESA() {
        for (mode, hTotal, vTotal, clock) in [(DisplayMode(width: 1920, height: 1080, refresh: 60), 2080, 1111, 13850),
                                              (DisplayMode(width: 2560, height: 1440, refresh: 60), 2720, 1481, 24150),
                                              (ultrawide, 5280, 1481, 46900)] {
            let t = mode.timing
            XCTAssertEqual(t.hActive + t.hBlank, hTotal)
            XCTAssertEqual(t.vActive + t.vBlank, vTotal)
            XCTAssertEqual(t.pixelClock10kHz, clock)
        }
    }

    func testAddsDisplayIDBlock() throws {
        let custom = try odysseyThroughDock.adding([ultrawide])
        XCTAssertEqual(custom.bytes.count, 384)
        XCTAssertEqual(Array(custom.bytes[0..<126]), Array(odysseyThroughDock.bytes[0..<126]))
        XCTAssertEqual(Array(custom.bytes[128..<256]), Array(odysseyThroughDock.bytes[128..<256]))
        for block in 0..<3 { XCTAssertEqual(custom.bytes[block * 128 ..< block * 128 + 128].reduce(0, &+), 0, "checksum") }

        // DisplayID 1.2, one Type I timing: 469.00 MHz, 32:9, 5120+160 × 1440+41, +hsync −vsync.
        XCTAssertEqual(Array(custom.bytes[256..<284]), [
            0x70, 0x12, 0x17, 0x00, 0x00, 0x03, 0x00, 0x14,
            0x33, 0xB7, 0x00, 0x08, 0xFF, 0x13, 0x9F, 0x00, 0x2F, 0x80, 0x1F, 0x00,
            0x9F, 0x05, 0x28, 0x00, 0x02, 0x00, 0x09, 0x00,
        ])
        XCTAssertEqual(custom.bytes[257...284].reduce(0, &+), 0, "DisplayID section checksum")
    }

    func testRemovesAddedModes() throws {
        let custom = try odysseyThroughDock.adding([ultrawide, DisplayMode(width: 3840, height: 1080, refresh: 120)])
        XCTAssertEqual(custom.removingAddedModes, odysseyThroughDock)
        XCTAssertNil(odysseyThroughDock.removingAddedModes)
        XCTAssertThrowsError(try odysseyThroughDock.adding([]))
        XCTAssertThrowsError(try odysseyThroughDock.adding((50..<56).map { DisplayMode(width: 5120, height: 1440, refresh: $0) }))
    }

    func testProfileMatchesOnlyItsOwnConnection() throws {
        let profile = Profile(originalEDID: odysseyThroughDock, modes: [ultrawide])
        XCTAssertTrue(profile.matches(odysseyThroughDock))
        XCTAssertTrue(profile.matches(try odysseyThroughDock.adding([DisplayMode(width: 3840, height: 1080, refresh: 120)])),
                      "an override from before the mode list changed")

        var direct = odysseyThroughDock.bytes
        direct[131] ^= 0x01  // same monitor, different CTA block (e.g. direct HDMI 2.1)
        XCTAssertFalse(profile.matches(EDID(EDID.checksummed(direct))!))
    }

    /// profiles.json written by 1.x still loads.
    func testReadsOldProfiles() throws {
        let old: [[String: Any]] = [[
            "id": UUID().uuidString, "name": "Odyssey G95NC", "enabled": true,
            "originalEDID": odysseyThroughDock.data.base64EncodedString(),
            "modes": [["width": 5120, "height": 1440, "refresh": 60]],
            "preferredMode": ["width": 5120, "height": 1440, "refresh": 60],
        ]]
        let profiles = try JSONDecoder().decode([Profile].self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(profiles, [Profile(originalEDID: odysseyThroughDock, modes: [ultrawide])])
        XCTAssertEqual(try JSONDecoder().decode([Profile].self, from: JSONEncoder().encode(profiles)), profiles)
    }
}
