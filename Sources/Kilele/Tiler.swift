import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// One window on screen, as Accessibility sees it.
struct TileWindow {
    let id: CGWindowID
    let pid: pid_t
    let app: String
    let bundle: String
    let title: String
    let ax: AXUIElement
    var frame: CGRect           // top-left origin
}

/// Arranges other apps' windows (needs Accessibility, like the banner watcher): once, or continuously, the way tiling window
/// managers do. It only moves and resizes windows; nothing is closed, hidden or minimised, and "Put back" undoes it.
///
/// Accessibility calls wait for the other app, so all of them run on `queue`; published values change on the main thread.
final class Tiler: ObservableObject {
    struct Item: Identifiable, Equatable { var id: CGWindowID; var app: String; var title: String; var bundle: String; var floats: Bool }

    @Published private(set) var on = false
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var items: [Item] = []
    @Published private(set) var canPutBack = false
    @Published var layout = TileLayout(rawValue: UserDefaults.standard.string(forKey: "tileLayout") ?? "") ?? .pair { didSet { UserDefaults.standard.set(layout.rawValue, forKey: "tileLayout") } }
    @Published var gap = UserDefaults.standard.object(forKey: "tileGap") as? Double ?? 10 { didSet { UserDefaults.standard.set(gap, forKey: "tileGap"); if gap != oldValue { changed(0.05) } } }
    @Published var border = UserDefaults.standard.object(forKey: "tileBorder") as? Bool ?? true { didSet { UserDefaults.standard.set(border, forKey: "tileBorder"); refreshBorder() } }
    /// Apps left alone. Live and Traktor start here: a set on stage should never be resized by surprise.
    @Published private(set) var floating = Set(UserDefaults.standard.stringArray(forKey: "tileFloating") ?? ["com.ableton.live", "com.native-instruments.Traktor", "org.santuri.zuia", "com.apple.systempreferences", "com.apple.calculator"]) {
        didSet { UserDefaults.standard.set(floating.sorted(), forKey: "tileFloating") }
    }
    var notify: (String, String) -> Void = { _, _ in }      // symbol, text: a notice beside the notch
    /// Tests only: touch nothing but this app's windows.
    var onlyPID: pid_t?

    private let queue = DispatchQueue(label: "kilele.tiler", qos: .userInitiated)
    private var ratio = CGFloat(UserDefaults.standard.object(forKey: "tileRatio") as? Double ?? 0.5)
    // On `queue`:
    private var order: [CGWindowID] = []                    // main window first
    private var original: [CGWindowID: (ax: AXUIElement, frame: CGRect)] = [:]
    private var least: [CGWindowID: CGFloat] = [:]
    private var placed: [CGWindowID: CGRect] = [:]
    // On the main thread:
    private var pending: DispatchWorkItem?
    private var observers: [pid_t: AXObserver] = [:]
    private var tokens: [NSObjectProtocol] = []
    private var mouse: Any?
    private var dragged: (ax: AXUIElement, resized: Bool)?
    private let keys = HotKeys(signature: 0x4B4C_544C)
    private lazy var frameView = BorderPanel()

    // MARK: Commands (main thread)

    /// Asks macOS for Accessibility if it isn't given yet.
    @discardableResult func allowed() -> Bool {
        trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if !trusted { notify("lock.fill", "Allow Accessibility") }
        return trusted
    }

    /// Arrange what's on screen now. With tiling on, this also switches its layout.
    func arrange(_ l: TileLayout) {
        guard allowed() else { return }
        layout = l; apply(fresh: !on)
    }

    func toggle() {
        if on { stop(); notify("rectangle.dashed", "Tiling off"); return }
        guard allowed() else { return }
        on = true; watch(); registerKeys(); apply(fresh: true); notify("rectangle.split.2x1.fill", "Tiling on")
    }

