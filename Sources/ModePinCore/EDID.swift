import Foundation

public struct ModePinError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// A display's EDID: a 128-byte base block followed by extension blocks.
public struct EDID: Hashable, Codable {
    public let bytes: [UInt8]

    /// Keeps only the blocks the base block declares; macOS sometimes reports trailing bytes.
    public init?(_ data: some Collection<UInt8>) {
        let raw = Array(data)
        guard raw.count >= 128, raw.starts(with: [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]) else { return nil }
        let size = 128 * (1 + Int(raw[126]))
        guard raw.count >= size else { return nil }
        bytes = Array(raw.prefix(size))
    }

    public var data: Data { Data(bytes) }

    /// The monitor name from the 0xFC display descriptor.
    public var name: String {
        for offset in stride(from: 54, through: 108, by: 18) where bytes[offset ..< offset + 4] == [0, 0, 0, 0xFC] {
            let text = bytes[offset + 5 ..< offset + 18].prefix { $0 != 0x0A && $0 != 0 }
            let name = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return name }
        }
        return "External Display"
    }

    // The identity macOS reports for the display (CGDisplayVendorNumber etc.).
    var vendorNumber: UInt32 { UInt32(bytes[8]) << 8 | UInt32(bytes[9]) }
    var productNumber: UInt32 { UInt32(bytes[10]) | UInt32(bytes[11]) << 8 }
    var serialNumber: UInt32 { UInt32(bytes[12]) | UInt32(bytes[13]) << 8 | UInt32(bytes[14]) << 16 | UInt32(bytes[15]) << 24 }

    // Stored as base64 data in profiles.json.
    public init(from decoder: Decoder) throws {
        guard let edid = EDID(try decoder.singleValueContainer().decode(Data.self)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an EDID"))
        }
        self = edid
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(data)
    }

    // MARK: Added modes

    /// This EDID with `modes` appended in a DisplayID 1.2 extension block.
    /// Classic EDID timings stop at 4095 pixels wide; DisplayID "Type I"
    /// timings don't, and macOS reads them alongside the original blocks.
    public func adding(_ modes: [DisplayMode]) throws -> EDID {
        // Five 20-byte timings fill one 128-byte block.
        guard (1...5).contains(modes.count) else { throw ModePinError("A display can have 1 to 5 added modes.") }
        guard bytes[126] < 254 else { throw ModePinError("This display's EDID can't be extended.") }

        var base = bytes
        base[126] += 1
        let timings = modes.flatMap(\.displayIDTiming)
        var section: [UInt8] = [0x12, UInt8(3 + timings.count), 0, 0, 0x03, 0, UInt8(timings.count)] + timings
        section.append(0 &- section.reduce(0, &+))
        let block = [0x70] + section + [UInt8](repeating: 0, count: 127 - section.count)
        return EDID(Self.checksummed(base + block))!
    }

    /// This EDID without a block added by `adding(_:)`, or nil if it has none.
    public var removingAddedModes: EDID? {
        guard bytes[126] > 0 else { return nil }
        let b = Array(bytes.suffix(128))
        // [tag, version, length, product type, ext count, block tag, block rev, block length, …]
        guard b[0] == 0x70, b[1] == 0x12, b[3] == 0, b[5] == 0x03, b[6] == 0,
              b[7] > 0, b[7] % 20 == 0, Int(b[2]) == 3 + Int(b[7]) else { return nil }
        var raw = Array(bytes.dropLast(128))
        raw[126] -= 1
        return EDID(Self.checksummed(raw))
    }

    /// Fixes the checksum byte of every block.
    static func checksummed(_ raw: [UInt8]) -> [UInt8] {
        var out = raw
        for start in stride(from: 0, to: out.count, by: 128) {
            out[start + 127] = 0 &- out[start ..< start + 127].reduce(0, &+)
        }
        return out
    }
}
