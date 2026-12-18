// Playlist Art: writes an Apple Music playlist's own cover (as Music shows it) as a square JPEG, through Apple's MusicKit.
// Part of mac-music-and-sound (MIT license). The plugin starts it like this:
//   open -W -g -j -n PlaylistArt.app --args <persistent id, hex> <out.jpg> [px]
// It writes nothing if the playlist has no cover or can't be read (the reason goes to stderr). It is an app started with
// `open` so macOS asks for Apple Music access in its own name; started directly by Stream Deck, macOS would stop it for asking.
// install.sh builds it into the plugin's bin folder.
import AppKit
import MusicKit
import SwiftUI

let args = CommandLine.arguments
guard args.count >= 3, let raw = UInt64(args[1], radix: 16) else {
    FileHandle.standardError.write("usage: playlist-art <persistentIDHex> <out.jpg> [px]\n".data(using: .utf8)!)
    exit(2)
}
let outPath = args[2]
let px = args.count > 3 ? (Int(args[3]) ?? 144) : 144
let libID = MusicItemID(String(Int64(bitPattern: raw))) // MusicKit uses the signed decimal form

func fail(_ code: Int32, _ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(code)
}

@MainActor
func render(_ art: Artwork) async -> NSBitmapImageRep? {
    let size = CGFloat(px)
    let host = NSHostingView(rootView: ArtworkImage(art, width: size, height: size).frame(width: size, height: size))
    host.frame = NSRect(x: 0, y: 0, width: size, height: size)
    let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    win.contentView = host
    // ArtworkImage loads asynchronously; wait until it draws something non-blank.
    for _ in 0..<40 {
        try? await Task.sleep(nanoseconds: 150_000_000)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
        rep.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: rep)
        if !isBlank(rep) { return rep }
    }
    return nil
}

func isBlank(_ rep: NSBitmapImageRep) -> Bool {
    let w = rep.pixelsWide, h = rep.pixelsHigh
    for (x, y) in [(w / 4, h / 4), (w / 2, h / 2), (3 * w / 4, 3 * h / 4), (w / 4, 3 * h / 4)] {
        if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 { return false }
    }
    return true
}

Task { @MainActor in
    guard await MusicAuthorization.request() == .authorized else { fail(1, "Apple Music access not allowed") }
    do {
        var req = MusicLibraryRequest<Playlist>()
        req.filter(matching: \.id, equalTo: libID)
        guard let pl = try await req.response().items.first else { fail(3, "playlist not in library") }
        guard let art = pl.artwork else { fail(3, "playlist has no cover") }
        guard let rep = await render(art),
              let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
            fail(1, "could not draw cover")
        }
        try jpg.write(to: URL(fileURLWithPath: outPath), options: .atomic)
        exit(0)
    } catch {
        fail(1, "\(error)")
    }
}
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
