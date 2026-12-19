<p align="center"><img src="docs/cover.png" alt="Music and Sound: your AirPlay speaker and your Mac, playing as one" width="100%"></p>

<p align="center">
  <a href="https://github.com/GauraangMalikk/mac-music-and-sound/actions/workflows/test.yml"><img src="https://github.com/GauraangMalikk/mac-music-and-sound/actions/workflows/test.yml/badge.svg" alt="Tests"></a>
  <img src="https://img.shields.io/badge/macOS-14.2%2B-black" alt="macOS 14.2 or later">
  <img src="https://img.shields.io/badge/Stream%20Deck-optional-black" alt="Stream Deck optional">
  <img src="https://img.shields.io/badge/license-MIT-black" alt="MIT license">
</p>

**Apple Music on an AirPlay speaker and your Mac's own speakers at the same time, at one level.** Music goes to the speaker and videos and calls stay on the Mac. If you have a Stream Deck+, you also get two knobs and a playlist key.

It's three small parts. Install only the ones you want:

| Part | What you get | You need |
|---|---|---|
| **In Step** | One level for your AirPlay speaker and the Mac's speakers, kept in step. Music picks the speaker by itself when you press play. Under a video or call, the speaker dips a little. | Apple Music and an AirPlay speaker |
| **Desk Sound** | Each sound gets its own speaker. Music goes to the AirPlay speaker. A video, game or call gets the laptop. Anything else goes to your monitor's speakers. | A MacBook, and a monitor with speakers (HDMI or DisplayPort) |
| **Stream Deck plugin** | A **Playlist key** that shows each playlist's cover. A **Music knob** for your one level. A **Sound knob** for the Mac's volume. The knob screens show where each sound is playing, and a tap moves it. | Stream Deck 6.6 or later. The knobs need a Stream Deck+ |

The parts work alone or together. For example, the Playlist key works on any Stream Deck without the other two parts.

## What it costs your Mac

Measured on a MacBook Pro (Apple silicon) running macOS 27. Memory is the number Activity Monitor shows, read with `footprint`. CPU is the average over hours of normal use.

| Part | On disk | Memory | CPU |
|---|---|---|---|
| Stream Deck plugin | 312 KB (the volume helper and the cover helper included) | 13 MB, plus 4 MB for the volume helper | about 0 % (0.01 s of CPU a minute while waiting) |
| In Step | 168 KB | 19 MB | 0.2 % |
| Desk Sound | 220 KB | 11 MB | about 1 % of one core (it handles the audio itself) |

<sub>In Step and Desk Sound were measured on the private versions they were cleaned up from. Those did the same work, plus one extra feature that isn't here.</sub>

- **Network:** none of these parts goes online. The only exception is playlist covers, which Apple's MusicKit loads from Apple, just as the Music app does.
- **Building:** the installer builds the apps on your Mac, so you need Apple's Command Line Tools. They take about 2 GB, and you may already have them. To install them: `xcode-select --install`.
- **Cache:** playlist covers are kept in `~/Library/Caches`, about 10 KB each.

## Install

```bash
git clone https://github.com/GauraangMalikk/mac-music-and-sound.git
cd mac-music-and-sound
./install.sh
```

The installer asks for your speaker's name, exactly as it appears in Music's AirPlay menu. It then builds each part and starts it. To install only some parts, name them: `./install.sh plugin instep`. Run the installer again after `git pull` to update. Your settings and permissions are kept.

The first time each part runs, macOS asks for a permission:

| Part | macOS asks for | Why |
|---|---|---|
| In Step | **Automation → Music** | To select your speaker and set its volume |
| In Step (optional) | **Accessibility** | To close two Music error popups for you: AirPlay "an error occurred" and "only one device". It touches only those, and only with a harmless button like OK or Close. |
| Desk Sound | **Screen & System Audio Recording** | To send each app's sound to a speaker and measure how loud it is. Nothing is recorded or saved. |
| Playlist key | **Media & Apple Music** | To show each playlist's own cover |
| Stream Deck | **Automation → Music** | For the knobs and the key to read and control Music |

In Stream Deck, find **Music and Sound** in the actions list and drag the Playlist key or the knobs onto your deck.

## Using it

| | Turn | Push | Tap the screen |
|---|---|---|---|
| **Music knob** | Your music level, 2 per click | Play / pause | Move the music to the other place shown |
| **Sound knob** | The Mac's volume, 1 per click | Mute | Move the video, game or call to the other place shown |
| **Playlist key** | | Tap: next playlist. Hold: previous playlist | |

Below the level, the knob screens list **Speaker · Laptop · Monitor**. White names are playing now and grey ones are not. On the Sound knob, the first name is the app that's playing, such as Safari or Zoom.

Desk Sound picks a place for each sound by itself:

