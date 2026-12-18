// Desk Sound: gives each sound on your Mac its own speaker. Part of mac-music-and-sound (MIT license).
// The laptop's speakers and your AirPlay speaker come first; your monitor's speakers take the extras.
//
//   Music alone, speaker on    laptop + speaker, untouched: Music keeps those two in step itself. Not the monitor: monitors
//                              play late, and holding the laptop back for it would put the laptop behind the speaker.
//   Music alone, no speaker    laptop + monitor (the laptop held back monitorDelayMs, so the two match)
//   Music + another sound      the other sound on the laptop, music on the speaker only (on the monitor if no speaker is on)
//   Two other sounds           the main one on the laptop (see rank), the rest on the monitor
//   Alerts during any of it    monitor
//   A sound counts after ~3 s, so alerts never move anything. It is over STOP_S after its app stops playing, or after QUIET_S
//   of silence while the app keeps the speakers open (a quiet movie scene).
//   One move each: the Stream Deck's Music and Sound knobs show where the music and the main sound are, and a tap on the
//   screen moves them to the other place shown (always two places, so a second tap undoes the first). A move lasts until
//   the situation changes. The plugin writes `press` ("music <time>" / "main <time>") and reads state.json.
//   The Mac's volume is for its own sounds, also for those sent to the monitor. Music is independent of it, except for its
//   part on the laptop's own speakers. How loud the other sound and the music are is passed on to In Step, which lowers the
//   speaker a little under a voice.
//   Your AirPlay speaker gets Music over AirPlay from Music itself (In Step); this never touches it.
//   Only works while the Mac's sound output is the laptop speakers and the monitor is connected. Otherwise (headphones,
//   no monitor, no permission, this app stopped) everything plays the normal way.
//
// How: a Core Audio process tap takes Music's sound and mutes the original; others only measure how loud each other app is,
// and one carries the extras to the monitor. Nothing is recorded or saved. The Music tap first listens without muting, and
// mutes only once real sound comes through: without the permission a tap gives silence, and Music would go quiet.
//
// Tests: DeskSound --check     Devices it would use: DeskSound --devices     Try it on another app: DeskSound --target <pid>
import AppKit
import CoreAudio
import Foundation

let dir = ProcessInfo.processInfo.environment["MUSICANDSOUND_DIR"].map { URL(fileURLWithPath: $0) }
  ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MusicAndSound")
