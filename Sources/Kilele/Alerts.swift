import AppKit
import SQLite3

/// One notification another app posted (a message, an email, a WhatsApp, …).
struct Alert: Identifiable, Equatable {
    let id: Data          // the notification's uuid
    let app: String       // bundle identifier, e.g. com.apple.MobileSMS
    let title: String
    let subtitle: String
    let body: String
    let date: Date
    let link: URL?        // where clicking takes you (Messages gives the conversation), else the app opens
}

/// Notifications from other apps, read from macOS's own notification record (the database Notification Center keeps,
/// `~/Library/Group Containers/group.com.apple.usernoted/db2/db`). Reading it needs access to other apps' data:
/// macOS asks once, or it's given under Full Disk Access. Kilele only reads it, never writes, and nothing leaves the Mac.
/// Notifications cleared in Notification Center (or read on the phone, for Messages) drop out here too.
///
/// Replacing macOS's banners (with Accessibility allowed): each new banner Notification Center puts up is read and
/// closed through Accessibility, and shown from the notch instead, at once (the database is written a few seconds
/// later). Closing a banner that early clears it from Notification Center, so Kilele keeps its own copy. Only banners
/// whose notification wasn't
/// already in the record are touched, so the list in Notification Center itself is never closed, and muted apps keep
/// their macOS banners.
final class Alerts: ObservableObject {
    /// Last 24 hours, newest first, without muted apps or ones you've dismissed.
    @Published private(set) var items: [Alert] = []
    /// Apps that posted in the last week (for the Apps menu), by name.
    @Published private(set) var apps: [String] = []
    @Published private(set) var allowed = true
    @Published private(set) var muted: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "mutedAlertApps") ?? [])
    /// New notifications drop down from the notch.
    @Published var peeks = UserDefaults.standard.object(forKey: "alertPeeks") as? Bool ?? true {
        didSet { UserDefaults.standard.set(peeks, forKey: "alertPeeks") }
    }
    @Published private(set) var seenUntil = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "alertsSeenUntil"))
    var unread: Int { items.filter { $0.date > seenUntil }.count }
    /// Close macOS's banners and show them from the notch instead.
    @Published var replaceBanners = UserDefaults.standard.object(forKey: "replaceBanners") as? Bool ?? true {
        didSet { UserDefaults.standard.set(replaceBanners, forKey: "replaceBanners"); if replaceBanners { askForAccessibility() }; banners.enabled = replaceBanners || quiet }
    }
    @Published private(set) var accessibility = AXIsProcessTrusted()
    /// Do not disturb (the moon by the camera button): no drop-downs, and macOS's banners are closed without showing,
    /// for every app. Notifications still collect in the Alerts tab. If shortcuts named "Kilele DND On" and
    /// "Kilele DND Off" exist (each a Shortcuts "Set Focus" action), they're run too, so macOS's own Do Not Disturb
    /// (which also silences sounds and follows to the iPhone) switches with it.
    @Published private(set) var quiet = UserDefaults.standard.bool(forKey: "quiet")
    /// The macOS Focus that's on, if any (from ~/Library/DoNotDisturb, readable with Full Disk Access).
    @Published private(set) var systemFocus: String?
    var silenced: Bool { quiet || systemFocus != nil }
    var onNew: (Alert) -> Void = { _ in }

    private static let folder = NSHomeDirectory() + "/Library/Group Containers/group.com.apple.usernoted/db2/"
    private let queue = DispatchQueue(label: "kilele.alerts")
    private var all: [Alert] = []
    private var known: Set<Data>?        // nil until the first read, so what's already there doesn't pop up
    private var dismissed: Set<Data> = Set((UserDefaults.standard.array(forKey: "dismissedAlerts") as? [Data]) ?? [])
    private var stamp = ""
    private var names: [String: String] = [:]
    private var icons: [String: NSImage] = [:]
    /// Notifications already shown from a banner, so the database read doesn't show them a second time.
    private var peeked: Set<Data> = []
    /// Kilele's own copy of notifications whose banner it closed: closing a banner that early clears it from
    /// Notification Center, so it never reaches the record. Kept 24 hours.
    private var kept: [Alert] = (UserDefaults.standard.array(forKey: "keptAlerts") as? [[String: Any]] ?? []).compactMap { d in
        guard let id = d["id"] as? Data, let app = d["app"] as? String, let when = d["date"] as? Double else { return nil }
        return Alert(id: id, app: app, title: d["title"] as? String ?? "", subtitle: d["subtitle"] as? String ?? "",
                     body: d["body"] as? String ?? "", date: Date(timeIntervalSince1970: when), link: nil)
    }
    private let banners = BannerCatcher()
    private var focusStamp = ""

    init() {
        // The database is written through its WAL file; look every 2 s and read only when something changed.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }.tolerance = 0.5
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.publish() }.tolerance = 10 // age out old ones
        poll()
        banners.decide = { [weak self] banner in self?.caught(banner) ?? false }
        banners.enabled = replaceBanners || quiet
    }

    func askForAccessibility() {
        accessibility = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    /// A new banner: show it from the notch and close macOS's (true), or leave it.
    private func caught(_ banner: BannerCatcher.Banner) -> Bool {
        guard replaceBanners || quiet, let known, !known.contains(banner.id), !peeked.contains(banner.id) else { return false }
        let app = NSWorkspace.shared.runningApplications.first { $0.localizedName == banner.appName }?.bundleIdentifier
            ?? apps.first { name($0) == banner.appName } ?? banner.appName
        guard quiet || !isMuted(app) else { return false }
        let alert = Alert(id: banner.id, app: app, title: banner.title, subtitle: banner.subtitle, body: banner.body, date: Date(), link: nil)
        peeked.insert(banner.id)
        keep(alert)
        if !quiet { onNew(alert) } // in do not disturb: close it, show nothing
        return true
    }

    private func poll() {
        queue.async { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            let stamp = ["db", "db-wal"].map { name -> String in
                let a = try? fm.attributesOfItem(atPath: Self.folder + name)
                return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)/\(a?[.size] as? Int ?? 0)"
            }.joined(separator: "|")
            // The Focus files change rarely: parse them only when their dates do.
            let focusStamp = ["Assertions.json", "ModeConfigurations.json"].map {
                "\(((try? fm.attributesOfItem(atPath: NSHomeDirectory() + "/Library/DoNotDisturb/DB/" + $0))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            }.joined(separator: "|")
            if focusStamp != self.focusStamp {
                self.focusStamp = focusStamp
                let focus = Self.readFocus()
                DispatchQueue.main.async { if self.systemFocus != focus { self.systemFocus = focus } }
            }
            guard stamp != self.stamp else { return }
            let found = Self.read()
            if found != nil { self.stamp = stamp } // keep retrying while access is off
            DispatchQueue.main.async { self.take(found) }
        }
    }

    private func take(_ found: [Alert]?) {
        allowed = found != nil
        accessibility = AXIsProcessTrusted()
        guard let found else { return }
        let fresh = known.map { k in found.filter { !k.contains($0.id) } } ?? []
        known = Set(found.map(\.id))
        all = found
        dismissed.formIntersection((known ?? []).union(kept.map(\.id)))
        publish()
        // Several at once (a burst, or the Mac waking): show the newest.
        if !silenced, let newest = fresh.filter({ !peeked.contains($0.id) && !isMuted($0.app) && $0.date > Date().addingTimeInterval(-120) && $0.app != Bundle.main.bundleIdentifier }).max(by: { $0.date < $1.date }) {
            onNew(newest)
        }
    }

    private func keep(_ alert: Alert) {
        let day = Date().addingTimeInterval(-86_400)
        kept = kept.filter { $0.date > day } + [alert]
        UserDefaults.standard.set(kept.map { ["id": $0.id, "app": $0.app, "title": $0.title, "subtitle": $0.subtitle, "body": $0.body,
                                              "date": $0.date.timeIntervalSince1970] as [String: Any] }, forKey: "keptAlerts")
        publish()
    }

    private func publish() {
        let day = Date().addingTimeInterval(-86_400), week = Date().addingTimeInterval(-7 * 86_400)
        let recorded = Set(all.map(\.id))
        items = (all + kept.filter { !recorded.contains($0.id) }).filter { $0.date > day && !isMuted($0.app) && !dismissed.contains($0.id) && $0.app != Bundle.main.bundleIdentifier }
            .sorted { $0.date > $1.date }
        apps = Array(Set(all.filter { $0.date > week }.map(\.app))).sorted { name($0) < name($1) }
    }

    func toggleQuiet() {
        quiet.toggle()
        UserDefaults.standard.set(quiet, forKey: "quiet")
        banners.enabled = replaceBanners || quiet
        let name = quiet ? "Kilele DND On" : "Kilele DND Off"
        DispatchQueue.global().async {
            let list = Self.run("/usr/bin/shortcuts", ["list"])
            if list.components(separatedBy: "\n").contains(name) { _ = Self.run("/usr/bin/shortcuts", ["run", name]) }
        }
    }

    private static func run(_ tool: String, _ args: [String]) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// The active Focus's name: Assertions.json lists active assertions with a mode identifier, named in
    /// ModeConfigurations.json.
    private static func readFocus() -> String? {
        let dir = NSHomeDirectory() + "/Library/DoNotDisturb/DB/"
        func json(_ name: String) -> [String: Any]? {
            guard let data = FileManager.default.contents(atPath: dir + name),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return (root["data"] as? [[String: Any]])?.first
        }
        guard let records = json("Assertions.json")?["storeAssertionRecords"] as? [[String: Any]], let first = records.first else { return nil }
        let mode = (first["assertionDetails"] as? [String: Any])?["assertionDetailsModeIdentifier"] as? String ?? ""
        let configs = json("ModeConfigurations.json")?["modeConfigurations"] as? [String: Any]
        return ((configs?[mode] as? [String: Any])?["mode"] as? [String: Any])?["name"] as? String ?? "Focus"
    }

    func isMuted(_ app: String) -> Bool { muted.contains(app.lowercased()) }

    func toggleMute(_ app: String) {
        let key = app.lowercased()
        if muted.contains(key) { muted.remove(key) } else { muted.insert(key) }
        UserDefaults.standard.set(Array(muted), forKey: "mutedAlertApps")
        publish()
    }

    func dismiss(_ alert: Alert) {
        dismissed.insert(alert.id)
        UserDefaults.standard.set(Array(dismissed), forKey: "dismissedAlerts")
        publish()
    }

    func clearAll() {
        dismissed.formUnion(items.map(\.id))
        UserDefaults.standard.set(Array(dismissed), forKey: "dismissedAlerts")
        markRead()
        publish()
    }

    func markRead() {
        seenUntil = Date()
        UserDefaults.standard.set(seenUntil.timeIntervalSince1970, forKey: "alertsSeenUntil")
    }

    /// Goes where the notification points (the Messages conversation), otherwise opens the app.
    func open(_ alert: Alert) {
        // A peek made from a banner has no link yet; the record may have one by now.
        if let link = alert.link ?? all.first(where: { $0.id == alert.id })?.link, NSWorkspace.shared.open(link) { return }
        // Ngome's notifications: the record keeps no link, so ask Ngome's status.json which item it was.
        if alert.app == NgomeLink.bundleID, let link = NgomeLink.notificationLink(title: alert.title, body: alert.body), NSWorkspace.shared.open(link) { return }
        if let url = Self.appURL(alert.app) { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
    }

    /// System Settings › Notifications for that app, to set its alert style to None.
    static func openSystemSettings(for app: String) {
        let id = app.replacingOccurrences(of: "_system_center_:", with: "")
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") { NSWorkspace.shared.open(url) }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
    }

    func name(_ app: String) -> String {
        if let n = names[app] { return n }
        let n = Self.appURL(app).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? app.components(separatedBy: ".").last ?? app
        names[app] = n
        return n
    }

    func icon(_ app: String) -> NSImage {
        if let i = icons[app] { return i }
        let i = Self.appURL(app).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(systemSymbolName: "bell.fill", accessibilityDescription: nil) ?? NSImage()
        icons[app] = i
        return i
    }

    private static func appURL(_ app: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.replacingOccurrences(of: "_system_center_:", with: ""))
    }

    /// Every notification in the record, or nil if the database can't be read (no access yet).
    private static func read() -> [Alert]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(folder + "db", &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        let sql = "SELECT r.uuid, a.identifier, r.data, r.delivered_date FROM record r JOIN app a ON a.app_id = r.app_id"
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(st) }
        var out: [Alert] = []
        while sqlite3_step(st) == SQLITE_ROW {
            guard let uuid = blob(st, 0), let blob = blob(st, 2),
                  let plist = try? PropertyListSerialization.propertyList(from: blob, format: nil) as? [String: Any],
                  let req = plist["req"] as? [String: Any] else { continue }
            let app = plist["app"] as? String ?? sqlite3_column_text(st, 1).map { String(cString: $0) } ?? ""
            let when = plist["date"] as? Double ?? sqlite3_column_double(st, 3)
            let title = req["titl"] as? String ?? "", body = req["body"] as? String ?? ""
            guard !(title.isEmpty && body.isEmpty) else { continue }
            out.append(Alert(id: uuid, app: app, title: title, subtitle: req["subt"] as? String ?? "", body: body,
                             date: Date(timeIntervalSinceReferenceDate: when), link: (req["durl"] as? String).flatMap(URL.init(string:))))
        }
        return out
    }

    private static func blob(_ st: OpaquePointer?, _ column: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(st, column) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(st, column)))
    }
}