| What's playing | Music | The other sound |
|---|---|---|
| Music only, speaker on | Speaker and laptop (Music keeps these two in step) | |
| Music only, no speaker | Laptop and monitor | |
| Music and a video or game | Speaker only (the monitor if there's no speaker) | Laptop |
| Music and a call | Speaker only | Laptop |
| Two other sounds | Speaker | The main one on the laptop (calls first, then games and movies, then browsers), the other on the monitor |

A tap on a knob's screen moves that sound once, and a second tap undoes it. The move lasts until the situation changes. Short alerts never move anything: a sound only counts after about 3 seconds.

## Settings

All settings are in `~/Library/Application Support/MusicAndSound/config.json`. The plugin picks up changes right away. For In Step or Desk Sound, rerun `./install.sh instep desksound`.

| Key | Default | What it does |
|---|---|---|
| `speaker` | *(asked during install)* | Your AirPlay speaker's name, as Music shows it |
| `monitor` | `""` | Your monitor's sound output name. Leave it empty to use the first HDMI or DisplayPort output. To see the names, run `~/Library/Application\ Support/MusicAndSound/DeskSound.app/Contents/MacOS/DeskSound --devices` |
| `monitorDelayMs` | `33` | How late the monitor plays, so the laptop can wait for it. Tune it by ear until the two sound like one. 33 ms was measured with a microphone on one monitor. |
| `speakerDbPerStep` | `0.57` | How many dB your speaker changes per volume step in Music |
| `laptopDbPerStep` | `0.4` | The same for the Mac's part in Music |
| `dipDb` | `-5.7` | How far the speaker dips under a voice of normal loudness. Quieter voices get more dip and louder ones less. It never goes above your level. |
| `notify` | `true` | Show a notification with the new playlist's name |
| `playlists.order` | `[]` | Playlist names in the order the key goes through them. `"Songs"` means your whole library. Leave it empty to use every playlist you made, plus Songs, in Music's sidebar order. |
| `playlists.shuffle` | `["Songs"]` | The playlists that play shuffled. The rest play in order. |
| `playlists.skip` | `[]` | Names to leave out when `order` is empty |

The two dB-per-step values were tuned by ear on one speaker. If the speaker and the Mac drift apart in loudness as you turn the knob, adjust `speakerDbPerStep`.

## How it works

```mermaid
flowchart LR
  subgraph Deck["Stream Deck plugin"]
    K["Playlist key"]
    M["Music knob"]
    S["Sound knob"]
  end
  K -- "AppleScript: play" --> Music["Apple Music"]
  M -- "your level (file)" --> I["In Step"]
  I -- "speaker + this Mac's part" --> Music
  Music -- AirPlay --> SP["AirPlay speaker"]
  Music --> D["Desk Sound"]
  D -- "Core Audio" --> L["Laptop speakers"]
  D -- "Core Audio" --> MO["Monitor speakers"]
  D -- "how loud the voice is" --> I
  D -- "where each sound is (state.json)" --> Deck
  S -- "volume helper" --> L
```

- **In Step** is a small Swift app with no window. When Music starts playing, it selects this Mac and your speaker in Music's AirPlay menu. It tries every 4 seconds for 20 seconds, then waits for the next press of play. On every knob turn, it sets the speaker to your level and this Mac's part to match your mix. It uses the Mac's own dB curve, so a lower Mac volume is made up for. Your mix is the balance you had the first time it looked. Move this Mac's slider in Music and that becomes the new mix.
- **Desk Sound** uses Core Audio process taps (macOS 14.2 or later). It takes Music's sound, mutes the original and plays it where it should go. It only measures other apps, except for extras it carries to the monitor. If it stops, or doesn't have permission, sound plays the normal way.
- **The plugin** is plain Node.js run by Stream Deck's own Node 20, with no dependencies. Two tiny Swift helpers come with it. One watches the Mac's volume through Core Audio and never polls. The other draws playlist covers through MusicKit.

The parts talk through files in `~/Library/Application Support/MusicAndSound/` (`level`, `balance.json`, `state.json`, `press`) and one Distributed Notification.

## Limits

- **Apple Music only.** Spotify and other players aren't supported.
- **Desk Sound needs a MacBook.** It works only while the Mac's sound output is the built-in speakers and a monitor with speakers is connected. With headphones or without a monitor, it steps aside.
- **When In Step updates:** it re-matches the two levels when you turn the knob, when a dip ends and when you move a slider in Music. Changing only the Mac's volume doesn't re-match them until your next turn.
- **What it was tested with:** a MacBook Pro (Apple silicon) on macOS 27, a Stream Deck+, one AirPlay speaker and one HDMI monitor. Other combinations should work, and [issues](../../issues) are welcome.

## Remove

```bash
./uninstall.sh          # everything except your settings
./uninstall.sh --all    # your settings and cached covers too
```

Permissions you gave stay in System Settings → Privacy & Security. You can remove them there.

## Develop

```bash
./tests/run.sh
```

This builds every helper into a temporary folder and runs all the tests. Your speakers, Music and Stream Deck are never touched:

- In Step's rules
- A 24-step play-through of In Step against a stand-in for Music
- Desk Sound's rules
- The plugin's tests, with stand-ins for Music and Stream Deck

CI runs the same on every push.

```
helpers/      InStep.swift, DeskSound.swift, volume.swift, PlaylistArt.swift, and their Info.plists
plugin/       the Stream Deck plugin (manifest, bin/*.js, layouts, imgs)
launchd/      the LaunchAgent template install.sh fills in
tests/        run.sh and the plugin's tests
tools/        icons.html and render-icons.sh, to redraw the plugin's icons
```

## More from my desk

- [streamdeck-nudges](https://github.com/GauraangMalikk/streamdeck-nudges): your Next Track key shows the song, until it’s time for water
- [streamdeck-mac-brightness](https://github.com/GauraangMalikk/streamdeck-mac-brightness): your MacBook’s real backlight on a Stream Deck+ knob, down to off
- [streamdeck-window-dials](https://github.com/GauraangMalikk/streamdeck-window-dials): Stream Deck+ knobs for windows, tabs and apps
- [thrustmaster-app-shifter](https://github.com/GauraangMalikk/thrustmaster-app-shifter): each gear of a Thrustmaster shifter opens an app
- [Capture120](https://github.com/GauraangMalikk/Capture120): play your console on your Mac: sharper, smoother, low lag

## License

MIT. See [LICENSE](LICENSE).
