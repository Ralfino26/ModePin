import Foundation

/// A resolution and refresh rate, e.g. 5120×1440 @ 60 Hz.
public struct DisplayMode: Codable, Hashable, CustomStringConvertible {
    public var width: Int
    public var height: Int
    public var refresh: Int

    public init(width: Int, height: Int, refresh: Int) {
        self.width = width
        self.height = height
        self.refresh = refresh
    }

    /// Parses "5120x1440@60" (or "5120 × 1440 @ 60Hz").
    public init?(parsing text: String) {
        let n = text.split { !$0.isNumber }.compactMap { Int($0) }
        guard n.count == 3, (320...16384).contains(n[0]), (200...16384).contains(n[1]), (24...500).contains(n[2]) else { return nil }
        self.init(width: n[0], height: n[1], refresh: n[2])
    }

    public var description: String { "\(width)×\(height) @ \(refresh) Hz" }
}

/// Detailed video timing, in pixels and lines.
struct Timing {
    var hActive, hBlank, hFrontPorch, hSync: Int
    var vActive, vBlank, vFrontPorch, vSync: Int
    /// In units of 10 kHz, as DisplayID stores it.
    var pixelClock10kHz: Int
}

extension DisplayMode {
    /// VESA CVT 1.2 reduced-blanking (v1) timing: what monitors and macOS
    /// accept for modes without a predefined timing.
    var timing: Timing {
        let minVBlankMicroseconds = 460.0
        let vFrontPorch = 3, minVBackPorch = 6
        let hActive = width - width % 8, hBlank = 160

        // CVT encodes the aspect ratio in the vertical sync width.
        func near(_ w: Int, _ h: Int) -> Bool { abs(width * h - height * w) * 100 < height * w }
        let vSync = near(4, 3) ? 4 : near(16, 9) ? 5 : near(16, 10) ? 6 : near(5, 4) || near(15, 9) ? 7 : 10

        let hPeriodEstimate = (1_000_000 / Double(refresh) - minVBlankMicroseconds) / Double(height)
        let vBlank = max(Int(minVBlankMicroseconds / hPeriodEstimate) + 1, vFrontPorch + vSync + minVBackPorch)
        // The clock is rounded down to a 0.25 MHz step, as the standard does.
        let hz = Double(refresh) * Double((hActive + hBlank) * (height + vBlank))

        return Timing(hActive: hActive, hBlank: hBlank, hFrontPorch: 48, hSync: 32,
                      vActive: height, vBlank: vBlank, vFrontPorch: vFrontPorch, vSync: vSync,
                      pixelClock10kHz: Int(hz / 250_000) * 25)
    }

    /// DisplayID 1.x Type I detailed timing: 20 bytes, every field stored minus
    /// one, +hsync −vsync as CVT reduced blanking specifies.
    var displayIDTiming: [UInt8] {
        let t = timing
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        let clock = t.pixelClock10kHz - 1
        return [UInt8(clock & 0xFF), UInt8(clock >> 8 & 0xFF), UInt8(clock >> 16 & 0xFF), aspectCode]
            + le16(t.hActive - 1) + le16(t.hBlank - 1) + le16((t.hFrontPorch - 1) | 0x8000) + le16(t.hSync - 1)
            + le16(t.vActive - 1) + le16(t.vBlank - 1) + le16(t.vFrontPorch - 1) + le16(t.vSync - 1)
    }

    /// DisplayID aspect ratio code; 8 means "not one of the listed ratios".
    var aspectCode: UInt8 {
        let ratios: [(Int, Int, UInt8)] = [(1, 1, 0), (5, 4, 1), (4, 3, 2), (15, 9, 3), (16, 9, 4), (16, 10, 5), (64, 27, 6), (256, 135, 7)]
        return ratios.first { width * $0.1 == height * $0.0 }?.2 ?? 8
    }
}
