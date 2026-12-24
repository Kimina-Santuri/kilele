import AppKit
import SwiftUI

/// `Kilele --tile-check`: the layouts' geometry. `Kilele --tile-live-check`: the real thing, on see-through, click-through windows of a
/// helper process that sit behind everything; no other app's window is touched and nothing takes focus. Neither starts the notch.
enum TileTest {
    static func runIfAsked() {
        let args = CommandLine.arguments
        if args.contains("--tile-dummy") { dummy() }
        if let i = args.firstIndex(of: "--tile-shot"), i + 1 < args.count { shot(args[i + 1]) }
        if args.contains("--tile-check") { exit(geometry() ? 0 : 1) }
        if let i = args.firstIndex(of: "--tile-live-check") { live(log: i + 1 < args.count ? args[i + 1] : nil) }
    }
    static var ok = true, lines: [String] = []
    static func check(_ c: Bool, _ what: String) { let l = (c ? "PASS " : "FAIL ") + what; print(l); lines.append(l); if !c { ok = false } }

    static func geometry() -> Bool {
        let area = CGRect(x: 0, y: 39, width: 1800, height: 1050)
        for l in TileLayout.allCases {
            for n in 1...9 {
                for gap in [0.0, 10, 30] {
                    let f = l.frames(n, in: area, gap: gap, ratio: 0.6)
                    let inside = f.allSatisfy { area.insetBy(dx: gap - 0.01, dy: gap - 0.01).contains($0) && $0.width > 20 && $0.height > 20 }
                    var apart = true
                    for i in f.indices { for j in f.indices where j > i { if f[i].insetBy(dx: 0.01, dy: 0.01).intersects(f[j]) { apart = false } } }
                    if f.count != min(n, l.limit) || !inside || !apart { check(false, "\(l) \(n) windows, gap \(gap): \(f)") }
                }
            }
        }
        check(ok, "every layout, 1–9 windows, 3 gaps: right number, inside the screen, no overlaps")
        let p = TileLayout.pair.frames(2, in: area, gap: 0, ratio: 0.5)
        check(p[0].width == 900 && p[1].minX == 900, "two halves of the screen")
        let q = TileLayout.pair.frames(2, in: area, gap: 10, ratio: 0.5, least: [0, 1100])
        check(q[1].width >= 1100 && q[0].maxX + 10 == q[1].minX, "a window that needs 1100 gets it: \(Int(q[0].width)) + \(Int(q[1].width))")
        let c = TileLayout.columns.frames(3, in: area, gap: 10, ratio: 0.5, least: [900, 0, 0])
        let even = abs(c[1].width - c[2].width) < 1, filled = abs(c[2].maxX - 1790) < 1
        check(c[0].width == 900 && even && filled, "so does a column: \(c.map { Int($0.width) })")
        let m = TileLayout.main.frames(3, in: area, gap: 10, ratio: 0.5)
        let found: [Int?] = [TileLayout.neighbour(of: 1, in: m, .down), TileLayout.neighbour(of: 2, in: m, .left), TileLayout.neighbour(of: 0, in: m, .left)]
        check(found == [2, 0, nil] && TileLayout.neighbour(of: 0, in: m, .right) != nil, "arrows find the neighbour")
        return ok
    }