/// Watches Notification Center's banners through Accessibility. The banner is an AXGroup with subrole
/// AXNotificationCenterBanner, its AXIdentifier the notification's uuid, a description of "App, title, body",
/// title/subtitle/body texts, and a "Close" action.
///
/// Light on the CPU (2026-12-05): Notification Center tells Kilele when it opens a window (an AXObserver), which starts
/// a look at once; asking it every 0.3 s used to cost Kilele and Notification Center about as much again each. A slow
/// tick stays as a fallback: every 3 s (every second without the observer) it reads the window count (a change means a full look), looks through
/// everything every 10 s or so (3 s if the observer couldn't be set up), and every tick for 8 s after any change. It does nothing while `enabled` is false
/// (banners not replaced and Quiet off).
final class BannerCatcher {
    struct Banner { let id: Data; let appName: String; let title: String; let subtitle: String; let body: String }
    /// Asked on the main thread: true closes the banner.
    var decide: (Banner) -> Bool = { _ in false }
    /// Set on the main thread; read on the queue (a plain flag, a late read costs one tick at most).
    var enabled = true
    private let queue = DispatchQueue(label: "kilele.banners")
    private var handled: Set<Data> = []

    init() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 1.0, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }
    private var timer: DispatchSourceTimer?

    /// Notification Center, found once and kept until it quits, rather than listing every running app each pass.
    private var center: NSRunningApplication?
    private var centerApp: AXUIElement?
    private var observer: AXObserver?
    private var lastWindowCount = -1, ticks = 0, trusted = false
    private var busyUntil = Date.distantPast

    private func tick(event: Bool = false) {
        guard enabled else { return }
        // AXIsProcessTrusted is a question to another process too: re-ask every 30 ticks, or while it's off.
        if !trusted || ticks % 30 == 0 { trusted = AXIsProcessTrusted() }
        guard trusted else { ticks += 1; return }
        if center == nil || center!.isTerminated {
            center = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.notificationcenterui" })
            centerApp = center.map { AXUIElementCreateApplication($0.processIdentifier) }
            if let centerApp { AXUIElementSetMessagingTimeout(centerApp, 0.5) }
            lastWindowCount = -1
            watch()
        }
        guard let app = centerApp else { return }
        // With the observer telling us about new windows, the count is only a safety net: read it every 3 s.
        if observer != nil && !event && Date() >= busyUntil && ticks % 3 != 0 { ticks += 1; return }
        let windows = Self.attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        ticks += 1
        if event || windows.count != lastWindowCount { lastWindowCount = windows.count; busyUntil = Date().addingTimeInterval(8) }
        // With the observer working, the idle fallback look can be rare (every 10 s); without it, every 3 s.
        guard event || Date() < busyUntil || ticks % (observer == nil ? 3 : 10) == 0 else { return }
        scan(windows)
    }

    /// Asks Notification Center to say when it creates a window (a banner arriving). The observer's run-loop source
    /// sits on the main run loop; its callback hands over to the queue.
    private func watch() {
        if let old = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .defaultMode) }
        observer = nil
        guard let center, let app = centerApp else { return }
        var made: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<BannerCatcher>.fromOpaque(refcon).takeUnretainedValue()
            me.queue.async { me.tick(event: true) }
        }
        let created = AXObserverCreate(center.processIdentifier, callback, &made)
        guard created == .success, let made else { UserDefaults.standard.set("create failed \(created.rawValue)", forKey: "bannerWatch"); return }
        let me = Unmanaged.passUnretained(self).toOpaque()
        let ok = [kAXWindowCreatedNotification, kAXUIElementDestroyedNotification].map {
            AXObserverAddNotification(made, app, $0 as CFString, me) == .success
        }
        UserDefaults.standard.set("windowCreated=\(ok[0]) destroyed=\(ok[1])", forKey: "bannerWatch")  // for checking
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .defaultMode)
        observer = made
    }

    private func scan(_ windows: [AXUIElement]) {
        for window in windows {
            for element in Self.banners(in: window, depth: 0) {
                guard let uuid = (Self.attr(element, "AXIdentifier") as? String).flatMap(UUID.init(uuidString:)) else { continue }
                let id = withUnsafeBytes(of: uuid.uuid) { Data($0) }
                guard !handled.contains(id) else { continue }
                handled.insert(id)
                let texts = Dictionary((Self.attr(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).compactMap { child -> (String, String)? in
                    guard let key = Self.attr(child, "AXIdentifier") as? String, let value = Self.attr(child, kAXValueAttribute) as? String else { return nil }
                    return (key, value)
                }, uniquingKeysWith: { a, _ in a })
                let description = Self.attr(element, kAXDescriptionAttribute) as? String ?? ""
                let banner = Banner(id: id, appName: description.components(separatedBy: ", ").first ?? "", title: texts["title"] ?? "",
                                    subtitle: texts["subtitle"] ?? "", body: texts["body"] ?? "")
                var names: CFArray?
                AXUIElementCopyActionNames(element, &names)
                // Never close a question: macOS's "Allow notifications?" prompt (and any banner with Allow/Don't
                // Allow buttons) needs the user's click. Closing it counts as no, and the app ends up denied.
                let actions = (names as? [String]) ?? []
                let isQuestion = actions.contains { $0.localizedCaseInsensitiveContains("allow") }
                    || banner.body.localizedCaseInsensitiveContains("notifications may include")
                    || banner.appName.isEmpty
                if isQuestion { continue }
                guard DispatchQueue.main.sync(execute: { decide(banner) }) else { continue }
                if let close = (names as? [String])?.first(where: { $0.hasPrefix("Name:Close") }) {
                    AXUIElementPerformAction(element, close as CFString)
                }
            }
        }
    }

    private static func banners(in element: AXUIElement, depth: Int) -> [AXUIElement] {
        if attr(element, kAXSubroleAttribute) as? String == "AXNotificationCenterBanner" { return [element] }
        guard depth < 6 else { return [] }
        return (attr(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).flatMap { banners(in: $0, depth: depth + 1) }
    }

    private static func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