    private func stop() {
        on = false; pending?.cancel(); keys.removeAll()
        for (_, o) in observers { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes) }
        observers = [:]; dragged = nil
        tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }; tokens = []
        if let mouse { NSEvent.removeMonitor(mouse) }; mouse = nil
        frameView.orderOut(nil)
    }

    /// Every window goes back to where it was before the first arrangement.
    func putBack() {
        if on { stop() }
        queue.async {
            for (_, o) in self.original { Self.set(o.ax, o.frame) }
            self.original = [:]; self.placed = [:]
            DispatchQueue.main.async { self.canPutBack = false }
        }
    }

    func setFloating(_ bundle: String, _ f: Bool) {
        if f { floating.insert(bundle) } else { floating.remove(bundle) }
        if on { changed(0) } else { reload() }
    }

    func makeMain(_ id: CGWindowID) {
        queue.async {
            self.order.removeAll { $0 == id }; self.order.insert(id, at: 0)
            DispatchQueue.main.async { self.apply(fresh: false) }
        }
    }

    func resizeMain(_ by: CGFloat) { setRatio(ratio + by); changed(0) }
    private func setRatio(_ r: CGFloat) { ratio = min(0.85, max(0.15, r)); UserDefaults.standard.set(Double(ratio), forKey: "tileRatio") }

    /// The list in the Windows tab.
    func reload() {
        trusted = AXIsProcessTrusted()
        guard trusted else { items = []; return }
        let floats = floating
        queue.async {
            let w = self.sorted(self.windows())
            let list = w.map { Item(id: $0.id, app: $0.app, title: $0.title, bundle: $0.bundle, floats: floats.contains($0.bundle)) }
            DispatchQueue.main.async { if self.items != list { self.items = list } }
        }
    }

    // MARK: Arranging

    private func changed(_ after: Double = 0.15) {
        guard on else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.apply(fresh: false) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: work)
    }

    /// `fresh`: start from the windows in front, not from the last order.
    private func apply(fresh: Bool) {
        let areas = Self.areas(), layout = layout, gap = CGFloat(gap), ratio = ratio, floats = floating
        queue.async {
            if fresh { self.order = [] }
            let all = self.sorted(self.windows())
            self.order = all.map(\.id) + self.order.filter { id in !all.contains { $0.id == id } }.suffix(50)     // windows on other desktops keep their place
            let mine = all.filter { !floats.contains($0.bundle) }
            self.placed = [:]
            for area in areas {
                let here = mine.filter { area.screen.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
                let n = min(here.count, layout.limit)
                for w in here.prefix(n) where self.original[w.id] == nil { self.original[w.id] = (w.ax, w.frame) }
                // Twice at most: a window that turns out not to shrink that far makes the others give way.
                for _ in 0..<2 {
                    let f = layout.frames(here.count, in: area.usable, gap: gap, ratio: ratio, least: here.map { self.least[$0.id] ?? 0 })
                    var stubborn = false
                    for (w, r) in zip(here, f) {
                        let r = r.integral
                        if let now = Self.frame(w.ax), abs(now.minX - r.minX) + abs(now.minY - r.minY) + abs(now.width - r.width) + abs(now.height - r.height) > 3 { Self.set(w.ax, r) }
                        self.placed[w.id] = r
                        if let got = Self.frame(w.ax), got.width > r.width + 4, abs((self.least[w.id] ?? 0) - got.width) > 2 { self.least[w.id] = got.width; stubborn = true }
                    }
                    if !stubborn { break }
                }
            }
            let list = all.map { Item(id: $0.id, app: $0.app, title: $0.title, bundle: $0.bundle, floats: floats.contains($0.bundle)) }
            let back = !self.original.isEmpty
            DispatchQueue.main.async { self.items = list; self.canPutBack = back; if self.on { self.observeApps(); self.refreshBorder() } }
        }
    }

    /// Known windows in their order, new ones after them, front to back.
    private func sorted(_ w: [TileWindow]) -> [TileWindow] {
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return w.enumerated().sorted { (rank[$0.element.id] ?? 10_000 + $0.offset) < (rank[$1.element.id] ?? 10_000 + $1.offset) }.map(\.element)
    }

    /// Focus the window that way, or swap places with it.
    private func go(_ way: TileLayout.Way, swap: Bool) {
        queue.async {
            guard let me = self.focusedID() else { return }
            let shown = self.order.filter { self.placed[$0] != nil }
            guard let i = shown.firstIndex(of: me), let j = TileLayout.neighbour(of: i, in: shown.map { self.placed[$0]! }, way) else { return }
            if swap {
                guard let a = self.order.firstIndex(of: me), let b = self.order.firstIndex(of: shown[j]) else { return }
                self.order.swapAt(a, b)
                DispatchQueue.main.async { self.apply(fresh: false) }
            } else if let w = self.windows().first(where: { $0.id == shown[j] }) { Self.focus(w) }
        }
    }

    /// The mouse was released after moving or resizing a tiled window: swap with the one it was dropped on, or keep the new split.
    private func dropped() {
        guard let d = dragged else { return }
        dragged = nil
        let p = Self.flip(NSEvent.mouseLocation), areas = Self.areas(), gap = CGFloat(gap)
        queue.async {
            guard let id = Self.id(of: d.ax), let slot = self.placed[id], let now = Self.frame(d.ax) else { return }
            if d.resized && abs(now.width - slot.width) > 4 {
                if let area = areas.first(where: { $0.screen.contains(CGPoint(x: slot.midX, y: slot.midY)) }) {
                    let room = area.usable.width - 3 * gap
                    // The main window's right edge, or the other side's left edge, sets the split.
                    let isMain = slot.minX - area.usable.minX < gap + 2
                    let w = isMain ? now.maxX - area.usable.minX - gap : now.minX - area.usable.minX - 2 * gap
                    self.least = [:]
                    DispatchQueue.main.async { self.setRatio(w / room); self.changed(0) }
                }
            } else {
                if let other = self.placed.first(where: { $0.key != id && $0.value.contains(p) })?.key,
                   let a = self.order.firstIndex(of: id), let b = self.order.firstIndex(of: other) { self.order.swapAt(a, b) }
                DispatchQueue.main.async { self.changed(0) }
            }
        }
    }

    // MARK: Watching (only while tiling is on)

    private func watch() {
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                  NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            tokens.append(ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.observeApps(); self?.changed(0.3) })
        }
        tokens.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.observeApps(); self?.refreshBorder() })
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.changed(0.6) })
        mouse = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self?.dropped() } }
        observeApps()
    }

    private func observeApps() {
        guard on else { return }
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && (onlyPID == nil ? $0.activationPolicy == .regular : $0.processIdentifier == onlyPID) }
        let pids = Set(running.map(\.processIdentifier))
        for (pid, o) in observers where !pids.contains(pid) { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes); observers[pid] = nil }
        for pid in pids where observers[pid] == nil {
            var made: AXObserver?
            let call: AXObserverCallback = { _, element, name, me in
                guard let me else { return }
                Unmanaged<Tiler>.fromOpaque(me).takeUnretainedValue().heard(name as String, element)
            }
            guard AXObserverCreate(pid, call, &made) == .success, let o = made else { continue }
            let app = AXUIElementCreateApplication(pid), me = Unmanaged.passUnretained(self).toOpaque()
            observers[pid] = o
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
            queue.async {       // asking a busy app can wait
                AXUIElementSetMessagingTimeout(app, 0.5)
                for n in [kAXWindowCreatedNotification, kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                          kAXFocusedWindowChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification] { AXObserverAddNotification(o, app, n as CFString, me) }
            }
        }
    }

    private func heard(_ name: String, _ element: AXUIElement) {
        guard on else { return }
        switch name {
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            // Our own moves arrive here too: only a held mouse button means the user is doing it.
            guard NSEvent.pressedMouseButtons & 1 != 0 else { refreshBorder(); return }
            frameView.orderOut(nil)
            let resized = name == kAXWindowResizedNotification
            if let d = dragged, CFEqual(d.ax, element) { dragged = (element, d.resized || resized) } else { dragged = (element, resized) }
        case kAXFocusedWindowChangedNotification: refreshBorder()
        default: changed()
        }
    }

    // MARK: Keys (registered only while tiling is on, so the arrows stay free otherwise)

    private func registerKeys() {
        let c = controlKey | optionKey, s = c | shiftKey
        for (k, way) in [(kVK_LeftArrow, TileLayout.Way.left), (kVK_RightArrow, .right), (kVK_UpArrow, .up), (kVK_DownArrow, .down)] {
            keys.register(key: k, modifiers: c) { [weak self] in self?.go(way, swap: false) }
            keys.register(key: k, modifiers: s) { [weak self] in self?.go(way, swap: true) }
        }
        keys.register(key: kVK_ANSI_Equal, modifiers: c) { [weak self] in self?.resizeMain(0.05) }
        keys.register(key: kVK_ANSI_Minus, modifiers: c) { [weak self] in self?.resizeMain(-0.05) }
        keys.register(key: kVK_Return, modifiers: c) { [weak self] in
            guard let self else { return }
            self.queue.async { if let id = self.focusedID() { DispatchQueue.main.async { self.makeMain(id) } } }
        }
        keys.register(key: kVK_ANSI_L, modifiers: c) { [weak self] in
            guard let self else { return }
            self.layout = self.layout.next; self.apply(fresh: false); self.notify("rectangle.split.2x1.fill", self.layout.title)
        }
        keys.register(key: kVK_ANSI_F, modifiers: c) { [weak self] in
            guard let self, let b = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return }
            let f = !self.floating.contains(b)
            self.setFloating(b, f); self.notify(f ? "rectangle.on.rectangle" : "rectangle.split.2x1.fill", f ? "Floating" : "Tiled")
        }
    }

    // MARK: Border round the window in use

    private func refreshBorder() {
        guard on, border else { frameView.orderOut(nil); return }
        queue.async {
            var r: CGRect?
            if let id = self.focusedID(), self.placed[id] != nil, self.placed.count > 1, let w = self.focusedWindow() { r = Self.frame(w) }
            DispatchQueue.main.async {
                guard self.on, self.border, let r else { self.frameView.orderOut(nil); return }
                self.frameView.show(Self.flip(r))
            }
        }
    }

    // MARK: Accessibility (on `queue`)

    /// Ordinary, resizable windows on this desktop, front to back.
    func windows() -> [TileWindow] {
        guard AXIsProcessTrusted(), let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        var apps: [pid_t: [(CGWindowID?, AXUIElement)]] = [:], out: [TileWindow] = []
        for w in info {
            guard w[kCGWindowLayer as String] as? Int == 0, let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(), onlyPID == nil || pid == onlyPID,
                  let id = w[kCGWindowNumber as String] as? CGWindowID, let b = w[kCGWindowBounds as String] as? NSDictionary, let bounds = CGRect(dictionaryRepresentation: b),
                  bounds.width > 80, bounds.height > 80, let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular || onlyPID != nil else { continue }
            if apps[pid] == nil {
                let a = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(a, 0.5)
                apps[pid] = (Self.attr(a, kAXWindowsAttribute) as? [AXUIElement] ?? []).map { AXUIElementSetMessagingTimeout($0, 0.5); return (Self.id(of: $0), $0) }
            }
            guard let ax = apps[pid]?.first(where: { $0.0 == id })?.1 ?? apps[pid]?.first(where: { $0.0 == nil && Self.frame($0.1) == bounds })?.1,
                  Self.attr(ax, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole, Self.attr(ax, "AXFullScreen") as? Bool != true else { continue }
            var can: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(ax, kAXSizeAttribute as CFString, &can) == .success, can.boolValue else { continue }
            out.append(TileWindow(id: id, pid: pid, app: app.localizedName ?? "", bundle: app.bundleIdentifier ?? "pid\(pid)", title: Self.attr(ax, kAXTitleAttribute) as? String ?? "", ax: ax, frame: Self.frame(ax) ?? bounds))
        }
        return out
    }

    private func focusedWindow() -> AXUIElement? {
        guard let pid = onlyPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let a = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(a, 0.5)
        guard let w = Self.attr(a, kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() else { return nil }
        return (w as! AXUIElement)
    }
    private func focusedID() -> CGWindowID? { focusedWindow().flatMap(Self.id) }

    private static func focus(_ w: TileWindow) {
        AXUIElementSetAttributeValue(w.ax, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(w.ax, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(w.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute), CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var o = CGPoint.zero, z = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &o), AXValueGetValue(s as! AXValue, .cgSize, &z) else { return nil }
        return CGRect(origin: o, size: z)
    }
    /// Size, place, size again: macOS limits a size to what fits from the window's old place.
    static func set(_ e: AXUIElement, _ r: CGRect) {
        var o = r.origin, s = r.size
        guard let p = AXValueCreate(.cgPoint, &o), let z = AXValueCreate(.cgSize, &s) else { return }
        AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, z)
        AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, p)
        AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, z)
    }

    /// The window number behind an Accessibility window. Not in Apple's headers, but what every window manager uses; without it,
    /// windows are matched by their frames.
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindow: GetWindow? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow").map { unsafeBitCast($0, to: GetWindow.self) }
    static func id(of e: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return getWindow?(e, &id) == .success && id != 0 ? id : nil
    }

    // MARK: Screens (Accessibility counts from the top left of the first screen, AppKit from its bottom left)

    private static var top: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }
    static func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height) }
    static func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: top - p.y) }
    static func areas() -> [(screen: CGRect, usable: CGRect)] { NSScreen.screens.map { (flip($0.frame), flip($0.visibleFrame)) } }
}

/// A thin coloured line round the window in use. Clicks go through it.
final class BorderPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false; backgroundColor = .clear; hasShadow = false; ignoresMouseEvents = true; hidesOnDeactivate = false; isReleasedWhenClosed = false
        level = .floating; collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let v = NSView(); v.wantsLayer = true
        v.layer?.borderWidth = 2.5; v.layer?.cornerRadius = 18; v.layer?.cornerCurve = .continuous
        v.layer?.borderColor = NSColor(srgbRed: 0.96, green: 0.68, blue: 0.25, alpha: 0.95).cgColor
        contentView = v
    }
    func show(_ r: CGRect) { setFrame(r.insetBy(dx: -3, dy: -3), display: true); orderFrontRegardless() }
}
