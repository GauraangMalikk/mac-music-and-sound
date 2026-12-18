// The Mac's sound volume for the Sound knob. Part of mac-music-and-sound (MIT license). Waits for macOS's own messages, never polls.
// Says one JSON line whenever something changes: {"name":"MacBook Pro Speakers","level":50,"muted":false}; level null = no volume control.
// Reads one command per line: "turn 3" (points, also unmutes), "mute" (on/off). Ends when stdin closes.
// install.sh builds it into the plugin's bin folder.
import CoreAudio
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let sys = AudioObjectID(kAudioObjectSystemObject), q = DispatchQueue.main
func addr(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ e: UInt32 = 0) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: scope, mElement: e) }
func get<T>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: inout T) -> Bool {
  var a = a, n = UInt32(MemoryLayout<T>.size); return AudioObjectHasProperty(id, &a) && withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &n, $0) } == 0
}
func put<T>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: T) -> Bool {
  var a = a, v = v; return AudioObjectHasProperty(id, &a) && withUnsafePointer(to: &v) { AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0) } == 0
}
let out = kAudioObjectPropertyScopeOutput
func device() -> AudioObjectID { var d = AudioObjectID(0); _ = get(sys, addr(kAudioHardwarePropertyDefaultOutputDevice), &d); return d }
/// One main volume, or one per channel.
func volumes(_ d: AudioObjectID) -> [AudioObjectPropertyAddress] {
  var v: Float = 0; let main = addr(kAudioDevicePropertyVolumeScalar, out)
  return get(d, main, &v) ? [main] : [1, 2].map { addr(kAudioDevicePropertyVolumeScalar, out, $0) }.filter { get(d, $0, &v) }
}
var said = ""
func say() {
  let d = device(); var level: Float = 0, m: UInt32 = 0, name: Unmanaged<CFString>?
  let has = volumes(d).first.map { get(d, $0, &level) } ?? false
  _ = get(d, addr(kAudioDevicePropertyMute, out), &m); _ = get(d, addr(kAudioObjectPropertyName), &name)
  let j: [String: Any] = ["name": name?.takeRetainedValue() as String? ?? "", "level": has ? Int((level * 100).rounded()) as Any : NSNull(), "muted": m == 1]
  guard let t = try? JSONSerialization.data(withJSONObject: j, options: .sortedKeys), let s = String(data: t, encoding: .utf8), s != said else { return }
  said = s; print(s)
}
var watched = AudioObjectID(0)
let heard: AudioObjectPropertyListenerBlock = { _, _ in say() }
func watch() {
  let d = device(); guard d != watched else { return }
  let what = { (id: AudioObjectID) in volumes(id) + [addr(kAudioDevicePropertyMute, out)] }
  if watched != 0 { for var a in what(watched) { AudioObjectRemovePropertyListenerBlock(watched, &a, q, heard) } }
  watched = d
  for var a in what(d) { AudioObjectAddPropertyListenerBlock(d, &a, q, heard) }
}
var dflt = addr(kAudioHardwarePropertyDefaultOutputDevice)
AudioObjectAddPropertyListenerBlock(sys, &dflt, q) { _, _ in watch(); say() }
watch(); say()
Thread.detachNewThread {
  while let line = readLine() {
    let w = line.split(separator: " ")
    q.async {
      let d = device(); var m: UInt32 = 0; _ = get(d, addr(kAudioDevicePropertyMute, out), &m)
      if w.first == "mute" { _ = put(d, addr(kAudioDevicePropertyMute, out), UInt32(m == 1 ? 0 : 1)) }
      if w.first == "turn", w.count == 2, let by = Float(w[1]) {
        if m == 1 { _ = put(d, addr(kAudioDevicePropertyMute, out), UInt32(0)) }
        for a in volumes(d) { var v: Float = 0; if get(d, a, &v) { _ = put(d, a, max(0, min(1, ((v * 100).rounded() + by) / 100))) } }
      }
      say()
    }
  }
  exit(0)
}
RunLoop.main.run()
