#!/usr/bin/env bash
# Builds ModePin, installs it to /Applications and starts it now and at every
# login. launchd restarts it if it crashes; Quit from the menu is respected.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build.sh

label=com.ralfh.ModePin
agent="$HOME/Library/LaunchAgents/$label.plist"
dest=/Applications/ModePin.app

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
pkill -x ModePin || true
rm -rf "$dest"
cp -R build/ModePin.app "$dest"

mkdir -p "$(dirname "$agent")"
cat > "$agent" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$label</string>
	<key>ProgramArguments</key><array><string>$dest/Contents/MacOS/ModePin</string></array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
	<key>ProcessType</key><string>Interactive</string>
	<key>LimitLoadToSessionType</key><string>Aqua</string>
</dict>
</plist>
PLIST
launchctl bootstrap "gui/$(id -u)" "$agent"
echo "Installed $dest; it starts at every login."
