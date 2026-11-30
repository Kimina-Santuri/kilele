import AppKit
import AVFoundation

/// Kilele's link to Ngome (Kimina's HQ app, ~/Documents/ngome). Read-only on Ngome's side: Kilele reads the small
/// `status.json` Ngome writes (recent projects, next gig, how much needs attention) and asks Ngome to do things through
/// `ngome://` links (open a note, today, the palette, a project page, set a demo), so only Ngome writes Ngome's data.
/// Without Ngome installed, everything here hides and the notes buttons fall back to Tsuzuri.
final class NgomeLink: ObservableObject {
    struct Project: Identifiable, Equatable {
        var id: String { key }
        let key: String
        let title: String
        let bpm: Int?
        let musicalKey: String?
        let status: String?
        let saved: Date?
        let set: String?
        let demo: String?
        let art: String?
        let note: String?        // the project's note file, if it has one
        let noteName: String?
    }

    struct Gig: Equatable { let venue: String; let date: Date; let hasTime: Bool }

    @Published private(set) var projects: [Project] = []
    @Published private(set) var nextGig: Gig?
    @Published private(set) var attention = 0
    @Published private(set) var installed = NgomeLink.isInstalled
    @Published private(set) var playing: String?     // demo path playing in Kilele

    static let statusURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Ngome/status.json")
    static let bundleID = "ke.co.kimina.ngome"

    /// The ngome:// link of a notification Ngome posted (status.json keeps its last 30, newest first): same title,
    /// and the body when several share one.
    static func notificationLink(title: String, body: String) -> URL? {
        guard let data = try? Data(contentsOf: statusURL), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = o["notifications"] as? [[String: String]] else { return nil }
        let same = list.filter { $0["title"] == title }
        let pick = same.first { b in let nb = b["body"] ?? ""; return !nb.isEmpty && (body.contains(nb.prefix(60)) || nb.contains(body.prefix(60))) } ?? same.first
        return pick?["url"].flatMap(URL.init(string:))
    }
    static let audioExtensions: Set<String> = ["wav", "aif", "aiff", "mp3", "m4a", "flac", "aac", "ogg"]
    static var isInstalled: Bool { NSWorkspace.shared.urlForApplication(toOpen: URL(string: "ngome://today")!) != nil }

    private let io = DispatchQueue(label: "kilele.ngome")
    private var lastModified: Date?
    private var player: AVAudioPlayer?
    private var playerDelegate: Finished?

    /// Called when the notch opens. Cheap: reads the file only when it changed.
    func reload() {
        installed = Self.isInstalled
        io.async { [weak self] in
            guard let self else { return }
            let mtime = (try? Self.statusURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard mtime != self.lastModified, let data = try? Data(contentsOf: Self.statusURL),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            self.lastModified = mtime
            let iso = ISO8601DateFormatter()
            let projects: [Project] = (o["projects"] as? [[String: Any]] ?? []).compactMap { d in
                guard let key = d["key"] as? String, let title = d["title"] as? String else { return nil }
                return Project(key: key, title: title, bpm: d["bpm"] as? Int, musicalKey: d["musicalKey"] as? String,
                               status: d["status"] as? String, saved: (d["saved"] as? String).flatMap(iso.date(from:)),
                               set: d["set"] as? String, demo: d["demo"] as? String, art: d["art"] as? String,
                               note: d["note"] as? String, noteName: d["noteName"] as? String)
            }
            var gig: Gig?
            if let g = o["nextGig"] as? [String: Any], let s = g["date"] as? String, let date = iso.date(from: s) {
                gig = Gig(venue: g["venue"] as? String ?? g["title"] as? String ?? "Gig", date: date, hasTime: g["hasTime"] as? Bool ?? false)
            }
            let attention = o["attention"] as? Int ?? 0
            DispatchQueue.main.async { self.projects = projects; self.nextGig = gig; self.attention = attention }
        }
    }

    // MARK: ngome:// links

    func open(_ host: String, _ query: [String: String] = [:]) {
        var c = URLComponents()
        c.scheme = "ngome"; c.host = host
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        if let url = c.url { NSWorkspace.shared.open(url) }
    }

    func openNote(_ name: String) { open("note", ["name": name]) }
    func openToday() { open("today") }
    func openPalette() { open("palette") }
    func openOverview() { open("go", ["sector": "overview"]) }
    func openProject(_ p: Project) { open("project", ["key": p.key]) }
    func setDemo(_ file: URL, for p: Project) { open("demo", ["key": p.key, "file": file.path]) }

    func openInLive(_ p: Project) {
        guard let s = p.set else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: s))
    }

    static func isAudio(_ url: URL) -> Bool { audioExtensions.contains(url.pathExtension.lowercased()) }

    // MARK: demo playback (in Kilele, so it works without Ngome open)

    func togglePlay(_ path: String) {
        if playing == path { player?.stop(); playing = nil; return }
        player?.stop()
        guard let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else { return }
        let d = Finished { [weak self] in DispatchQueue.main.async { self?.playing = nil } }
        p.delegate = d
        playerDelegate = d; player = p
        if p.play() { playing = path }
    }

    private final class Finished: NSObject, AVAudioPlayerDelegate {
        let done: () -> Void
        init(_ done: @escaping () -> Void) { self.done = done }
        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { done() }
    }
}
