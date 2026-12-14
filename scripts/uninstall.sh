#!/bin/bash
# Stops the background watcher and removes the binary. Calendar events and the config are kept.
set -euo pipefail

LABEL="io.github.kevkar99.obsidian-ical-sync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$PLIST" "$HOME/.local/bin/obsidian-ical-sync"
echo "Uninstalled. Synced events are still in your calendar;"
echo "config is kept at ~/.config/obsidian-ical-sync/ and the log at ~/Library/Logs/obsidian-ical-sync.log."
