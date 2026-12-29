import SwiftUI
import UIKit

// Adapted from Omni by HKL95 (https://github.com/HKL95/Omni), AGPL-3.0.

/// Counts how long each game is played. A game that takes over Strata's process counts itself (StrataGuestControls);
/// games shown in their own process are counted here, only while they are in front.
@MainActor final class StrataPlaytime: ObservableObject {
    static let shared = StrataPlaytime()
    static let enabledKey = "StrataPlaytime"
    @Published private(set) var log = StrataPlaytimeLog()
    /// The game Strata shows in front from its own process, if any.
    var front: (() -> String?)?
    private var current: StrataPlaytimeLog.Stretch?
    private var counted = CACurrentMediaTime()
    private var saved = CACurrentMediaTime()
    private var timer: Timer?

    private static var root: URL? {
        LCSharedUtils.appGroupID().flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }?.appendingPathComponent("Library/StrataPlaytime", isDirectory: true)
    }
    private static var folder: URL? { root?.appendingPathComponent("Sessions", isDirectory: true) }
    private static var file: URL? { root?.appendingPathComponent("log.json") }
    private var enabled: Bool { LCUtils.appGroupUserDefault.object(forKey: Self.enabledKey) as? Bool ?? true }

    private init() {
        if let url = Self.file, let data = try? Data(contentsOf: url) {
            if let old = try? JSONDecoder().decode(StrataPlaytimeLog.self, from: data) { log = old }
            // Never write over a history that couldn't be read.
            else { try? FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent("log-unreadable-\(Int(Date().timeIntervalSince1970)).json")) }
        }
        reload()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in Task { @MainActor in StrataPlaytime.shared.reload() } }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolatedCompat { StrataPlaytime.shared.finish() } }
        let timer = Timer(timeInterval: 5, repeats: true) { _ in MainActor.assumeIsolatedCompat { StrataPlaytime.shared.tick() } }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    private func tick() {
        let now = CACurrentMediaTime(), passed = min(10, now - counted)
        counted = now
        let key = enabled && UIApplication.shared.applicationState == .active ? front?() : nil
        if let current, current.key != key { finish() }
        guard let key else { return }
        let time = Date().timeIntervalSince1970
        if current == nil { current = .init(id: UUID().uuidString, key: key, start: time, updated: time, seconds: 0, done: false); saved = now; return }
        current?.seconds += passed; current?.updated = time
        if now - saved > 30 { saved = now; write() }
    }
    private func write() {
        guard let current, let folder = Self.folder, let data = try? JSONEncoder().encode(current) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appendingPathComponent(current.id + ".json"), options: .atomic)
    }
    private func finish() {
        guard current != nil else { return }
        current?.done = true; write(); current = nil
        reload()
    }
    /// Adds up the finished stretches of play.
    func reload() {
        guard let folder = Self.folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        let now = Date().timeIntervalSince1970
        var next = log, used: [URL] = [], finished: [StrataPlaytimeLog.Stretch] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file), let stretch = try? JSONDecoder().decode(StrataPlaytimeLog.Stretch.self, from: data) else { continue }
            guard stretch.id != current?.id, stretch.finished(now) else { continue }
            finished.append(stretch); used.append(file)
        }
        // In order, since visits are told apart by the time since the last one.
        for stretch in finished.sorted(by: { $0.start < $1.start }) { next.add(stretch) }
        if next != log {
            guard store(next) else { return }
            log = next
        }
        for file in used { try? FileManager.default.removeItem(at: file) }
    }
    private func store(_ value: StrataPlaytimeLog) -> Bool {
        guard let url = Self.file, let data = try? JSONEncoder().encode(value) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
    func forget(_ key: String) {
        var next = log; next.forget(key)
        if store(next) { log = next }
    }
    func forgetAll() {
        var next = StrataPlaytimeLog(); next.counted = log.counted
        if store(next) { log = next }
    }
}
extension MainActor {
    /// Timers and main-queue notifications already run on the main thread.
    static func assumeIsolatedCompat(_ work: @escaping @MainActor () -> Void) {
        if #available(iOS 17.0, *) { MainActor.assumeIsolated { work() } } else { Task { @MainActor in work() } }
    }
}

struct StrataWeekBars: View {
    let week: [(date: Date, seconds: Double)]
    var body: some View {
        let most = max(week.map { $0.seconds }.max() ?? 0, 60)
        HStack(alignment: .bottom, spacing: 8) {
            ForEach(week.indices, id: \.self) { index in
                VStack(spacing: 4) {
                    GeometryReader { geometry in
                        VStack { Spacer(minLength: 0); bar(week[index].seconds, most, geometry.size.height, today: index == week.count - 1) }
                    }
                    Text(week[index].date, format: .dateTime.weekday(.narrow)).font(.system(size: 11, weight: .medium)).opacity(0.7)
                }.accessibilityElement(children: .ignore)
                    .accessibilityLabel(week[index].date.formatted(.dateTime.weekday(.wide)) + ", " + StrataPlaytimeLog.text(week[index].seconds))
            }
        }
    }
    private func bar(_ seconds: Double, _ most: Double, _ height: CGFloat, today: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return shape.fill(today ? Color.cyan : Color.cyan.opacity(0.45)).frame(height: max(3, height * CGFloat(seconds / most)))
    }
}

/// The last seven days and the most played games.
struct StrataPlaytimeWidget: View {
    let small: Bool
    @ObservedObject private var playtime = StrataPlaytime.shared
    @ObservedObject private var names = LiveBoardAppCustomization.shared
    @ObservedObject private var model = DataManager.shared.model
    var body: some View {
        let days = playtime.log.week()
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Last 7 days", systemImage: "hourglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                Text(StrataPlaytimeLog.text(days.reduce(0) { $0 + $1.seconds })).font(.system(size: 22, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
                StrataWeekBars(week: days).frame(maxHeight: .infinity)
            }
            if !small { games.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
        }.padding(16)
    }
    /// Hidden apps stay out of it.
    private var top: [(app: LCAppModel, seconds: Double)] {
        let all = model.apps.compactMap { app in playtime.log.totals[liveBoardAppKey(app)].map { (app: app, seconds: $0) } }
        return Array(all.filter { $0.seconds >= 60 }.sorted { $0.seconds > $1.seconds }.prefix(3))
    }
    private var games: some View {
        let top = top
        return VStack(alignment: .leading, spacing: 8) {
            Text("Most used").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
            if top.isEmpty { Text("Open an app to see it here").font(.caption).foregroundStyle(.white.opacity(0.7)) }
            ForEach(top.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    LiveBoardIconImage(app: top[index].app, dark: false).frame(width: 26, height: 26).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: names.name(top[index].app)).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Text(StrataPlaytimeLog.text(top[index].seconds)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
        }
    }
}
