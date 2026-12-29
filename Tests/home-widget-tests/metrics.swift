// Home Screen sizes on every screen. Run: swiftc LiveBoardHomeLayout.swift StrataHomeMetrics.swift metrics.swift (as main.swift)
import Foundation
let screens: [(String, Double, Double)] = [("TV larger", 768, 432), ("TV standard", 960, 540), ("TV more", 1280, 720), ("ultrawide", 1290, 540), ("MacBook AirPlay", 832, 540),
    ("iPad mini", 744, 1133), ("iPad mini wide", 1133, 744), ("iPad 11", 820, 1180), ("iPad 11 wide", 1180, 820), ("iPad 13", 1032, 1376), ("iPad 13 wide", 1376, 1032), ("iPad window", 600, 900)]
for (name, w, h) in screens { for mix in [0, 1, 2, 3] {
    var layout = LiveBoardHomeLayout()
    layout.reconcile((0..<10).map { "local:app\($0)" }, favorites: [])
    for i in 0..<[0, 3, 6, 3][mix] { layout.addWidget(.init(kind: .clock, size: mix == 3 ? .medium : .small), on: 0); _ = i }
    let page = layout.pages[0]
    let m = StrataHomeMetrics(size: CGSize(width: w, height: h), largeIcons: false, editing: false) { StrataHomeMetrics.arrange(page, layout: layout, columns: $0, rows: $1) != nil }
    let cells = StrataHomeMetrics.arrange(page, layout: layout, columns: m.columns, rows: m.rows)!.filter { $0 >= 0 }
    precondition(Set(cells).count == cells.count && cells.allSatisfy { $0 < m.columns * m.rows })
    let small = m.widget(columns: 2), medium = m.widget(columns: 4)
    precondition(small.width <= m.cellWidth * 2 && small.height <= m.pitch * 2 && medium.width <= m.cellWidth * 4 && small.height >= 110)
    // Side by side: with room for all of them in one band, all start on the same row.
    let starts = StrataHomeMetrics.arrange(page, layout: layout, columns: m.columns, rows: m.rows)!.enumerated().filter { page[$0.offset]?.hasPrefix("widget:") == true }.map { $0.element / m.columns }
    precondition(m.columns == 4 || starts.allSatisfy { $0 % 2 == 0 } || mix > 1)
    precondition(CGFloat(m.rows) * m.pitch + m.top(editing: false) + m.reserved <= h + 1)
    print(name, mix, "\(m.columns)x\(m.rows) cell \(Int(m.cellWidth))x\(Int(m.pitch)) icon \(Int(m.icon)) widget \(Int(small.width)) / \(Int(medium.width))x\(Int(medium.height))")
} }
