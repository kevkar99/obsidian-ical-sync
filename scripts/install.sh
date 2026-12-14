#!/bin/bash
# Builds obsidian-ical-sync, installs it to ~/.local/bin and (re)starts the background watcher.
# Safe to re-run: it rebuilds, reinstalls and reloads.
set -euo pipefail

LABEL="io.github.kevkar99.obsidian-ical-sync"
BIN="$HOME/.local/bin/obsidian-ical-sync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
CONFIG="$HOME/.config/obsidian-ical-sync/config.json"
LOG="$HOME/Library/Logs/obsidian-ical-sync.log"
DOMAIN="gui/$(id -u)"

cd "$(dirname "$0")/.."

echo "Building…"
swift build -c release
mkdir -p "$(dirname "$BIN")" "$(dirname "$PLIST")"
install -m 755 .build/release/obsidian-ical-sync "$BIN"
# A stable identifier ties the calendar permission to this tool rather than to the file.
codesign --force --sign - --identifier "$LABEL" "$BIN"
echo "Installed $BIN"

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>ProgramArguments</key>
	<array><string>$BIN</string><string>--watch</string></array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>ThrottleInterval</key><integer>30</integer>
	<key>StandardOutPath</key><string>$LOG</string>
	<key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST

# Stop the running agent, if any, and wait for it to go away before starting it again.
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
for _ in {1..50}; do launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || break; sleep 0.1; done

if [ ! -f "$CONFIG" ]; then
    mkdir -p "$(dirname "$CONFIG")"
    cp config.example.json "$CONFIG"
    echo
    echo "Created $CONFIG from the example."
    echo "Edit it (vault path, folders, calendars), then run this script again to start syncing."
    exit 0
fi

launchctl bootstrap "$DOMAIN" "$PLIST"
echo "Background sync started. Allow calendar access if macOS asks."
echo "Log: $LOG"
