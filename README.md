# ModePin

A small menu bar app for Apple Silicon Macs that adds display modes a connection doesn't offer, and keeps them there.

It was built for a Samsung Odyssey G95NC (57", 7680×2160) on an HP Thunderbolt Dock G4. Through the dock's HDMI port, macOS only offers 3840×1080, even though the link has the bandwidth for 5120×1440 at 60 Hz. ModePin adds 5120×1440 @ 60 Hz, and macOS switches to it.

## How it works

A display tells the Mac what it supports through its **EDID**. Through some docks, adapters and KVMs, that list is cut down. ModePin:

1. Reads the display's EDID on that connection.
2. Appends a DisplayID block with the modes you add, using standard VESA CVT reduced-blanking timings. A DisplayID block is needed because classic EDID timings stop at 4095 pixels wide.
3. Hands the result to macOS with the private `IOAVServiceSetVirtualEDIDMode` call. This is the only EDID override that works on Apple Silicon; override plists in `/Library/Displays` are ignored.

The override lasts until the display disconnects, so ModePin re-applies it whenever needed. It only does so once macOS has finished setting the display up: online, awake, not mirrored (which is how macOS keeps a new display while it asks whether to mirror or extend), and steady for 2 seconds. Applying earlier makes macOS start over and drop your answer. Nothing is touched while the screens are asleep or the Mac is in dark wake.


- **Display connected or reconnected** (IOKit notification, plus macOS screen changes)
- **Wake from sleep**, screen wake and fast user switching
- **Login**, through a LaunchAgent that also restarts ModePin if it crashes
- **Every 60 seconds** as a safety net. This only reads the EDID, so a display that is already correct never flickers.

A display that refuses the override three times is left alone until you reconnect it or choose **Re-apply Now**, so it never flickers in a loop.

After an apply, macOS often keeps the resolution it picked from the display's own EDID, so ModePin then switches to the **first mode you added**. It only does this right after applying; if you pick another resolution yourself, it's left alone until the next reconnect.

Settings are tied to the **exact EDID** of each connection, not only to the monitor model. When the same monitor is plugged straight into the Mac's HDMI 2.1 port, it reports a different EDID with its full 7680×2160, and ModePin leaves it alone.

## Install

Requires an Apple Silicon Mac with macOS 13 or later, and Xcode or the Command Line Tools.

```bash
scripts/install.sh
```

This builds the app, copies it to `/Applications/ModePin.app` and starts it now and at every login (a LaunchAgent that also restarts it if it crashes).

To uninstall:

```bash
launchctl bootout gui/$(id -u)/com.ralfh.ModePin
rm ~/Library/LaunchAgents/com.ralfh.ModePin.plist
rm -rf /Applications/ModePin.app
```

## Use

Click the display icon in the menu bar. Each external display has a submenu where you can:

- **Add Mode…**: enter e.g. `5120x1440@60`.
- **Remove** a mode. Removing the last one forgets the display.
- **Forget This Display**, which restores its own EDID.

Settings live in `~/Library/Application Support/ModePin/profiles.json`, and the log in `~/Library/Logs/ModePin.log`.

## Develop

```bash
swift build
swift test         # EDID parsing, CVT timings checked against VESA DMT, DisplayID builder, profiles
scripts/build.sh   # build/ModePin.app, ad-hoc signed
```

| Path | What's in it |
|---|---|
| `Sources/CIOAVService` | Declarations for the private IOAVService functions |
| `Sources/ModePinCore` | EDID parsing and DisplayID builder, CVT timings, profiles, mode switching |
| `Sources/ModePin` | Menu bar app: watching displays and applying the override |

## Caveats

- `IOAVServiceSetVirtualEDIDMode` is private API, so a macOS update can change or remove it.
- Applying a mode makes the display renegotiate, so it goes blank for a second or two.
- A mode the hardware can't actually carry gives a black screen. Unplugging the display undoes the override, and ModePin stops retrying after three failed attempts. There's no bandwidth check: stay within what the connection can carry.

## Credits

The IOAVService approach comes from [force-edid](https://gist.github.com/danii1/99fa5f849a4d42807418259abfbf03d5), [zhuowei's IOAVService headers](https://gist.github.com/zhuowei/223e449a90a32eefd2c3244e252818d1) and [Alin Panaitiu's notes on EDID on macOS](https://notes.alinpanaitiu.com/Decoding-monitor-EDID-on-macOS).