let config: [String: Any] = (try? Data(contentsOf: dir.appendingPathComponent("config.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
let LAPTOP = "BuiltInSpeakerDevice"  // a MacBook's own speakers
let MONITOR = (config["monitor"] as? String ?? "").trimmingCharacters(in: .whitespaces) // by name: its id can change with the port; empty = the first HDMI or DisplayPort output
// How late the monitor plays, so the laptop can wait for it. 33 ms was measured with a microphone on one monitor; tune by ear.
let LAG_MS = CommandLine.arguments.firstIndex(of: "--lag").flatMap { Double(CommandLine.arguments[$0 + 1]) } ?? max(0, min(300, config["monitorDelayMs"] as? Double ?? 33))
let LOUD: Float = 0.001             // -60 dBFS: quieter than this is silence
let START_S = 3.0, QUIET_S = 30.0, STOP_S = 8.0
let FADE_S: Float = 0.6
let target: pid_t? = CommandLine.arguments.firstIndex(of: "--target").flatMap { pid_t(CommandLine.arguments[$0 + 1]) }
let sys = AudioObjectID(kAudioObjectSystemObject)

func log(_ s: String) { FileHandle.standardError.write("\(ISO8601DateFormatter().string(from: Date())) \(s)\n".data(using: .utf8)!) }
func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0) }
func number(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32 {
  var a = address(s), v: UInt32 = 0, n: UInt32 = 4
  return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == 0 ? v : 0
}
func text(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String {
  var a = address(s), v: Unmanaged<CFString>?, n = UInt32(MemoryLayout<CFString?>.size)
  return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == 0 ? (v?.takeRetainedValue() as String? ?? "") : ""
}
func list(_ s: AudioObjectPropertySelector) -> [AudioObjectID] {
  var a = address(s), n: UInt32 = 0
  guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &n) == 0 else { return [] }
  var r = [AudioObjectID](repeating: 0, count: Int(n) / 4)
  return AudioObjectGetPropertyData(sys, &a, 0, nil, &n, &r) == 0 ? Array(r.prefix(Int(n) / 4)) : []
}
func process(_ pid: pid_t) -> AudioObjectID {
  var a = address(kAudioHardwarePropertyTranslatePIDToProcessObject), p = pid, v: AudioObjectID = 0, n: UInt32 = 4
  return AudioObjectGetPropertyData(sys, &a, 4, &p, &n, &v) == 0 ? v : 0
}
func hasOutput(_ id: AudioObjectID) -> Bool {
  var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: 0), n: UInt32 = 0
  return AudioObjectGetPropertyDataSize(id, &a, 0, nil, &n) == 0 && n > 0
}
func isScreen(_ id: AudioObjectID) -> Bool { [kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort].contains(number(id, kAudioDevicePropertyTransportType)) }
func monitorDevice() -> AudioObjectID? {
  let outs = list(kAudioHardwarePropertyDevices).filter(hasOutput)
  return MONITOR.isEmpty ? outs.first(where: isScreen) : outs.first { text($0, kAudioObjectPropertyName) == MONITOR }
}
func monitorUID() -> String? { monitorDevice().map { text($0, kAudioDevicePropertyDeviceUID) } }
/// With an AirPlay speaker on, macOS plays Music's part for this Mac from its own AirPlay process, not from Music.
func airplay() -> AudioObjectID {
  list(kAudioHardwarePropertyProcessObjectList).first {
    var path = [CChar](repeating: 0, count: 4096)
    return proc_pidpath(pid_t(bitPattern: number($0, kAudioProcessPropertyPID)), &path, 4096) > 0 && String(cString: path).hasSuffix("/AirPlayXPCHelper")
  } ?? 0
}
func musicPid() -> pid_t? { target ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").first?.processIdentifier }

/// A tap plus the private device that reads it (and, with `outputs`, plays).
final class Tap {
  var tap = AudioObjectID(0), device = AudioObjectID(0), io: AudioDeviceIOProcID?
  init?(_ d: CATapDescription, name: String, outputs: [String], _ block: @escaping AudioDeviceIOBlock) {
    d.name = name; d.isPrivate = true
    guard AudioHardwareCreateProcessTap(d, &tap) == 0 else { log("\(name): no tap"); return nil }
    let spec: [String: Any] = [
      kAudioAggregateDeviceNameKey: name, kAudioAggregateDeviceUIDKey: "com.gauraangmalik.musicandsound.desksound.\(UUID().uuidString)",
      kAudioAggregateDeviceIsPrivateKey: 1, kAudioAggregateDeviceIsStackedKey: 0, kAudioAggregateDeviceTapAutoStartKey: 0,
      kAudioAggregateDeviceMainSubDeviceKey: LAPTOP,
      kAudioAggregateDeviceSubDeviceListKey: outputs.map { [kAudioSubDeviceUIDKey: $0, kAudioSubDeviceDriftCompensationKey: $0 == LAPTOP ? 0 : 1] as [String: Any] },
      kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString, kAudioSubTapDriftCompensationKey: 1] as [String: Any]],
    ]
    guard AudioHardwareCreateAggregateDevice(spec as CFDictionary, &device) == 0,
          AudioDeviceCreateIOProcIDWithBlock(&io, device, nil, block) == 0, AudioDeviceStart(device, io) == 0
    else { log("\(name): could not start"); stop(); return nil }
  }
  func stop() {
    if let io { AudioDeviceStop(device, io); AudioDeviceDestroyIOProcID(device, io) }
    if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
    if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
    io = nil; device = 0; tap = 0
  }
}

/// Average loudness (dBFS, deep bass left out) over about the last 15 s of real sound; silence doesn't count.
final class Loudness {
  private let v = UnsafeMutablePointer<Double>.allocate(capacity: 3) // power, seconds heard, filter memory
  init() { reset() }
  func reset() { v[0] = 0; v[1] = 0; v[2] = 0 }
  func add(_ p: UnsafePointer<Float>, frames: Int, channels c: Int) {
    var low = v[2], sum = 0.0
    for f in 0..<frames { let x = Double(p[f * c]); low += (x - low) * 0.026; let y = x - low; sum += y * y } // 200 Hz
    v[2] = low
    guard frames > 0, sum / Double(frames) > 1e-5 else { return } // -50 dBFS
    let t = Double(frames) / 48000
    v[1] = min(15, v[1] + t); v[0] += (sum / Double(frames) - v[0]) * min(1, t / v[1])
  }
  var db: Double? { v[1] >= 1 ? 10 * log10(v[0]) : nil }
}
func add(_ l: Loudness, _ input: UnsafePointer<AudioBufferList>) {
  guard let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).last, let d = b.mData, b.mNumberChannels > 0 else { return }
  l.add(d.assumingMemoryBound(to: Float.self), frames: Int(b.mDataByteSize) / 4 / Int(b.mNumberChannels), channels: Int(b.mNumberChannels))
}
/// The Mac's volume as a gain against 50%, from the device's own dB curve. Muted or 0: silent.
func followGain() -> Float {
  let d = number(sys, kAudioHardwarePropertyDefaultOutputDevice)
  func out(_ s: AudioObjectPropertySelector, _ e: UInt32, _ v: inout Float32) -> Bool {
    var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeOutput, mElement: e), n: UInt32 = 4
    return AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == 0
  }
  var m: Float32 = 0, muted: UInt32 = 0
  var ma = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeOutput, mElement: 0), mn: UInt32 = 4
  if AudioObjectGetPropertyData(d, &ma, 0, nil, &mn, &muted) == 0, muted == 1 { return 0 }
  guard let e = ([0, 1] as [UInt32]).first(where: { out(kAudioDevicePropertyVolumeScalar, $0, &m) }) else { return 1 }
  if m <= 0.001 { return 0 }
  var now = m, mid: Float32 = 0.5
  guard out(kAudioDevicePropertyVolumeScalarToDecibels, e, &now), out(kAudioDevicePropertyVolumeScalarToDecibels, e, &mid), now.isFinite, mid.isFinite else { return 1 }
  return min(4, pow(10, (now - mid) / 20))
}

