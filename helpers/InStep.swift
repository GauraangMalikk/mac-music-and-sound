// In Step: Apple Music on your AirPlay speaker and this Mac at once, at one level.
// Part of mac-music-and-sound (MIT license). Runs in the background as a LaunchAgent; settings in config.json (see README).
//
//  1. Speakers. When Music starts playing it selects this Mac and your speaker in Music's AirPlay menu, and nothing else.
//     It looks every 4 s for up to 20 s, then waits for the next press of play. It never launches Music, and once the
//     speakers are right it leaves Music alone for the rest of the song.
//  2. In step. One number is your level: the Music knob writes it to the file `level` ("<level> <unix time>"). The speaker
//     gets that level, and this Mac's part in Music is set to match your mix, making up for the Mac's own volume (Core
//     Audio gives it in dB). Your mix is the balance you had the first time In Step looked; move this Mac's slider in
//     Music's AirPlay menu and that becomes the new mix. Moving the speaker's slider in Music sets your level.
//     This happens on each turn of the knob, when a dip ends, and when you move a slider in Music. Not when only the
//     Mac's volume moves.
//  3. Dips. While Desk Sound reports another sound on the Mac (a video, a call), the speaker goes a little lower, more
//     under a quiet voice, less under a loud one, never above your level. It returns to your level when that ends.
//     A move you make in Music while dipped is not taken as your level.
//  4. Popups. Closes two Music alerts: "An error occurred while connecting to the AirPlay device" and the
//     one-device-at-a-time message. Needs Accessibility access. Only dialogs whose text matches are touched, only with a
//     harmless button (OK / Cancel / Close / Not Now / Dismiss / Done), and each one is logged.
//
// Tests: `InStep --check` (the rules) and `MUSICANDSOUND_DIR=<empty folder> InStep --sim` (a play-through with a
// stand-in for Music; it never talks to the real one).

import AppKit
import ApplicationServices
import Foundation
import CoreAudio

// ------------------------------------------------------------------ settings --

let dataDir = ProcessInfo.processInfo.environment["MUSICANDSOUND_DIR"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MusicAndSound")
struct Config { var speaker = "", speakerDb = 0.57, laptopDb = 0.4, dip = -5.7 }
func loadConfig() -> Config {
    var c = Config()
    guard let d = try? Data(contentsOf: dataDir.appendingPathComponent("config.json")),
          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return c }
    c.speaker = (j["speaker"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if let v = j["speakerDbPerStep"] as? Double, v > 0.05, v < 3 { c.speakerDb = v }
    if let v = j["laptopDbPerStep"] as? Double, v > 0.05, v < 3 { c.laptopDb = v }
    if let v = j["dipDb"] as? Double, v <= 0, v > -40 { c.dip = v }
    return c
}
let config = loadConfig()
let speakerName = config.speaker
/// For an AppleScript string literal.
let quotedSpeaker = "\"" + speakerName.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""

let searchInterval: TimeInterval = 4   // seconds between tries while searching
let maxMisses = 5                      // 5 tries x 4 s = give up after 20 s

let script = """
tell application "Music"
    set comp to (first AirPlay device whose kind is computer)
    set wanted to {}
    set wantedNames to {}
    if available of comp then
        set end of wanted to comp
        set end of wantedNames to name of comp
    end if
    set found to false
    try
        set spk to AirPlay device \(quotedSpeaker)
        if available of spk then
            set end of wanted to spk
            set end of wantedNames to name of spk
            set found to true
        end if
    end try
    if (count of wanted) is 0 then return "missing"
    set ok to true
    repeat with d in AirPlay devices
        set shouldBe to (wantedNames contains (name of d))
        if (selected of d) is not shouldBe then set ok to false
    end repeat
    if not ok then set current AirPlay devices to wanted
    if not found then return "missing"
    if not ok then return "fixed"
    return "ok"
end tell
"""

enum Mode { case idle, searching }
var mode = Mode.idle
var misses = 0

func log(_ msg: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write("\(ts) \(msg)\n".data(using: .utf8)!)
}

func musicApp() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").first
}

func musicIsRunning() -> Bool { musicApp() != nil }

func musicIsPlaying() -> Bool {
    guard musicIsRunning() else { return false }
    var err: NSDictionary?
    let r = NSAppleScript(source: "tell application \"Music\" to return (player state is playing) as text")?
        .executeAndReturnError(&err)
    return r?.stringValue == "true"
}

/// nil = Music returned an error (already logged).
func enforce() -> String? {
    var err: NSDictionary?
    let result = NSAppleScript(source: script)?.executeAndReturnError(&err)
    if let err = err {
        log("error \(err[NSAppleScript.errorNumber] ?? "?"): \(err[NSAppleScript.errorMessage] ?? err)")
        return nil
    }
    return result?.stringValue
}

func check() {
    // Never launch Music ourselves; stop once playback stops.
    guard musicIsRunning(), musicIsPlaying() else { mode = .idle; return }
    switch enforce() {
    case "missing":
        misses += 1
        if misses >= maxMisses {
            mode = .idle
            log("\(speakerName) not found \(maxMisses) times in a row; giving up until next play")
        }
    case "fixed":
        log("selected outputs (this Mac if available + \(speakerName))")
        mode = .idle
    case "ok":
        mode = .idle
    case nil:
        // Each failed attempt can make Music show an alert; don't repeat it.
        mode = .idle
        log("Music refused the change; not retrying until next play")
        scanSoon()
    default:
        // Music didn't answer properly (busy, quitting); count it as a miss.
        misses += 1
        if misses >= maxMisses { mode = .idle }
    }
}

func startSearching() {
    mode = .searching
    misses = 0
    check()
}

// ------------------------------------------------- unwanted Music popups --

let harmlessButtons: Set<String> = ["ok", "cancel", "close", "not now", "dismiss", "done"]

func isUnwanted(_ text: String) -> Bool {
    let t = text.lowercased()
    return (t.contains("airplay") && t.contains("error"))
        || t.contains("another device") || t.contains("other device")
        || t.contains("one device") || t.contains("only one")
}

func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}

