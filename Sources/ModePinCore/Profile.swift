import Foundation

/// The added modes for one display on one connection.
///
/// Tied to the exact EDID the display reports there, not just to the monitor
/// model: the same monitor reports a different EDID through a dock than on a
/// direct HDMI 2.1 port, and an override built for the dock must never
/// replace the richer direct-connection EDID.
public struct Profile: Codable, Equatable {
    public var originalEDID: EDID
    /// The first one is selected after the override is applied.
    public var modes: [DisplayMode]

    public init(originalEDID: EDID, modes: [DisplayMode]) {
        self.originalEDID = originalEDID
        self.modes = modes
    }

    public var customEDID: EDID? { try? originalEDID.adding(modes) }

    /// True for the display's own EDID and for any override built from it,
    /// including one from before the mode list last changed.
    public func matches(_ edid: EDID) -> Bool {
        edid == originalEDID || edid.removingAddedModes == originalEDID
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ModePin/profiles.json")

    public static func load() -> [Profile] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try JSONDecoder().decode([Profile].self, from: data)
        } catch {
            log("Couldn't read \(url.path): \(error)")
            return []
        }
    }

    public static func save(_ profiles: [Profile]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(profiles).write(to: url, options: .atomic)
    }
}