/// What the audio threads share with the timer: plain numbers, written on one side and read on the other.
final class Shared {
  let musicLoud = Loudness(), follow = { let p = UnsafeMutablePointer<Float>.allocate(capacity: 1); p.pointee = 1; return p }()
  let musicPeak = UnsafeMutablePointer<Float>.allocate(capacity: 1), laptopOn = UnsafeMutablePointer<Float>.allocate(capacity: 1)
  let monitorOn = UnsafeMutablePointer<Float>.allocate(capacity: 1), lag = UnsafeMutablePointer<Int>.allocate(capacity: 1)
  init() { musicPeak.pointee = 0; laptopOn.pointee = 1; monitorOn.pointee = 1; lag.pointee = 0 }
}
let shared = Shared()

func peak(_ input: UnsafePointer<AudioBufferList>) -> Float {
  guard let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).last, let d = b.mData else { return 0 }
  let p = d.assumingMemoryBound(to: Float.self); var m: Float = 0
  for i in 0..<Int(b.mDataByteSize) / 4 { m = max(m, abs(p[i])) }
  return m
}

func player() -> AudioDeviceIOBlock {
  let size = 1 << 14, lag = shared.lag.pointee
  let line = UnsafeMutablePointer<Float>.allocate(capacity: size * 2); line.initialize(repeating: 0, count: size * 2)
  var at = 0, gain = shared.laptopOn.pointee, mgain = shared.monitorOn.pointee
  return { _, input, _, output, _ in
    shared.musicPeak.pointee = max(shared.musicPeak.pointee, peak(input)); add(shared.musicLoud, input)
    let outs = UnsafeMutableAudioBufferListPointer(output)
    for b in outs { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
    guard let tapped = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).last, let src = tapped.mData?.assumingMemoryBound(to: Float.self),
          outs.count >= 2, let lap = outs[0].mData?.assumingMemoryBound(to: Float.self), let mon = outs[1].mData?.assumingMemoryBound(to: Float.self) else { return }
    let ic = Int(tapped.mNumberChannels), lc = Int(outs[0].mNumberChannels), mc = Int(outs[1].mNumberChannels)
    let frames = min(Int(tapped.mDataByteSize) / 4 / ic, Int(outs[0].mDataByteSize) / 4 / lc, Int(outs[1].mDataByteSize) / 4 / mc)
    let want = shared.laptopOn.pointee, mwant = shared.monitorOn.pointee, step = 1 / (FADE_S * 48000)
    for f in 0..<frames {
      gain = gain < want ? min(want, gain + step) : max(want, gain - step)
      mgain = mgain < mwant ? min(mwant, mgain + step) : max(mwant, mgain - step)
      let old = (at - lag + size) & (size - 1)
      for c in 0..<2 {
        let x = src[f * ic + min(c, ic - 1)]
        line[at * 2 + c] = x
        if c < mc { mon[f * mc + c] = max(-1, min(1, x * mgain)) }
        if c < lc { lap[f * lc + c] = line[old * 2 + c] * gain }
      }
      at = (at + 1) & (size - 1)
    }
  }
}

/// Plays the tapped extras on the monitor (the second output) and nothing on the laptop.
func extrasPlayer() -> AudioDeviceIOBlock {
  { _, input, _, output, _ in
    let outs = UnsafeMutableAudioBufferListPointer(output)
    for b in outs { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
    guard let t = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).last, let src = t.mData?.assumingMemoryBound(to: Float.self),
          outs.count >= 2, let mon = outs[1].mData?.assumingMemoryBound(to: Float.self) else { return }
    let ic = Int(t.mNumberChannels), mc = Int(outs[1].mNumberChannels), g = min(1, shared.follow.pointee)
    for f in 0..<min(Int(t.mDataByteSize) / 4 / ic, Int(outs[1].mDataByteSize) / 4 / mc) {
      for c in 0..<min(2, mc) { mon[f * mc + c] = src[f * ic + min(c, ic - 1)] * g }
    }
  }
}

// ---- the rules: pure, so they can be tested ------------------------------------