func children(_ el: AXUIElement) -> [AXUIElement] {
    (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

/// All static text and buttons under el (dialogs are small; depth-limited).
func collect(_ el: AXUIElement, depth: Int = 0, texts: inout [String], buttons: inout [AXUIElement]) {
    guard depth < 8 else { return }
    let role = attr(el, kAXRoleAttribute) as? String ?? ""
    if role == kAXStaticTextRole, let v = attr(el, kAXValueAttribute) as? String { texts.append(v) }
    if role == kAXButtonRole { buttons.append(el) }
    for c in children(el) { collect(c, depth: depth + 1, texts: &texts, buttons: &buttons) }
}

func scanMusicDialogs() {
    guard AXIsProcessTrusted(), let app = musicApp() else { return }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    for win in (attr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        // Alerts are their own dialog windows or sheets; the main window is never touched.
        let sub = attr(win, kAXSubroleAttribute) as? String ?? ""
        var candidates: [AXUIElement] = []
        if sub == kAXDialogSubrole || sub == kAXSystemDialogSubrole { candidates.append(win) }
        candidates += children(win).filter { (attr($0, kAXRoleAttribute) as? String) == kAXSheetRole }
        for dlg in candidates {
            var texts: [String] = []
            var buttons: [AXUIElement] = []
            collect(dlg, texts: &texts, buttons: &buttons)
            let text = texts.joined(separator: " ")
            guard isUnwanted(text) else {
                if !text.isEmpty { log("left a Music dialog alone: \(text)") }
                continue
            }
            let button = buttons.first {
                harmlessButtons.contains(((attr($0, kAXTitleAttribute) as? String) ?? "").lowercased())
            }
            if let button, AXUIElementPerformAction(button, kAXPressAction as CFString) == .success {
                log("closed Music popup: \(text)")
            } else {
                let titles = buttons.map { (attr($0, kAXTitleAttribute) as? String) ?? "?" }
                log("matched a Music popup but no safe button (\(titles)): \(text)")
            }
        }
    }
}

func scanSoon() {
    for delay in [0.3, 1.5] {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { scanMusicDialogs() }
    }
}

// Watch Music for new windows/sheets; reattached whenever Music relaunches.
var observer: AXObserver?
var observedPid: pid_t = 0
var warnedNoAccess = false

func attachObserver() {
    guard let app = musicApp() else { observedPid = 0; return }
    guard AXIsProcessTrusted() else {
        if !warnedNoAccess {
            log("no Accessibility access yet - can't close Music popups (System Settings > Privacy & Security > Accessibility)")
            warnedNoAccess = true
        }
        return
    }
    let pid = app.processIdentifier
    guard pid != observedPid else { return }
    var obs: AXObserver?
    guard AXObserverCreate(pid, { _, _, _, _ in scanSoon() }, &obs) == .success, let obs else { return }
    let appEl = AXUIElementCreateApplication(pid)
    AXObserverAddNotification(obs, appEl, kAXWindowCreatedNotification as CFString, nil)
    AXObserverAddNotification(obs, appEl, kAXSheetCreatedNotification as CFString, nil)
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
    observer = obs
    observedPid = pid
    log("watching Music (pid \(pid)) for popups")
    scanMusicDialogs() // anything already showing
}

// ------------------------------------------------------------------- dips --
// Under a voice the speaker dips by `DIP` dB at a normal loudness (about -4 dB voice minus music), more under a quiet
// voice and less under a loud one, never above your level. Volume steps in Music are not linear in dB: SPEAKER is the
// speaker's dB per step, PART this Mac's part in Music, measured by ear on the test setup (see README).
struct Balance {
    static var DIP = -5.7, SPEAKER = 0.57, PART = 0.4
    var voice = 0.0                         // a remembered change of the dip, dB
    /// The speaker's level under a voice, 0-100. yours: its level without one. loud: both in dBFS as Desk Sound hears them.
    func speaker(yours: Double, loud: (voice: Double, music: Double)?, part: Double) -> Double {
        if yours < 1 { return 0 }
        // Voice minus music before Music's own level: usually about -4 dB; limited so an odd reading can't jump far.
        let apart = loud.map { max(-12, min(-4 - Balance.DIP, $0.voice - ($0.music + (100 - part) * Balance.PART))) } ?? -4
        return max(1, min(yours, 85, yours + (apart + 4 + Balance.DIP + voice) / Balance.SPEAKER)) // a dip, never a lift
    }
}
if CommandLine.arguments.contains("--check") {
    var bad = 0
    func check(_ n: String, _ ok: Bool, _ got: Double) { print(ok ? "ok    \(n): \((got * 10).rounded() / 10)" : "WRONG \(n): \(got)"); if !ok { bad += 1 } }
    let b = Balance()
    let v = b.speaker(yours: 44, loud: nil, part: 65); check("a voice: 44 dips about 10 steps", abs(v - 34) < 0.1, v)
    let q = b.speaker(yours: 44, loud: (-30, -32), part: 65); check("a quiet voice: lower", q < v, q)
    let l = b.speaker(yours: 44, loud: (-14, -32), part: 65); check("a loud one: no dip, never above yours", abs(l - 44) < 0.1, l)
    check("speaker off stays off", b.speaker(yours: 0, loud: nil, part: 65) == 0, 0)
    var up = Balance(); up.voice = 2.85; let u = up.speaker(yours: 34, loud: nil, part: 65); check("a voice never lifts the music above yours", u <= 34, u)
    exit(bad == 0 ? 0 : 1)
}
Balance.DIP = config.dip; Balance.SPEAKER = config.speakerDb; Balance.PART = config.laptopDb

enum Why: String { case none, voice, silent }
var balance = Balance(), why = Why.none, loudNow: (voice: Double, music: Double)?, heardAt = Date.distantPast
var yours = 44.0, part = 65.0, away = false      // your own levels (read from Music at the first look), and whether the speaker is away from them
var speakerAt: Double?, pausedUntil = Date.distantPast, nextLook = Date.distantPast, handsOff = Date.distantPast, moving = false, lastSaid = ""
/// A turn of the knob changes the music at once, but the 15 s average only slowly: until it has caught up, the last good reading counts.
var used: (voice: Double, music: Double)?, usedPart = 65.0, partNow = 65.0, seenPart = -1.0, steadyFrom = Date.distantPast
let balanceFile = dataDir.appendingPathComponent("balance.json")
func loadBalance() {
    guard let d = try? Data(contentsOf: balanceFile), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Double] else { return }
    balance.voice = min(0, j["voice"] ?? 0); part = j["part"] ?? part; yours = j["yours"] ?? yours; away = j["away"] == 1
    if let m = j["mix"] { mix = m; mixMac = j["mixMac"] ?? mixMac }
}
func saveBalance() {
    var d = ["voice": balance.voice, "part": part, "yours": yours, "away": away ? 1 : 0]
    if !mix.isNaN { d["mix"] = mix; d["mixMac"] = mixMac }
    try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    try? JSONSerialization.data(withJSONObject: d).write(to: balanceFile, options: .atomic)
}
var compiled: [String: NSAppleScript] = [:]
let simulating = CommandLine.arguments.contains("--sim") // never a real Music call then
func music(_ lines: String, keep: Bool = false) -> String? {
    if simulating { print("WRONG  a real Music call in the simulator: \(lines.prefix(60))"); exit(3) }
    var err: NSDictionary?
    let s = compiled[lines] ?? NSAppleScript(source: "tell application \"Music\"\n\(lines)\nend tell")
    if keep { compiled[lines] = s }
    let r = s?.executeAndReturnError(&err)
    if let err { pausedUntil = Date().addingTimeInterval(60); log("balance: Music said \(err[NSAppleScript.errorNumber] ?? "?"); waiting a minute"); return nil }
    return r?.stringValue
}
let readLevels = "try\nset b to AirPlay device \(quotedSpeaker)\nif not (selected of b) then return \"off\"\non error\nreturn \"off\"\nend try\nreturn \"\" & (sound volume of b) & \" \" & (sound volume of (first AirPlay device whose kind is computer))"
/// Music usually lands one below the number it is given, so it gets one more; a miss is corrected once. Returns where it landed.
func setLevel(_ device: String, _ v: Double) -> Double? {
    func put(_ n: Int) -> Double? { music("set d to \(device)\nset sound volume of d to \(n)\nreturn \"\" & (sound volume of d)").flatMap { Double($0) } }
    let first = v < 0.5 ? 0 : min(100, Int(v.rounded()) + 1)
    guard let got = put(first) else { return nil }
    return got == v.rounded() || v < 0.5 ? got : put(max(0, min(100, first + Int(v.rounded() - got))))
}

// ---------------------------------------------------------------- in step --

var mix = Double.nan, mixMac = -28.0 // dB: this Mac's part, with the Mac's volume, minus the speaker; and the Mac's dB then (a guess until the first look)
let levelFile = dataDir.appendingPathComponent("level")
var levelSeen = ""
var clock: () -> Date = { Date() }
var musicRunning: () -> Bool = { musicIsRunning() }
var levelText: () -> String? = { try? String(contentsOf: levelFile, encoding: .utf8) }
/// The Mac's volume in dB on its sound output; nil when muted or without a volume.
func macDb() -> Double? {
    func at(_ s: AudioObjectPropertySelector, _ e: UInt32 = 0, _ sc: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: sc, mElement: e) }
    var d = AudioObjectID(0), n = UInt32(4), a = at(kAudioHardwarePropertyDefaultOutputDevice, 0, kAudioObjectPropertyScopeGlobal)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &d) == 0 else { return nil }
    var muted: UInt32 = 0; a = at(kAudioDevicePropertyMute); n = 4
    if AudioObjectGetPropertyData(d, &a, 0, nil, &n, &muted) == 0, muted == 1 { return nil }
    for e: UInt32 in [0, 1] {
        var v: Float32 = 0; a = at(kAudioDevicePropertyVolumeScalar, e); n = 4
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == 0 else { continue }
        a = at(kAudioDevicePropertyVolumeScalarToDecibels, e); n = 4
        if AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == 0 { return v.isFinite ? max(-80, Double(v)) : -80 }
    }
    return nil
}
var sysDbNow: () -> Double? = { macDb() }
/// This Mac's part in Music that matches the speaker at `level`, at your mix.
func partFor(_ level: Double, mac: Double?) -> Double {
    guard level >= 1, !mix.isNaN else { return level >= 1 ? part : 0 }
    return max(1, min(100, ((mix + level * Balance.SPEAKER - (mac ?? mixMac)) / Balance.PART).rounded()))
}
func newMix(speaker: Double, part p: Double, mac: Double?) { mixMac = mac ?? mixMac; mix = p * Balance.PART + mixMac - speaker * Balance.SPEAKER }
enum Speakers { case failed, noSpeaker, on(speaker: Double, part: Double) }
var readSpeakers: () -> Speakers = {
    guard let t = music(readLevels, keep: true) else { return .failed }
    let n = t.split(separator: " ").compactMap { Double($0) }
    return n.count == 2 ? .on(speaker: n[0], part: n[1]) : .noSpeaker
}
var setSpeaker: (Double) -> Double? = { setLevel("AirPlay device \(quotedSpeaker)", $0) }
var setPart: (Double) -> Double? = { setLevel("first AirPlay device whose kind is computer", $0) }
/// A turn of the Music knob: your level, the speaker at it (or under it, while dipped), this Mac in step.
func applyLevel(_ level: Double) {
    guard case let .on(s0, p0) = readSpeakers() else { log("in step: level \(Int(level)), but the speaker isn't playing"); return }
    if mix.isNaN { newMix(speaker: s0, part: p0, mac: sysDbNow()) }
    yours = level
    let s = why == .silent ? 0 : why == .voice ? balance.speaker(yours: level, loud: used, part: usedPart) : level
    let p = partFor(level, mac: sysDbNow())
    if abs(s - s0) >= 1, let got = setSpeaker(s) { speakerAt = got } else { speakerAt = s0 }
    if abs(p - p0) >= 1, let got = setPart(p) { partNow = got }
    part = p
    if why == .none { away = false }
    let now = clock(); moving = false; handsOff = now.addingTimeInterval(1.5); nextLook = now.addingTimeInterval(2)
    saveBalance()
    log("in step: your level \(Int(level)): speaker \(Int(speakerAt ?? s)), this Mac \(Int(p))\(why == .none ? "" : " (\(why.rawValue))")")
}
/// A new number from the knob, once.
func knob() -> Double? {
    guard let t = levelText(), t != levelSeen else { return nil }
    levelSeen = t
    return t.split(separator: " ").first.flatMap { Double($0) }.map { max(0, min(100, $0.rounded())) }
}

