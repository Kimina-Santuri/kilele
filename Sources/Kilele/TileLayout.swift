import CoreGraphics

/// How windows are arranged. Pure geometry (top-left origin, like Accessibility), so `--tile-check` can test it.
enum TileLayout: String, CaseIterable {
    case pair, main, columns, grid, spiral
    var title: String {
        switch self { case .pair: "Two side by side"; case .main: "Main + stack"; case .columns: "Columns"; case .grid: "Grid"; case .spiral: "Spiral" }
    }
    var next: TileLayout { let a = Self.allCases; return a[(a.firstIndex(of: self)! + 1) % a.count] }
    /// How many windows it places; the rest stay where they are, behind.
    var limit: Int { self == .pair ? 2 : .max }

    /// One frame per window, in order (the first is the main one). `ratio` is the main window's share; `least` holds the
    /// smallest widths windows are known to accept, so an app that won't shrink gets its width and the others give way.
    func frames(_ count: Int, in area: CGRect, gap: CGFloat, ratio: CGFloat, least: [CGFloat] = []) -> [CGRect] {
        let n = min(count, limit)
        guard n > 0 else { return [] }
        let r = area.insetBy(dx: gap, dy: gap)
        func low(_ i: Int) -> CGFloat { i < least.count ? least[i] : 0 }
        if n == 1 { return [r] }
        switch self {
        case .pair, .main:
            let (a, b) = Self.split(r, ratio, gap, low(0), (1..<n).map(low).max() ?? 0)
            return [a] + Self.rows(b, n - 1, gap)
        case .columns:
            // Each column gets an equal share, unless its window needs more.
            let room = r.width - gap * CGFloat(n - 1)
            var widths = [CGFloat](repeating: 0, count: n), open = Set(0..<n), left = room
            while true {
                let share = left / CGFloat(max(1, open.count))
                guard let i = open.first(where: { low($0) > share }), low(i) < left else { open.forEach { widths[$0] = share }; break }
                widths[i] = low(i); left -= low(i); open.remove(i)
            }
            var x = r.minX
            return widths.map { w in defer { x += w + gap }; return CGRect(x: x, y: r.minY, width: w, height: r.height) }
        case .grid:
            let cols = Int(Double(n).squareRoot().rounded(.up)), rows = (n + cols - 1) / cols
            return Self.rows(r, rows, gap).enumerated().flatMap { i, row in Self.columns(row, min(cols, n - i * cols), gap) }
        case .spiral:
            var out: [CGRect] = [], rest = r
            for i in 0..<(n - 1) {
                let share = i == 0 ? ratio : 0.5
                if rest.width >= rest.height {
                    let (a, b) = Self.split(rest, share, gap, 0, 0); out.append(a); rest = b
                } else {
                    let h = (rest.height - gap) * share
                    out.append(CGRect(x: rest.minX, y: rest.minY, width: rest.width, height: h))
                    rest = CGRect(x: rest.minX, y: rest.minY + h + gap, width: rest.width, height: rest.height - h - gap)
                }
            }
            return out + [rest]
        }
    }

    private static func split(_ r: CGRect, _ ratio: CGFloat, _ gap: CGFloat, _ lowA: CGFloat, _ lowB: CGFloat) -> (CGRect, CGRect) {
        let room = r.width - gap
        var w = room * min(0.85, max(0.15, ratio))
        if lowA + lowB <= room { w = min(max(w, lowA), room - lowB) }
        return (CGRect(x: r.minX, y: r.minY, width: w, height: r.height), CGRect(x: r.minX + w + gap, y: r.minY, width: room - w, height: r.height))
    }
    private static func rows(_ r: CGRect, _ n: Int, _ gap: CGFloat) -> [CGRect] {
        let h = (r.height - gap * CGFloat(n - 1)) / CGFloat(n)
        return (0..<n).map { CGRect(x: r.minX, y: r.minY + CGFloat($0) * (h + gap), width: r.width, height: h) }
    }
    private static func columns(_ r: CGRect, _ n: Int, _ gap: CGFloat) -> [CGRect] {
        let w = (r.width - gap * CGFloat(n - 1)) / CGFloat(n)
        return (0..<n).map { CGRect(x: r.minX + CGFloat($0) * (w + gap), y: r.minY, width: w, height: r.height) }
    }

    /// The nearest frame in a direction from frame `i`, for moving focus or swapping.
    enum Way { case left, right, up, down }
    static func neighbour(of i: Int, in f: [CGRect], _ way: Way) -> Int? {
        guard f.indices.contains(i) else { return nil }
        let a = f[i]
        return f.indices.filter { j in
            guard j != i else { return false }
            switch way {
            case .left: return f[j].midX < a.minX
            case .right: return f[j].midX > a.maxX
            case .up: return f[j].midY < a.minY
            case .down: return f[j].midY > a.maxY
            }
        }.min { x, y in
            func far(_ k: Int) -> CGFloat {
                let dx = abs(f[k].midX - a.midX), dy = abs(f[k].midY - a.midY)
                return way == .left || way == .right ? dx + dy * 2 : dy + dx * 2
            }
            return far(x) < far(y)
        }
    }
}
