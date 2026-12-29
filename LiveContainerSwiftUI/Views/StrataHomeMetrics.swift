import Foundation
import CoreGraphics

/// Sizes of the Home Screen. A page always has the same 24 places; big screens show them in other
/// columns and rows, so the saved arrangement stays valid on every screen.
struct StrataHomeMetrics: Equatable {
    var columns = 4, rows = 6
    var margin: CGFloat = 14
    var cellWidth: CGFloat = 90
    var pitch: CGFloat = 93
    var icon: CGFloat = 64
    var dockIcon: CGFloat = 64
    /// iPad, big window or external display.
    var big = false
    /// Big, but low: a TV-shaped screen at iPhone scale.
    var low = false
    /// Height kept free for the page control and the Dock.
    var reserved: CGFloat = 126

    /// Every grid with room for the 24 places and at most a third more.
    static let grids: [(Int, Int)] = [4, 5, 6, 7, 8, 10].flatMap { c in (3...(c == 4 ? 6 : 8)).filter { (24...32).contains(c * $0) }.map { (c, $0) } }
    static func isBig(_ size: CGSize) -> Bool { size.width >= 500 }

    init(size: CGSize, largeIcons: Bool, editing: Bool, fits: (Int, Int) -> Bool = { _, _ in true }) {
        guard Self.isBig(size) else {
            cellWidth = (size.width - 28) / 4
            icon = largeIcons ? 76 : 64; dockIcon = icon
            let height = max(400, size.height - reserved)
            pitch = min(editing ? 88 : 93, max(72, (height - (editing ? 69 : 39)) / 6))
            return
        }
        big = true; low = size.height < 600
        dockIcon = low ? min(54, max(44, size.height * 0.1)) : 66
        reserved = low ? dockIcon + 60 : 164
        margin = max(20, size.width * (low ? 0.03 : 0.06))
        let width = size.width - margin * 2, height = max(180, size.height - reserved - top(editing: editing))
        let steady = max(180, size.height - reserved - top(editing: true))
        var best = -CGFloat.infinity
        for (c, r) in Self.grids where fits(c, r) {
            // Places of about 120 points, so that icons and widgets have the size they have on iPad, and few empty ones.
            let across = log(width / CGFloat(c) / 120), down = log(steady / CGFloat(r) / 120)
            // What is too small hurts most: the smaller side decides how big icons and widgets can be.
            let score = -abs(across) - abs(down) + min(0, min(across, down)) - log(CGFloat(c * r) / 24) * 0.8
            if score > best { best = score; columns = c; rows = r }
        }
        cellWidth = min(width / CGFloat(columns), 190)
        margin = (size.width - cellWidth * CGFloat(columns)) / 2
        pitch = min(height / CGFloat(rows), 180)
        icon = max(36, min(largeIcons ? 100 : 78, min(cellWidth - 14, pitch - (largeIcons ? 10 : 28))))
    }
    /// On big screens a widget reaches from the edge of its first icon to the edge of its last one, in both directions.
    func widget(columns: Int) -> CGSize { CGSize(width: cellWidth * CGFloat(columns - 1) + icon, height: pitch + icon) }
    func top(editing: Bool) -> CGFloat { big ? (editing ? 46 : (low ? 18 : 24)) : (editing ? 50 : 20) }

    /// Where each saved place is drawn; nil when a widget doesn't fit into this grid. -1: covered by a widget.
    static func arrange(_ page: [String?], layout: LiveBoardHomeLayout, columns: Int, rows: Int) -> [Int]? {
        if columns == 4 { return Array(0..<LiveBoardHomeLayout.capacity) }
        // Close to where they were; if they get in each other's way like that, from the top left.
        return arrange(page, layout: layout, columns: columns, rows: rows, near: true) ?? arrange(page, layout: layout, columns: columns, rows: rows, near: false)
    }
    private static func arrange(_ page: [String?], layout: LiveBoardHomeLayout, columns: Int, rows: Int, near: Bool) -> [Int]? {
        let count = LiveBoardHomeLayout.capacity
        var result = Array(repeating: -1, count: count), taken = Set<Int>(), covered = Set<Int>()
        for slot in 0..<min(count, page.count) {
            guard let key = page[slot], let widget = layout.widgets.first(where: { $0.id == key }) else { continue }
            covered.formUnion(layout.cells(for: key, at: slot))
            let wide = widget.size.columns, tall = widget.size.rows
            guard columns >= wide, rows >= tall else { return nil }
            var choice: (cell: Int, distance: Int, cells: Set<Int>)?
            for row in 0...(rows - tall) { for column in 0...(columns - wide) {
                let cell = row * columns + column
                let cells = Set((0..<tall).flatMap { y in (0..<wide).map { cell + y * columns + $0 } })
                guard cells.isDisjoint(with: taken) else { continue }
                let distance = (near ? abs(row - slot / columns) * 3 + abs(column - slot % columns) : cell)
                // Widgets start on every other row, so that they stand side by side instead of staggered.
                    + (row % 2) * 100
                if choice == nil || distance < choice!.distance { choice = (cell, distance, cells) }
            } }
            guard let choice else { return nil }
            result[slot] = choice.cell; taken.formUnion(choice.cells)
        }
        var free = (0..<columns * rows).filter { !taken.contains($0) }[...]
        for slot in 0..<count where !covered.contains(slot) { if let cell = free.popFirst() { result[slot] = cell } }
        return result
    }
}