/// Music's answers are waited for with the run loop open, so Desk Sound's next message can arrive halfway a step. One step
/// at a time, each with the `why` it began with.
var inStep = false
func balanceTick() {
    guard !inStep else { return }
    inStep = true; defer { inStep = false }
    if why != .none && clock().timeIntervalSince(heardAt) > 10 { why = .none; loudNow = nil; log("balance: Desk Sound went quiet") }
    if musicRunning(), clock() > pausedUntil, let level = knob() { applyLevel(level); return }
    balanceStep(why)
}
func balanceStep(_ why: Why) {
    let now = clock()
    guard lastState == "Playing", mode == .idle, now > pausedUntil, musicRunning() else { speakerAt = nil; return }
    if now < handsOff { return } // you may still be turning
    if abs(partNow - seenPart) >= 2 { if seenPart >= 0 { steadyFrom = now.addingTimeInterval(25) }; seenPart = partNow }
    if loudNow == nil { used = nil } else if now > steadyFrom { used = loudNow; usedPart = partNow }
    let want = why == .silent ? 0 : why == .voice ? balance.speaker(yours: yours, loud: used, part: usedPart) : yours
    // Nothing going on: the level is yours. Only look at it now and then, to know where to go back to.
    let far = why != .none || away ? speakerAt.map { abs($0 - want) >= (moving ? 1 : why == .voice ? 3 : 2) } ?? true : false
    guard far || now >= nextLook else { return }
    let read = readSpeakers()
    if case .failed = read { speakerAt = nil; return }
    nextLook = now.addingTimeInterval(2)
    guard case let .on(ns, np) = read else { speakerAt = nil; return } // the speaker isn't on
    partNow = np
    if mix.isNaN { // the first look: the balance you have now becomes your mix
        if why == .none && !away { yours = ns; part = np }
        newMix(speaker: yours, part: part, mac: sysDbNow()); speakerAt = ns; saveBalance()
        log("in step: your mix is the speaker at \(Int(yours)) with this Mac at \(Int(part))")
        if why == .none && !away { return }
    }
    if why == .none && !away {
        speakerAt = ns; moving = false
        if abs(ns - yours) >= 2 { // you moved the speaker (or Music's overall volume) in Music: your level now, this Mac follows
            yours = ns; let p = partFor(yours, mac: sysDbNow())
            if abs(p - np) >= 2 { _ = setPart(p) }
            part = p; saveBalance(); log("in step: you set the speaker to \(Int(ns)) in Music; this Mac \(Int(p))")
        } else if abs(np - part) >= 2 { // you moved this Mac's slider: a new mix
            newMix(speaker: yours, part: np, mac: sysDbNow()); part = np; saveBalance()
            log("in step: new mix, this Mac \(Int(np)) with the speaker at \(Int(yours))")
        }
        return
    }
    if !away { away = true; moving = true; yours = ns; part = np; speakerAt = ns; saveBalance() }
    let from = ns, step = want == 0 ? -from : max(-6, min(from < 2 ? 15 : 6, want - from)), to = abs(want - from) < (moving ? 1 : 2) ? from : (from + step).rounded()
    speakerAt = from
    if to != from, let got = setSpeaker(to) { speakerAt = got }
    moving = abs(want - (speakerAt ?? want)) >= 1.5 // one off is as close as Music gets
    guard !moving else { return }
    if why == .none { // back to your level, and this Mac back in step (the Mac's volume may have moved meanwhile, as in a call)
        let p = partFor(yours, mac: sysDbNow())
        if abs(np - p) >= 2 { _ = setPart(p) }
        part = p; away = false; saveBalance()
    }
    let s = "balance: speaker \(Int(speakerAt ?? 0)), \(why == .voice ? "under a voice (yours: \(Int(yours)))" : why == .silent ? "music moved away" : "back to yours")"
    if s != lastSaid { lastSaid = s; log(s) }
}
DistributedNotificationCenter.default().addObserver(forName: .init("com.gauraangmalik.musicandsound.balance"), object: nil, queue: .main) { n in
    let w = Why(rawValue: n.userInfo?["mode"] as? String ?? "") ?? .none // "alone" = none
    heardAt = Date()
    if w != why { why = w; loudNow = nil; moving = true; nextLook = .distantPast }
    if w == .voice, let v = Double(n.userInfo?["voice"] as? String ?? ""), let m = Double(n.userInfo?["music"] as? String ?? "") { loudNow = (v, m) }
}