/// Whether one app has been making sound for long enough to count.
struct Sound {
  var busy = false, heard = 0.0, lastLoud = -1e9, lastOpen = -1e9, since = 0.0
  mutating func step(_ now: Double, loud: Bool, open: Bool, dt: Double) {
    if open { lastOpen = now }
    if loud { lastLoud = now; heard = min(START_S, heard + dt) } else { heard = max(0, heard - dt) }
    if !busy && heard >= START_S { busy = true; since = now }
    if busy && (now - lastLoud >= QUIET_S || (!open && now - lastOpen >= STOP_S)) { busy = false; heard = 0 }
  }
}
/// Who gets the laptop when several play: calls, then games and movies, then browsers, then the rest.
func rank(_ app: String) -> Int {
  let a = app.lowercased()
  func any(_ l: [String]) -> Bool { l.contains { a.contains($0) } }
  if any(["zoom", "teams", "facetime", "avconferenced", "webex", "cisco-systems.spark"]) { return 4 }
  if any(["remoteplay", "geforcenow", "moonlight", "dosbox", "com.apple.tv", "quicktime", "vlc", "iina", "steam", "infuse"]) { return 3 }
  if any(["webkit", "safari", "chrome", "firefox", "thebrowser", "brave", "edgemac"]) { return 2 }
  return 1
}
struct Plan: Equatable {
  let main: String?
  let extras: [String]
  let musicLaptop: Bool
  let musicMonitor: Bool
}
func plan(_ busy: [(app: String, since: Double)], speaker: Bool) -> Plan {
  let order = busy.sorted { (rank($0.app), -$0.since) > (rank($1.app), -$1.since) }.map(\.app)
  guard let main = order.first else { return Plan(main: nil, extras: [], musicLaptop: true, musicMonitor: !speaker) }
  return Plan(main: main, extras: order.dropFirst().sorted(), musicLaptop: false, musicMonitor: !speaker)
}
/// Where the music and the main sound are, after your own move if you made one, and what a press would do next.
struct Route: Equatable { let music: String, musicNext: String, main: String, mainNext: String }
/// "All three": laptop and speaker untouched, so they stay in step; the monitor gets a softer copy on top (it plays a little late).
func places(main: String?, speaker: Bool, mainMoved: Bool) -> [String] {
  let call = main.map { rank($0) == 4 } ?? false
  if main == nil { return speaker ? ["Laptop + Speaker", "All three"] : ["Laptop + Monitor", "Laptop only"] } // two each, so a second tap undoes the first
  if mainMoved { return [speaker ? "Laptop + Speaker" : "Laptop only", call || !speaker ? "Silent" : "Speaker only"] } // the laptop is free again
  return [speaker ? "Speaker" : "Monitor", call ? "Silent" : speaker ? "Monitor" : "Laptop"]
}
func route(main: String?, speaker: Bool, musicStep: Int, mainMoved: Bool) -> Route {
  let p = places(main: main, speaker: speaker, mainMoved: mainMoved)
  return Route(music: p[musicStep % p.count], musicNext: p[(musicStep + 1) % p.count], main: mainMoved ? "Monitor" : "Laptop", mainNext: mainMoved ? "Laptop" : "Monitor")
}
/// A short name for the small screen.
func nice(_ app: String) -> String {
  let a = app.lowercased()
  for (k, v) in [("webkit", "Safari"), ("safari", "Safari"), ("chrome", "Chrome"), ("firefox", "Firefox"), ("zoom", "Zoom"), ("teams", "Teams"), ("facetime", "FaceTime"),
                 ("avconference", "FaceTime"), ("webex", "Webex"), ("remoteplay", "Remote Play"), ("quicktime", "QuickTime"), ("com.apple.tv", "TV"), ("vlc", "VLC"), ("iina", "IINA")] where a.contains(k) { return v }
  let last = String(app.split(separator: ".").last ?? "App")
  return String(last.prefix(1).uppercased() + last.dropFirst().prefix(9))
}
if CommandLine.arguments.contains("--check") {
  func run(_ spans: [(Double, Bool, Bool)]) -> String {
    var o = Sound(), t = 0.0, was = false, said: [String] = []
    for (s, loud, open) in spans { let end = t + s; while t < end - 1e-6 { t += 0.25; o.step(t, loud: loud, open: open, dt: 0.25); if o.busy != was { said.append("\(o.busy ? "busy" : "free")@\(t)"); was = o.busy } } }
    return said.joined(separator: " ")
  }
  var bad = 0
  func check(_ n: String, _ good: Bool, _ got: Any) { print(good ? "ok    \(n)" : "WRONG \(n) -> \(got)"); if !good { bad += 1 } }
  let cases: [(String, [(Double, Bool, Bool)], String)] = [
    ("a movie starts and is closed", [(1, false, true), (60, true, true), (40, false, false)], "busy@4.0 free@69.0"),
    ("a game goes silent but stays open", [(1, false, true), (60, true, true), (40, false, true)], "busy@4.0 free@91.0"),
    ("an alert does nothing", [(1, false, false), (1.5, true, true), (30, false, false)], ""),
    ("a few alerts do nothing", [(1, true, true), (5, false, true), (1, true, true), (5, false, true), (2, true, true), (9, false, true)], ""),
    ("a quiet scene changes nothing", [(10, true, true), (25, false, true), (10, true, true), (40, false, true)], "busy@3.0 free@75.0"),
  ]
  for (n, s, want) in cases { let got = run(s); check(n, got == want, got) }
  let plans: [(String, [(app: String, since: Double)], Bool, Plan)] = [
    ("music alone, speaker on: laptop + speaker, not the monitor", [], true, Plan(main: nil, extras: [], musicLaptop: true, musicMonitor: false)),
    ("music alone, no speaker: laptop + monitor", [], false, Plan(main: nil, extras: [], musicLaptop: true, musicMonitor: true)),
    ("music + a game: music on the speaker only", [("com.playstation.RemotePlay", 1)], true, Plan(main: "com.playstation.RemotePlay", extras: [], musicLaptop: false, musicMonitor: false)),
    ("music + a game, no speaker: music on the monitor", [("com.playstation.RemotePlay", 1)], false, Plan(main: "com.playstation.RemotePlay", extras: [], musicLaptop: false, musicMonitor: true)),
    ("game + browser: browser on the monitor, whichever began first", [("com.apple.WebKit.GPU", 1), ("com.playstation.RemotePlay", 9)], true, Plan(main: "com.playstation.RemotePlay", extras: ["com.apple.WebKit.GPU"], musicLaptop: false, musicMonitor: false)),
    ("a call beats a game", [("com.playstation.RemotePlay", 1), ("us.zoom.xos", 9)], true, Plan(main: "us.zoom.xos", extras: ["com.playstation.RemotePlay"], musicLaptop: false, musicMonitor: false)),
    ("equals: the first one keeps the laptop", [("b", 5), ("a", 9)], true, Plan(main: "b", extras: ["a"], musicLaptop: false, musicMonitor: false)),
  ]
  let routes: [(String, String?, Bool, Int, Bool, Route)] = [
    ("only music", nil, true, 0, false, Route(music: "Laptop + Speaker", musicNext: "All three", main: "Laptop", mainNext: "Monitor")),
    ("only music, one tap", nil, true, 1, false, Route(music: "All three", musicNext: "Laptop + Speaker", main: "Laptop", mainNext: "Monitor")),
    ("only music, two taps: back", nil, true, 2, false, Route(music: "Laptop + Speaker", musicNext: "All three", main: "Laptop", mainNext: "Monitor")),
    ("only music, no speaker", nil, false, 0, false, Route(music: "Laptop + Monitor", musicNext: "Laptop only", main: "Laptop", mainNext: "Monitor")),
    ("video", "com.apple.WebKit.GPU", true, 0, false, Route(music: "Speaker", musicNext: "Monitor", main: "Laptop", mainNext: "Monitor")),
    ("video, music moved", "com.apple.WebKit.GPU", true, 1, false, Route(music: "Monitor", musicNext: "Speaker", main: "Laptop", mainNext: "Monitor")),
    ("call", "us.zoom.xos", true, 0, false, Route(music: "Speaker", musicNext: "Silent", main: "Laptop", mainNext: "Monitor")),
    ("video moved to the monitor: music gets the laptop back", "com.apple.WebKit.GPU", true, 0, true, Route(music: "Laptop + Speaker", musicNext: "Speaker only", main: "Monitor", mainNext: "Laptop")),
    ("video on the monitor, no speaker: no music on the monitor", "com.apple.WebKit.GPU", false, 0, true, Route(music: "Laptop only", musicNext: "Silent", main: "Monitor", mainNext: "Laptop")),
  ]
  for (n, m, b, mm, vm, want) in routes { let got = route(main: m, speaker: b, musicStep: mm, mainMoved: vm); check("move: \(n)", got == want, got) }
  for (n, b, spk, want) in plans { let got = plan(b, speaker: spk); check(n, got == want, got) }
  check("short names fit the knob's screen", nice("com.apple.WebKit.GPU") == "Safari" && nice("us.zoom.xos") == "Zoom" && nice("org.example.averyveryverylongname").count <= 10, nice("org.example.averyveryverylongname"))
  exit(bad == 0 ? 0 : 1)
}

