import CoreGraphics

/// Where the overview puts each workspace (spec/overview.md, Layout). Workspaces with windows share the screen in proportion
/// to how many windows they hold; empty ones become one row of numbered slots along the bottom. Donovan, 2026-11-01, on nine
/// equal tiles: eight empty boxes took the screen while workspace 1's seven windows were cut off.
public enum OverviewLayout {
    public struct Plan: Equatable, Sendable {
        /// Workspaces with windows, or the current one.
        public var tiles: [Int: CGRect]
        /// The rest, each a small slot in the strip.
        public var slots: [Int: CGRect]
        public var all: [Int: CGRect] { tiles.merging(slots) { a, _ in a } }
    }

    public static let gap: CGFloat = 16
    public static let slotSize: CGFloat = 56
    /// A workspace with one window still gets at least a quarter of what any other gets. Past seven windows a workspace takes
    /// no more room, since its cards shrink to fit and a very full one would otherwise squeeze a quiet one to nothing.
    static func weight(_ windows: Int) -> CGFloat { min(max(CGFloat(windows), 7.0 / 4), 7) }

    /// The live viewer and its offscreen stills share one coordinate space, including the footer.
    public static func viewport(windows: [Int: Int], current: Int, size: CGSize) -> Plan {
        let area = CGRect(x: 48, y: 48, width: max(0, size.width - 96), height: max(0, size.height - 96 - 44))
        return plan(windows: windows, current: current, in: area)
    }

    /// An empty current workspace still occupies a full tile.
    public static func previewSlot<Entry>(target: Int?, current: Int, tiles: [Int: [Entry]], frames: [Int: CGRect]) -> CGRect? {
        guard let target, target != current, tiles[target, default: []].isEmpty else { return nil }
        return frames[target]
    }

    /// Offset only the picture. Hit testing always uses the real pointer.
    public static func previewCenter(pointer: CGPoint, slot: CGRect?, card: CGSize, in size: CGSize) -> CGPoint {
        guard let slot else { return pointer }
        let half = card.width / 2
        let x = size.width < card.width ? size.width / 2 : min(max(half, pointer.x), size.width - half)
        let above = slot.minY - 10 - card.height / 2
        let below = slot.maxY + 10 + card.height / 2
        // If neither side fits, prefer a clipped card to hiding the drop target.
        let fitsAbove = above >= card.height / 2
        let moreAbove = slot.minY >= size.height - slot.maxY
        return CGPoint(x: x, y: fitsAbove || moreAbove ? above : below)
    }

    public static func sampleDestination(from source: Int, in plan: Plan) -> (workspace: Int, point: CGPoint)? {
        let destination = source == 6 ? 2 : 6
        guard let frame = plan.all[destination], !frame.isEmpty else { return nil }
        return (destination, CGPoint(x: frame.midX, y: frame.midY))
    }

    public static func dragHint(target: Int?, carrying: Bool) -> String {
        if let target { return "Release to move this window to workspace \(target)" }
        return carrying ? "Let go over a workspace to move the window there  ·  Anywhere else leaves it here"
                        : "Drop on a workspace to move the window there"
    }

    /// `area` is what the overview may use. `current` always gets a tile, so where you are is never just a slot.
    public static func plan(windows: [Int: Int], current: Int, in area: CGRect) -> Plan {
        let workspaces = 1...9
        let used = workspaces.filter { (windows[$0] ?? 0) > 0 || $0 == current }
        let empty = workspaces.filter { !used.contains($0) }
        let stripHeight = empty.isEmpty ? 0 : slotSize + gap
        let tilesArea = CGRect(x: area.minX, y: area.minY, width: area.width, height: max(0, area.height - stripHeight))

        var slots: [Int: CGRect] = [:]
        let stripWidth = CGFloat(empty.count) * slotSize + CGFloat(max(0, empty.count - 1)) * gap
        var x = area.midX - stripWidth / 2
        for n in empty {
            slots[n] = CGRect(x: x, y: area.maxY - slotSize, width: slotSize, height: slotSize)
            x += slotSize + gap
        }
        return Plan(tiles: tiles(used: used, windows: windows, in: tilesArea), slots: slots)
    }

    /// How a tile's windows fill it: the grid whose cards come closest to a window's shape (about 8:5). Nothing is cut off,
    /// so cards shrink as a tile fills.
    public struct CardGrid: Equatable, Sendable {
        public var columns: Int
        public var rows: Int
        public var cardSize: CGSize
    }

    public static let cardGap: CGFloat = 8

    public static func cards(_ count: Int, in size: CGSize) -> CardGrid {
        guard count > 0, size.width > 0, size.height > 0 else { return CardGrid(columns: 1, rows: 0, cardSize: .zero) }
        let target: CGFloat = 8.0 / 5
        var best = CardGrid(columns: 1, rows: count, cardSize: .zero)
        var bestScore = CGFloat.infinity
        for columns in 1...count {
            let rows = (count + columns - 1) / columns
            let width = (size.width - cardGap * CGFloat(columns - 1)) / CGFloat(columns)
            let height = (size.height - cardGap * CGFloat(rows - 1)) / CGFloat(rows)
            guard width > 0, height > 0 else { continue }
            // Off by a factor either way counts the same, and a little for each empty place left in the last row.
            let ratio = width / height
            let score = max(ratio / target, target / ratio) + CGFloat(rows * columns - count) * 0.05
            if score < bestScore {
                bestScore = score
                best = CardGrid(columns: columns, rows: rows, cardSize: CGSize(width: width, height: height))
            }
        }
        return best
    }

    /// How many tiles go in each row: wide rows, since screens are wide and a row of three still reads.
    static func rows(_ count: Int) -> [Int] {
        switch count {
        case 0: []
        case 1...3: [count]
        case 4: [2, 2]
        case 5: [3, 2]
        case 6: [3, 3]
        case 7: [4, 3]
        case 8: [4, 4]
        default: [3, 3, 3]
        }
    }

    private static func tiles(used: [Int], windows: [Int: Int], in area: CGRect) -> [Int: CGRect] {
        var rest = used[...]
        let groups: [[Int]] = rows(used.count).map { take in
            let row = Array(rest.prefix(take))
            rest = rest.dropFirst(take)
            return row
        }
        guard !groups.isEmpty else { return [:] }
        let sums = groups.map { row in row.map { weight(windows[$0] ?? 0) }.reduce(0, +) }
        // A row is as tall as its share of all the weight, and a tile as wide as its share of the row, so every tile's area
        // follows its own weight whichever row it lands in. Rows with fewer gaps come out a touch roomier.
        let total = sums.reduce(0, +)
        let usableHeight = max(0, area.height - gap * CGFloat(groups.count - 1))
        var out: [Int: CGRect] = [:]
        var y = area.minY
        for (i, row) in groups.enumerated() {
            let height = usableHeight * sums[i] / total
            let usableWidth = max(0, area.width - gap * CGFloat(row.count - 1))
            var x = area.minX
            for n in row {
                let width = usableWidth * weight(windows[n] ?? 0) / sums[i]
                out[n] = CGRect(x: x, y: y, width: width, height: height)
                x += width + gap
            }
            y += height + gap
        }
        return out
    }
}