// ------------------------------------------------------------------ main --

var lastState = ""
// A play-through without Music or speakers: `MUSICANDSOUND_DIR=<empty folder> InStep --sim`. Music is a stand-in that lands where it is told.
if simulating {
    guard ProcessInfo.processInfo.environment["MUSICANDSOUND_DIR"] != nil else { print("--sim needs MUSICANDSOUND_DIR (an empty test folder), so your real files stay as they are"); exit(2) }
    Balance.DIP = -5.7; Balance.SPEAKER = 0.57; Balance.PART = 0.4
    var spk = 37.0, laptop = 41.0, mac: Double? = -27.9, on = true, t = Date(timeIntervalSince1970: 1_800_000_000), knobSays = "", bad = 0
    clock = { t }; musicRunning = { true }; levelText = { knobSays }; sysDbNow = { mac }
    readSpeakers = { on ? .on(speaker: spk, part: laptop) : .noSpeaker }
    setSpeaker = { spk = max(0, min(100, $0.rounded())); return spk }
    setPart = { laptop = max(0, min(100, $0.rounded())); return laptop }
    lastState = "Playing"; mode = .idle; balance = Balance(); balance.voice = -3.42; yours = 44; part = 65; mix = .nan; why = .none; away = false; pausedUntil = .distantPast
    func wait(_ s: Double) { let end = t.addingTimeInterval(s); while t < end { t = t.addingTimeInterval(0.3); if why != .none { heardAt = t }; balanceTick() } }
    func turn(_ to: Double) { knobSays = "\(to) \(t.timeIntervalSince1970)"; wait(1) }
    func voice(_ on: Bool) { why = on ? .voice : .none; heardAt = t; moving = true; nextLook = .distantPast; wait(on ? 12 : 15) }
    func sound(_ db: Double) -> Double { laptop * Balance.PART + db } // how loud this Mac's music is, compared with the speaker
    func check(_ n: String, _ ok: Bool, _ got: Any) { print(ok ? "ok     \(n)" : "WRONG  \(n): \(got)"); if !ok { bad += 1 } }
    wait(3); let ref = sound(-27.9) - spk * Balance.SPEAKER
    check("the first look takes the balance you have as your mix (speaker 37, Mac 41)", spk == 37 && laptop == 41 && yours == 37 && abs(mix - ref) < 0.01, (spk, laptop, mix))
    turn(47); check("knob up 10: both up, in step", spk == 47 && abs(sound(-27.9) - spk * Balance.SPEAKER - ref) < 0.3, (spk, laptop))
    turn(37); check("and back down: where it was", spk == 37 && laptop == 41, (spk, laptop))
    mac = -44.5; wait(5); check("only the Mac's volume turned down: nothing moves", spk == 37 && laptop == 41, (spk, laptop))
    turn(39); check("next turn: this Mac makes up for its lower volume", spk == 39 && abs(sound(-44.5) - spk * Balance.SPEAKER - ref) < 0.3, (spk, laptop))
    mac = -27.9; turn(37); check("Mac back up, next turn: back to 41", spk == 37 && laptop == 41, (spk, laptop))
    turn(0); check("knob all the way down: both silent", spk == 0 && laptop == 0, (spk, laptop))
    turn(37); check("and up again: both back, in step", spk == 37 && laptop == 41, (spk, laptop))
    voice(true); let dipped = spk; check("a voice: the speaker dips", dipped < 30, dipped)
    voice(false); check("voice over: back to 37, not the dipped level", spk == 37 && yours == 37, (spk, yours))
    voice(true); spk = dipped + 3; wait(3); voice(false); check("a stray change while dipped is not taken as yours", spk == 37 && yours == 37, (spk, yours))
    voice(true); turn(31); check("knob turned during a voice: your level changes, the speaker stays under it", yours == 31 && spk < 31, (yours, spk))
    voice(false); check("voice over: the speaker at your new level", spk == 31, spk)
    mac = -54; voice(true); voice(false); check("a call with the Mac turned down: afterwards this Mac is back in step", abs(sound(-54) - spk * Balance.SPEAKER - ref) < 0.3 || laptop == 100, (spk, laptop))
    mac = -27.9; turn(37); check("Mac back up, next turn: speaker 37, Mac 41", spk == 37 && laptop == 41, (spk, laptop))
    laptop = 30; wait(3); check("you moved this Mac's slider in Music: kept", laptop == 30, laptop)
    turn(45); check("a new mix: this Mac stays that much quieter", spk == 45 && abs(laptop - 30 - 8 * Balance.SPEAKER / Balance.PART) <= 1, (spk, laptop))
    turn(37); laptop = 41; wait(3); turn(45); turn(37); check("old mix back: speaker 37, Mac 41", spk == 37 && laptop == 41, (spk, laptop))
    spk = 50; wait(3); check("you moved the speaker's slider in Music: your level, this Mac follows", yours == 50 && laptop > 41, (yours, laptop))
    turn(37); mac = nil; turn(40); check("Mac muted: this Mac follows the speaker only", spk == 40 && abs(laptop - 41 - 3 * Balance.SPEAKER / Balance.PART) <= 1, (spk, laptop))
    mac = -27.9; why = .silent; heardAt = t; nextLook = .distantPast; wait(12); check("music moved away: speaker silent", spk == 0, spk)
    turn(42); check("knob while moved away: stays silent", spk == 0 && yours == 42, (spk, yours))
    why = .none; nextLook = .distantPast; moving = true; wait(15); check("moved back: speaker at your new level", spk == 42, spk)
    on = false; turn(60); check("no speaker: nothing touched here (the knob turns Music itself)", spk == 42, spk)
    exit(bad == 0 ? 0 : 1)
}
guard !speakerName.isEmpty else {
    log("no speaker set: add its name as \"speaker\" in \(dataDir.path)/config.json, then restart In Step")
    exit(0)
}
DistributedNotificationCenter.default().addObserver(
    forName: NSNotification.Name("com.apple.Music.playerInfo"), object: nil, queue: .main
) { note in
    let state = note.userInfo?["Player State"] as? String ?? ""
    // Only a fresh press of play resets the search; track changes don't.
    if state == "Playing" && lastState != "Playing" {
        startSearching()
    } else if state != "Playing" {
        mode = .idle
        scanSoon() // e.g. paused because another device took over
    }
    lastState = state
}

NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
) { note in
    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    if app?.bundleIdentifier == "com.apple.Music" {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { attachObserver() }
    }
}

Timer.scheduledTimer(withTimeInterval: searchInterval, repeats: true) { _ in
    if mode == .searching { check() }
}
// Picks up Accessibility access once granted, and a relaunched Music.
Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in attachObserver() }

loadBalance()
levelSeen = levelText() ?? "" // a number from before this start is not applied again
Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in balanceTick() }
log("started (speaker: \(speakerName))")
// Shows the Accessibility prompt once if access hasn't been granted.
_ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
attachObserver()
if musicIsPlaying() {
    lastState = "Playing"
    startSearching()
}
RunLoop.main.run()