if CommandLine.arguments.contains("--devices") { // read only: what Desk Sound would use
  let mon = monitorDevice()
  print("Sound outputs (name | id | kind):")
  for d in list(kAudioHardwarePropertyDevices) where hasOutput(d) {
    let uid = text(d, kAudioDevicePropertyDeviceUID), t = number(d, kAudioDevicePropertyTransportType)
    let kind = t == kAudioDeviceTransportTypeBuiltIn ? "built in" : isScreen(d) ? "screen" : t == kAudioDeviceTransportTypeAirPlay ? "AirPlay" : t == kAudioDeviceTransportTypeBluetooth ? "Bluetooth" : t == kAudioDeviceTransportTypeVirtual ? "virtual" : "other"
    print("  \(text(d, kAudioObjectPropertyName)) | \(uid) | \(kind)\(uid == LAPTOP ? "   <- laptop" : "")\(d == mon ? "   <- monitor" : "")")
  }
  if mon == nil { print(MONITOR.isEmpty ? "No HDMI or DisplayPort output found: set \"monitor\" in config.json to one of the names above." : "No output named \"\(MONITOR)\": check \"monitor\" in config.json.") }
  if !list(kAudioHardwarePropertyDevices).contains(where: { text($0, kAudioDevicePropertyDeviceUID) == LAPTOP }) { print("No built-in laptop speakers: Desk Sound needs a MacBook.") }
  exit(0)
}

