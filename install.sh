#!/bin/bash
# Builds Music and Sound from this folder and installs it for your user. Nothing goes outside your home folder.
#
#   ./install.sh                  everything: the Stream Deck plugin, In Step and Desk Sound
#   ./install.sh plugin instep    only the parts you name (plugin, instep, desksound)
#
# Needs: macOS 14.2 or later and Apple's Command Line Tools (xcode-select --install). Stream Deck 6.6 or later for the plugin.
# Run it again after an update: it rebuilds, keeps your settings and permissions, and restarts what it installed.
set -euo pipefail
cd "$(dirname "$0")"

PARTS=("$@"); [ ${#PARTS[@]} -eq 0 ] && PARTS=(plugin instep desksound)
for p in "${PARTS[@]}"; do case "$p" in plugin|instep|desksound) ;; *) echo "Unknown part: $p (use plugin, instep, desksound)"; exit 2 ;; esac; done
want() { [[ " ${PARTS[*]} " == *" $1 "* ]]; }

DATA="$HOME/Library/Application Support/MusicAndSound"
LOGS="$HOME/Library/Logs/MusicAndSound"
AGENTS="$HOME/Library/LaunchAgents"
PLUGINS="$HOME/Library/Application Support/com.elgato.StreamDeck/Plugins"
ID=com.gauraangmalik.musicandsound
BUILD=$(mktemp -d); trap 'rm -rf "$BUILD"' EXIT

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }

# ---------------------------------------------------------------- checks --
[ "$(uname)" = Darwin ] || { echo "This is for macOS."; exit 1; }
os=$(sw_vers -productVersion); major=${os%%.*}; minor=$(echo "$os" | cut -d. -f2)
if [ "$major" -lt 14 ] || { [ "$major" -eq 14 ] && [ "${minor:-0}" -lt 2 ]; }; then echo "Needs macOS 14.2 or later (this Mac: $os)."; exit 1; fi
xcrun --find swiftc >/dev/null 2>&1 || { echo "Needs Apple's Command Line Tools. Run: xcode-select --install   then run this again."; exit 1; }
if want plugin && [ ! -d "$PLUGINS" ]; then echo "Stream Deck isn't installed (no $PLUGINS). Install it, or run: ./install.sh instep desksound"; exit 1; fi

# -------------------------------------------------------------- settings --
mkdir -p "$DATA" "$LOGS"
if [ ! -f "$DATA/config.json" ]; then
  cp config.example.json "$DATA/config.json"
  name=""
  if [ -t 0 ]; then
    say "Your AirPlay speaker"
    echo "Its name exactly as Music shows it in the AirPlay menu (for example: Kitchen). Press Return to skip; you can set it later in:"
    echo "  $DATA/config.json"
    read -r -p "> " name || true
  fi
  /usr/bin/python3 - "$DATA/config.json" "$name" <<'PY'
import json, sys
p, name = sys.argv[1], sys.argv[2].strip()
c = json.load(open(p)); c["speaker"] = name
json.dump(c, open(p, "w"), indent=2); open(p, "a").write("\n")
PY
  echo "Settings: $DATA/config.json"
else
  echo "Keeping your settings: $DATA/config.json"
fi

# ----------------------------------------------------------------- build --
# Each app is signed for this Mac only, with a fixed identity, so macOS keeps its permissions when you rebuild.
app() { # name, source, Info.plist, destination folder
  local name=$1 src=$2 info=$3 dest=$4 a="$BUILD/$1.app"
  mkdir -p "$a/Contents/MacOS"; cp "$info" "$a/Contents/Info.plist"
  xcrun swiftc -O "$src" -o "$a/Contents/MacOS/$name"
  local bid; bid=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")
  codesign -s - -f -r="designated => identifier \"$bid\"" "$a" >/dev/null 2>&1
  mkdir -p "$dest"; rm -rf "${dest:?}/$name.app"; cp -R "$a" "$dest/"
}
agent() { # name: (re)start its LaunchAgent
  local label="$ID.$(echo "$1" | tr '[:upper:]' '[:lower:]')" plist="$AGENTS/$ID.$(echo "$1" | tr '[:upper:]' '[:lower:]').plist"
  mkdir -p "$AGENTS"
  sed -e "s#__APP__#$DATA/$1.app/Contents/MacOS/$1#" -e "s#__LOG__#$LOGS/$1.log#" -e "s#__LABEL__#$label#" -e "s#__DATA__#$DATA#" launchd/agent.plist > "$plist"
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$plist"
}

if want instep; then
  say "In Step: your speaker and this Mac, at one level"
  app InStep helpers/InStep.swift helpers/apps/InStep-Info.plist "$DATA"
  agent InStep
  echo "Running. macOS asks once to let it control Music; Accessibility is optional (it lets it close two Music error popups)."
fi
if want desksound; then
  say "Desk Sound: each sound on its own speaker"
  app DeskSound helpers/DeskSound.swift helpers/apps/DeskSound-Info.plist "$DATA"
  agent DeskSound
  "$DATA/DeskSound.app/Contents/MacOS/DeskSound" --devices || true
  echo "Running. macOS asks once for Screen & System Audio Recording (it only listens to app sound, nothing is saved)."
fi
if want plugin; then
  say "Stream Deck plugin: playlist key, Music knob, Sound knob"
  P="$BUILD/$ID.sdPlugin"
  cp -R "plugin/$ID.sdPlugin" "$P"
  xcrun swiftc -O helpers/volume.swift -o "$P/bin/volume"
  codesign -s - -f "$P/bin/volume" >/dev/null 2>&1
  app PlaylistArt helpers/PlaylistArt.swift helpers/apps/PlaylistArt-Info.plist "$P/bin"
  running=false; pgrep -xq "Stream Deck" && running=true
  if $running; then osascript -e 'quit app "Elgato Stream Deck"' >/dev/null 2>&1 || true; sleep 2; fi
  rm -rf "${PLUGINS:?}/$ID.sdPlugin"; cp -R "$P" "$PLUGINS/"
  if $running; then open -g -a "Elgato Stream Deck"; fi
  echo "Installed. In Stream Deck, find \"Music and Sound\" in the actions list and drag the Playlist key or the knobs onto your deck."
fi

say "Done"
echo "Logs: $LOGS     Settings: $DATA/config.json     Remove: ./uninstall.sh"
