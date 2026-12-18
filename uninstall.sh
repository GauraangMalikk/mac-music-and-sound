#!/bin/bash
# Removes what install.sh put in place. Your settings stay unless you add --all.
#   ./uninstall.sh          the plugin, In Step and Desk Sound (and their logs)
#   ./uninstall.sh --all    also your settings and the cached playlist covers
set -euo pipefail
ID=com.gauraangmalik.musicandsound
DATA="$HOME/Library/Application Support/MusicAndSound"
for name in instep desksound; do
  launchctl bootout "gui/$(id -u)/$ID.$name" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/$ID.$name.plist"
done
rm -rf "$DATA/InStep.app" "$DATA/DeskSound.app" "$HOME/Library/Logs/MusicAndSound"
PLUGIN="$HOME/Library/Application Support/com.elgato.StreamDeck/Plugins/$ID.sdPlugin"
if [ -d "$PLUGIN" ]; then
  running=false; pgrep -xq "Stream Deck" && running=true
  if $running; then osascript -e 'quit app "Elgato Stream Deck"' >/dev/null 2>&1 || true; sleep 2; fi
  rm -rf "$PLUGIN"
  if $running; then open -g -a "Elgato Stream Deck"; fi
fi
if [ "${1:-}" = --all ]; then rm -rf "$DATA" "$HOME/Library/Caches/$ID"; echo "Removed everything, settings included."
else echo "Removed. Your settings are still in: $DATA (./uninstall.sh --all removes them too)"; fi
echo "macOS keeps the permissions you gave in System Settings > Privacy & Security; you can remove them there."