// ---- doing it --------------------------------------------------------------------

/// One app that has the speakers open, and a meter on it.
final class Source {
  let id: AudioObjectID, app: String, level = UnsafeMutablePointer<Float>.allocate(capacity: 1)
  let loud = Loudness()
  var sound = Sound(), meter: Tap?
  init(_ id: AudioObjectID, _ app: String) {
    self.id = id; self.app = app; level.pointee = 0
  }
  /// Measure it. Without music there's nothing to weigh it against, so then having the speakers open is enough.
  func listen(_ on: Bool, fresh: Bool) {
    guard on != (meter != nil) else { return }
    if fresh { sound = Sound() }
    guard on else { meter?.stop(); meter = nil; return }
    let level = level, loud = loud
    meter = Tap(CATapDescription(stereoMixdownOfProcesses: [id]), name: "Desk Sound meter", outputs: [LAPTOP]) { _, i, _, o, _ in
      for b in UnsafeMutableAudioBufferListPointer(o) { if let m = b.mData { memset(m, 0, Int(b.mDataByteSize)) } }
      level.pointee = max(level.pointee, peak(i)); add(loud, i) }
  }
}
func appName(_ id: AudioObjectID) -> String {
  let b = text(id, kAudioProcessPropertyBundleID)
  if !b.isEmpty { return b }
  var n = [CChar](repeating: 0, count: 4096)
  return proc_name(pid_t(bitPattern: number(id, kAudioProcessPropertyPID)), &n, 4096) > 0 ? String(cString: n) : "app \(id)"
}