    /// The Windows tab at its real size, drawn off screen into a PNG.
    static func shot(_ path: String) -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let t = Tiler(); t.reload(); RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let host = NSHostingView(rootView: TilesTab(tiler: t).padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 16).frame(width: 760, height: 190, alignment: .topLeading).foregroundStyle(.white).background(.black))
        let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 760, height: 190), styleMask: .borderless, backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua); w.contentView = host; w.orderBack(nil); RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        if let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
        exit(0)
    }

    static func ghost(_ i: Int, least: CGFloat = 100) -> NSWindow {
        let r = NSRect(x: CGFloat(200 + 60 * i), y: CGFloat(200 + 40 * i), width: max(500, least), height: 400)
        let w = NSWindow(contentRect: r, styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Tile test \(i)"; w.alphaValue = 0.01; w.ignoresMouseEvents = true; w.hasShadow = false; w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: least, height: 100); w.orderBack(nil); return w
    }
    /// Three ghost windows; the last won't go under 1000 wide. "open" and "close" on standard input add and remove a fourth.
    static func dummy() -> Never {
        let app = NSApplication.shared; app.setActivationPolicy(.accessory)
        let first = (1...3).map { ghost($0, least: $0 == 3 ? 1000 : 100) }; var extra: NSWindow?
        FileHandle.standardInput.readabilityHandler = { h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            DispatchQueue.main.async { if s.isEmpty { exit(0) }; if s.contains("open") { extra = ghost(4) } else if s.contains("close") { extra?.close(); extra = nil } }
        }
        withExtendedLifetime(first) { app.run() }; exit(0)
    }

    static func live(log: String?) -> Never {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        let child = Process(), pipe = Pipe()
        child.executableURL = Bundle.main.executableURL; child.arguments = ["--tile-dummy"]; child.standardInput = pipe
        func done() -> Never { child.terminate(); if let log { try? lines.joined(separator: "\n").write(toFile: log, atomically: true, encoding: .utf8) }; exit(ok ? 0 : 1) }
        guard AXIsProcessTrusted() else { check(false, "Accessibility is given"); done() }
        // The saved settings are restored at the end.
        let keys = ["tileLayout", "tileGap", "tileBorder", "tileRatio", "tileFloating"], d = UserDefaults.standard, saved = keys.map { d.object(forKey: $0) }
        keys.forEach { d.removeObject(forKey: $0) }
        func end() -> Never { for (k, v) in zip(keys, saved) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }; d.synchronize(); done() }
        do { try child.run() } catch { check(false, "helper starts: \(error)"); end() }
        spin(2)
        let t = Tiler(); t.onlyPID = child.processIdentifier; t.border = false
        func now() -> [String: CGRect] { Dictionary(t.windows().map { ($0.title, $0.frame) }, uniquingKeysWith: { a, _ in a }) }
        let start = now(); check(start.count == 3, "sees the 3 test windows: \(start.keys.sorted())")
        guard start.count == 3, let area = Tiler.areas().first(where: { $0.screen.contains(CGPoint(x: start["Tile test 1"]!.midX, y: start["Tile test 1"]!.midY)) })?.usable else { end() }
        func same(_ a: CGRect?, _ b: CGRect?) -> Bool {
            guard let a, let b else { return false }
            let d: [CGFloat] = [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height]
            return d.allSatisfy { abs($0) < 3 }
        }
        func fits(_ f: [CGRect], _ l: TileLayout, _ n: Int, _ least: [CGFloat] = []) -> Bool { l.frames(n, in: area, gap: 10, ratio: 0.5, least: least).allSatisfy { want in f.contains { same($0, want) } } }
        t.arrange(.pair); spin(1.2)
        var f = now(); let moved = start.keys.filter { !same(f[$0], start[$0]) }
        check(moved.count == 2, "side by side moves two, leaves the third: \(moved.sorted())")
        t.arrange(.columns); spin(1.5); f = now()
        let wide = f["Tile test 3"]!.width, ordered = f.values.sorted { $0.minX < $1.minX }
        check(wide >= 1000 && zip(ordered, ordered.dropFirst()).allSatisfy { $0.maxX <= $1.minX + 1 } && ordered.last!.maxX <= area.maxX + 1, "the window that won't shrink keeps \(Int(wide)); nothing overlaps: \(ordered.map { Int($0.width) })")
        t.arrange(.grid); spin(1.2); check(t.canPutBack, "Put back is offered")
        t.putBack(); spin(1); f = now()
        for (k, r) in start where !same(f[k], r) { print("  \(k): \(r) → \(String(describing: f[k]))") }
        check(start.allSatisfy { same(f[$0.key], $0.value) }, "Put back restores all three")
        t.layout = .main; t.toggle(); spin(1.2); f = now(); check(t.on && f.values.allSatisfy { area.contains($0.insetBy(dx: 2, dy: 2)) }, "tiling on")
        let before = f
        pipe.fileHandleForWriting.write(Data("open\n".utf8)); spin(1.8); f = now()
        check(f.count == 4 && f.filter { k, r in before[k].map { !same($0, r) } ?? true }.count >= 2, "a new window is given a place")
        check(Set(f.values.map { "\(Int($0.minX / 6)),\(Int($0.minY / 6))" }).count == 4, "four different places")
        pipe.fileHandleForWriting.write(Data("close\n".utf8)); spin(1.8); f = now()
        check(f.count == 3 && f.allSatisfy { same($0.value, before[$0.key]) }, "closing it gives the space back")
        t.toggle(); check(!t.on, "tiling off"); t.putBack(); spin(0.8); f = now(); check(start.allSatisfy { same(f[$0.key]!, $0.value) }, "and everything back again")
        end()
    }
}
