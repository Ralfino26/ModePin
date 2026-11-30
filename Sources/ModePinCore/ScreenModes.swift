import CoreGraphics

/// The macOS side of a display: whether it's set up, and its resolution.
public enum ScreenModes {
    /// Whether macOS has finished setting up the display that `edid` belongs
    /// to: online, active, awake and not mirrored. While macOS asks whether to
    /// mirror or extend a newly connected display, it mirrors it, and an
    /// override applied then makes macOS ask again and forget the answer.
    public static func isSettled(_ edid: EDID) -> Bool {
        display(for: edid).map(isSettled) ?? false
    }

    /// Switches to the 1× (non-HiDPI) version of `mode`. Returns false while
    /// the display isn't ready or doesn't list the mode yet.
    public static func select(_ mode: DisplayMode, on edid: EDID) -> Bool {
        guard let display = display(for: edid), isSettled(display) else { return false }
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let matching = (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []).filter {
            $0.pixelWidth == mode.width && $0.pixelHeight == mode.height && $0.width == mode.width
                && Int($0.refreshRate.rounded()) == mode.refresh && $0.isUsableForDesktopGUI()
        }
        guard let target = matching.first else { return false }
        if let current = CGDisplayCopyDisplayMode(display), matching.contains(where: { $0.ioDisplayModeID == current.ioDisplayModeID }) {
            return true
        }

        var config: CGDisplayConfigRef?
        var result = CGBeginDisplayConfiguration(&config)
        if result == .success { result = CGConfigureDisplayWithDisplayMode(config, display, target, nil) }
        if result == .success { result = CGCompleteDisplayConfiguration(config, .permanently) } else { CGCancelDisplayConfiguration(config) }
        log(result == .success ? "\(edid.name): switched to \(mode)" : "\(edid.name): switching to \(mode) failed (CGError \(result.rawValue))")
        return true
    }

    /// What isSettled looks at, for the log.
    public static func state(of edid: EDID) -> String {
        guard let display = display(for: edid) else { return "offline" }
        return "active \(CGDisplayIsActive(display)), asleep \(CGDisplayIsAsleep(display)), mirrored \(CGDisplayIsInMirrorSet(display))"
    }

    private static func isSettled(_ display: CGDirectDisplayID) -> Bool {
        CGDisplayIsActive(display) != 0 && CGDisplayIsAsleep(display) == 0 && CGDisplayIsInMirrorSet(display) == 0
    }

    /// macOS takes vendor, model and serial from the EDID.
    private static func display(for edid: EDID) -> CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first {
            CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) == edid.vendorNumber
                && CGDisplayModelNumber($0) == edid.productNumber && CGDisplaySerialNumber($0) == edid.serialNumber
        }
    }
}