var sources: [DispatchSourceSignal] = []
var copy: Tap?, copied: [AudioObjectID] = []
func stopCopy() { copy?.stop(); copy = nil; copied = [] }
var music: Tap?, muted = false, tapped: [AudioObjectID] = [], monitor = "", silentTicks = 0, backTicks = 0, wait = 0.0, retry = 0.0, saidMusic = ""
var apps: [AudioObjectID: Source] = [:], extras: Tap?, extraIds: [AudioObjectID] = [], said = ""
let dt = 0.25
var musicStep = 0, mainMoved = false, place = "", placeNew = "", placeSince = 0.0, lastPlay = 0.0, shown = ""
func pressed() -> String { (try? String(contentsOf: dir.appendingPathComponent("press"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
var lastPress = pressed()
func show(_ d: [String: Any]) { // for the Stream Deck
  guard let j = try? JSONSerialization.data(withJSONObject: d, options: .sortedKeys), let t = String(data: j, encoding: .utf8), t != shown else { return }
  shown = t; try? j.write(to: dir.appendingPathComponent("state.json"), options: .atomic)
}
func say(_ s: String) {
  guard s != said else { return }
  said = s; log(s)
}
func stopMusic(_ why: String) { music?.stop(); music = nil; muted = false; tapped = []; saidMusic = why }
func stopExtras() { extras?.stop(); extras = nil; extraIds = [] }
/// Tells In Step whether another sound has the laptop, and how loud both are. Every 2 s while it does.
var told = "", toldAt = 0.0
func tell(_ mode: String, voice: Double? = nil, music: Double? = nil) {
  let now = ProcessInfo.processInfo.systemUptime
  guard mode != told || now - toldAt >= (mode == "alone" ? 30 : 2) else { return }
  told = mode; toldAt = now
  var d = ["mode": mode]
  if let voice { d["voice"] = String(format: "%.1f", voice) }
  if let music { d["music"] = String(format: "%.1f", music) }
  DistributedNotificationCenter.default().postNotificationName(.init("com.gauraangmalik.musicandsound.balance"), object: nil, userInfo: d, deliverImmediately: true)
}
func stopAll(_ why: String) { tell("alone"); musicStep = 0; mainMoved = false; place = ""; placeNew = ""; show(["state": why]); stopMusic(""); stopCopy(); stopExtras(); apps.values.forEach { $0.meter?.stop() }; apps = [:]; say(why) }
/// A copy of the music for the monitor only; the music itself plays on as it is.
func copyPlayer() -> AudioDeviceIOBlock {
  var gain: Float = 0
  return { _, input, _, output, _ in
    let outs = UnsafeMutableAudioBufferListPointer(output)
    for b in outs { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
    guard let t = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).last, let src = t.mData?.assumingMemoryBound(to: Float.self),
          outs.count >= 2, let mon = outs[1].mData?.assumingMemoryBound(to: Float.self) else { return }
    let ic = Int(t.mNumberChannels), mc = Int(outs[1].mNumberChannels), want: Float = 0.7, step = 1 / (FADE_S * 48000)
    for f in 0..<min(Int(t.mDataByteSize) / 4 / ic, Int(outs[1].mDataByteSize) / 4 / mc) {
      gain = gain < want ? min(want, gain + step) : max(want, gain - step)
      for c in 0..<min(2, mc) { mon[f * mc + c] = max(-1, min(1, src[f * ic + min(c, ic - 1)] * gain)) }
    }
  }
}
func startMusic(_ p: [AudioObjectID], mute: Bool) {
  music?.stop()
  shared.musicPeak.pointee = 0
  let d = CATapDescription(stereoMixdownOfProcesses: p); d.muteBehavior = mute ? .mutedWhenTapped : .unmuted
  music = mute ? Tap(d, name: "Desk Sound Music", outputs: [LAPTOP, monitor], player())
    : Tap(d, name: "Desk Sound check", outputs: [LAPTOP]) { _, i, _, o, _ in
        for b in UnsafeMutableAudioBufferListPointer(o) { if let m = b.mData { memset(m, 0, Int(b.mDataByteSize)) } }
        shared.musicPeak.pointee = max(shared.musicPeak.pointee, peak(i)) }
  muted = mute && music != nil
}
func tick() {
  let now = ProcessInfo.processInfo.systemUptime
  if now < wait { return }
  guard text(number(sys, kAudioHardwarePropertyDefaultOutputDevice), kAudioDevicePropertyDeviceUID) == LAPTOP else { return stopAll("off: the Mac's sound isn't on the laptop speakers") }
  guard let screen = monitorUID() else { return stopAll(MONITOR.isEmpty ? "off: no monitor with speakers (HDMI or DisplayPort)" : "off: no sound output named \(MONITOR)") }
  if screen != monitor { stopAll("starting"); monitor = screen }

  // Music, and Apple's AirPlay process that plays it here while the speaker is on.
  let app = musicPid().map(process) ?? 0, air = target == nil ? airplay() : 0
  let airOn = app != 0 && air != 0 && number(air, kAudioProcessPropertyIsRunning) == 1
  let playing = airOn || (app != 0 && number(app, kAudioProcessPropertyIsRunningOutput) == 1)
  let speaker = airOn || CommandLine.arguments.contains("--speaker")

  // Everyone else with the speakers open. One alone needs no help, so nothing is measured then.
  let alive = list(kAudioHardwarePropertyProcessObjectList), me = process(getpid()), alerts = alive.filter { appName($0).contains("systemsoundserverd") }
  let open = alive.filter { ![app, air, me].contains($0) && !alerts.contains($0) && number($0, kAudioProcessPropertyIsRunningOutput) == 1 }
  if playing || open.count > 1 || apps.values.contains(where: { $0.sound.busy && !open.contains($0.id) }) {
    for id in open where apps[id] == nil { apps[id] = Source(id, appName(id)) }
    for s in apps.values { s.listen(true, fresh: !mainMoved) }
  } else { // one sound and no music: nothing to weigh up, only shown so it can be moved
    for s in apps.values { s.listen(false, fresh: false) }
    for id in open where apps[id] == nil { apps[id] = Source(id, appName(id)) }
  }
  for (id, s) in apps {
    s.sound.step(now, loud: s.meter == nil ? open.contains(id) : s.level.pointee > LOUD, open: open.contains(id), dt: dt); s.level.pointee = 0
    if !s.sound.busy && !open.contains(id) { s.meter?.stop(); apps[id] = nil }
  }
  let busy = apps.values.filter { $0.sound.busy }
  let key = { (s: Source) in "\(s.app)#\(s.id)" }
  let p = plan(busy.map { (key($0), $0.sound.since) }, speaker: speaker)
  shared.follow.pointee = followGain()
  // Your own move: ends when the main sound changes or ends, or the speaker comes or goes (for 5 s, not between two songs).
  if playing { lastPlay = now }
  let mainApp = p.main.map { String($0.split(separator: "#")[0]) }
  let here = "\(p.main ?? "-")|\(playing ? (speaker ? "speaker" : "none") : String(place.split(separator: "|").last ?? "none"))"
  if here != placeNew { placeNew = here; placeSince = now }
  if place.isEmpty { place = here }
  if here != place, (p.main ?? "-") != place.split(separator: "|").first.map(String.init) || now - placeSince >= 5 {
    if musicStep > 0 || mainMoved { log("your move ended: things changed") }
    place = here; musicStep = 0; mainMoved = false
  }
  if musicStep > 0 && !playing && now - lastPlay > 60 { musicStep = 0 }
  let press = pressed()
  if press != lastPress {
    lastPress = press
    let w = press.split(separator: " ")
    if w.count == 2, let t = Double(w[1]), abs(Date().timeIntervalSince1970 - t) < 5 {
      if w[0] == "music" && playing { musicStep = (musicStep + 1) % places(main: mainApp, speaker: speaker, mainMoved: mainMoved).count }
      if w[0] == "main" && p.main != nil { mainMoved.toggle(); musicStep = 0 }
      log("pressed: \(w[0])")
    }
  }
  let r = route(main: mainApp, speaker: speaker, musicStep: musicStep, mainMoved: mainMoved)
  let onLaptop = r.music.contains("Laptop"), onMonitor = r.music.contains("Monitor"), all = r.music == "All three", speakerSilent = speaker && !all && !r.music.contains("Speaker")
  if p.main == nil { shared.musicLoud.reset() }
  if playing && speakerSilent { tell("silent") }
  else if !mainMoved, let m = busy.first(where: { key($0) == p.main }), playing, speaker { tell("voice", voice: m.loud.db, music: muted ? shared.musicLoud.db : nil) } else { tell("alone") }

  // Extras, and alerts while something has the laptop, go to the monitor.
  var ids = busy.filter { (p.extras.contains(key($0)) || (mainMoved && key($0) == p.main)) && alive.contains($0.id) }.map(\.id).sorted()
  if p.main != nil && (playing || !ids.isEmpty) { ids = (ids + alerts).sorted() }
  if ids != extraIds || (extras == nil && !ids.isEmpty && now > retry) {
    stopExtras()
    if !ids.isEmpty {
      let d = CATapDescription(stereoMixdownOfProcesses: ids); d.muteBehavior = .mutedWhenTapped
      extras = Tap(d, name: "Desk Sound extras", outputs: [LAPTOP, monitor], extrasPlayer())
    }
    extraIds = ids; retry = now + 3
  }

  let parts = [app, air].filter { $0 != 0 }
  if !(playing && all) || parts != copied { if copy != nil { stopCopy() } }
  if playing && all && copy == nil && now > retry {
    let c = CATapDescription(stereoMixdownOfProcesses: parts); c.muteBehavior = .unmuted
    copy = Tap(c, name: "Desk Sound copy", outputs: [LAPTOP, monitor], copyPlayer()); copied = parts
    if copy == nil { retry = now + 3 }
  }
  if !playing { if music != nil { stopMusic("") }; saidMusic = "" }
  else if all || (speaker && onLaptop && !onMonitor) { // nothing to do: Music plays on the laptop and the speaker by itself
    if muted { shared.laptopOn.pointee = 1; shared.monitorOn.pointee = 0; backTicks += 1 } // fade back in first
    if !muted || backTicks > 3 { if music != nil { stopMusic("") }; saidMusic = all ? "laptop + speaker + monitor (your move)" : "laptop + speaker" }
  } else {
    backTicks = 0
    let want = [app, air].filter { $0 != 0 }
    if want != tapped {
      stopMusic("starting"); tapped = want; silentTicks = 0
      startMusic(want, mute: false)
      if music == nil { stopAll("off: couldn't listen to Music"); wait = now + 30; return }
    } else if !muted {
      if shared.musicPeak.pointee > LOUD { // sound really comes through: take over
        shared.laptopOn.pointee = 1; shared.monitorOn.pointee = 0; shared.lag.pointee = speaker ? 0 : Int(LAG_MS * 48) // as it was, then fade
        startMusic(want, mute: true)
        if !muted { stopAll("off: couldn't play on the monitor"); wait = now + 30; return }
      } else { silentTicks += 1; if silentTicks == 40 { saidMusic = "no sound from Music (or no permission: Privacy & Security > Screen & System Audio Recording)" } }
    }
    if muted {
      shared.laptopOn.pointee = onLaptop ? 1 : 0; shared.monitorOn.pointee = onMonitor ? 1 : 0
      saidMusic = r.music + (musicStep > 0 ? " (your move)" : "")
    }
  }
  var d: [String: Any] = ["state": "on", "playing": playing]
  if playing { d["music"] = ["now": r.music, "next": r.musicNext] }
  if let m = mainApp { d["main"] = ["app": nice(m), "now": r.main, "next": r.mainNext] }
  show(d)
  let short = { (k: String) in String(k.split(separator: "#")[0]) }
  say(["music: \(playing ? saidMusic : "off")", p.main.map { "\(r.main): \(short($0))\(mainMoved ? " (your move)" : "")" }, p.extras.isEmpty ? nil : "monitor: \(p.extras.map(short).joined(separator: ", "))"].compactMap { $0 }.joined(separator: " | "))
}
for s in [SIGTERM, SIGINT] { signal(s, SIG_IGN); let src = DispatchSource.makeSignalSource(signal: s, queue: .main); src.setEventHandler { stopAll("stopped"); exit(0) }; src.resume(); sources.append(src) }
log("started (monitor: \(MONITOR.isEmpty ? "the first HDMI or DisplayPort output" : MONITOR), delay \(LAG_MS) ms)")
Timer.scheduledTimer(withTimeInterval: dt, repeats: true) { _ in tick() }
RunLoop.main.run()
