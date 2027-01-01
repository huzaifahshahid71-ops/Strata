import SwiftUI
import os

// Home widgets that show how Strata is doing and open apps.

/// What the Home Screen gives its widgets.
struct StrataWidgetContext {
    var recent: [LCAppModel] = []
    var favorites: [LCAppModel] = []
    var dark = false
    /// Strata's own size, once the Storage page or a widget has measured it.
    var strataSize: Int64? = nil
    var launch: (LCAppModel) -> Void = { _ in }
}

extension LiveBoardHomeLayout.Widget.Kind {
    /// Widgets with buttons of their own.
    var hasButtons: Bool { self == .recent || self == .favorites }
    var note: String {
        switch self {
        case .photo: return "Your picture"
        case .clock: return "The time"
        case .calendar: return "Today's date"
        case .battery: return "Charge"
        case .playtime: return "The last seven days, and the apps you used most"
        case .refresh: return "Time left until Strata expires"
        case .storage: return "Free space, and what Strata uses"
        case .memory: return "Memory an app can use"
        case .status: return "Refresh, storage, memory and battery together"
        case .recent: return "Apps you opened last"
        case .favorites: return "Your starred apps"
        case .surprise: return "Opens any of your games"
        case .streak: return "Days you played in a row"
        }
    }
}

@MainActor enum StrataWidgetFacts {
    struct Fact { let symbol: String; let title: String; let value: String; let detail: String; let fraction: Double; let color: Color }
    static func refresh(_ expiry: Date?, now: Date = Date()) -> Fact {
        guard let expiry else { return Fact(symbol: "arrow.triangle.2.circlepath", title: "Refresh", value: "—", detail: "No expiry date found", fraction: 0, color: .gray) }
        let left = expiry.timeIntervalSince(now), hours = Int(left / 3600)
        // A free account signs for 7 days, a paid one for a year.
        let whole: Double = left > 8 * 86_400 ? 365 * 86_400 : 7 * 86_400
        let value = left <= 0 ? "Expired" : hours < 1 ? "\(max(1, Int(left / 60))) min" : hours < 48 ? "\(hours) h" : StrataRefreshPolicy.timeLeft(now: now, expiry: expiry)
        return Fact(symbol: "arrow.triangle.2.circlepath", title: "Refresh", value: value, detail: left <= 0 ? "Refresh Strata now" : "until " + expiry.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()),
                    fraction: min(1, max(0, left / whole)), color: left < 86_400 ? .red : left < 2 * 86_400 ? .orange : .green)
    }
    static func storage(_ strata: Int64?) -> Fact {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let total = Double(values?.volumeTotalCapacity ?? 0), free = Double(values?.volumeAvailableCapacityForImportantUsage ?? 0)
        guard total > 0 else { return Fact(symbol: "internaldrive", title: "Storage", value: "—", detail: "", fraction: 0, color: .gray) }
        let detail = strata.map { "Strata uses " + size($0) } ?? "free of " + size(Int64(total))
        return Fact(symbol: "internaldrive", title: "Storage", value: size(Int64(free)) + (strata == nil ? "" : " free"), detail: detail, fraction: min(1, max(0, 1 - free / total)), color: free < 5e9 ? .red : free < 15e9 ? .orange : .blue)
    }
    static func memory() -> Fact {
        let device = Double(ProcessInfo.processInfo.physicalMemory), free = Double(os_proc_available_memory())
        let gigabytes = { (value: Double) in String(format: "%.1f GB", value / 1_073_741_824) }
        guard free > 0 else { return Fact(symbol: "memorychip", title: "Memory", value: gigabytes(device), detail: "in this device", fraction: 1, color: .purple) }
        return Fact(symbol: "memorychip", title: "Memory", value: gigabytes(free), detail: "for one app, of " + gigabytes(device), fraction: min(1, free / device), color: .purple)
    }
    static func battery() -> Fact {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = Double(UIDevice.current.batteryLevel), charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        return Fact(symbol: charging ? "battery.100percent.bolt" : "battery.75percent", title: "Battery", value: level < 0 ? "—" : "\(Int((level * 100).rounded()))%", detail: charging ? "Charging" : "", fraction: max(0, level), color: level >= 0 && level < 0.2 ? .red : .green)
    }
    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

struct StrataFactWidget: View {
    let kind: LiveBoardHomeLayout.Widget.Kind
    let small: Bool
    let context: StrataWidgetContext
    @ObservedObject private var refresh = StrataAutoRefresh.shared
    private var fact: StrataWidgetFacts.Fact {
        switch kind {
        case .storage: return StrataWidgetFacts.storage(context.strataSize)
        case .memory: return StrataWidgetFacts.memory()
        default: return StrataWidgetFacts.refresh(refresh.installedExpiry)
        }
    }
    var body: some View {
        let fact = fact
        if small {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) { label(fact); Spacer(minLength: 0); ring(fact, width: 6).frame(width: 42, height: 42) }
                Spacer(minLength: 0)
                Text(fact.value).font(.system(size: 24, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                Text(fact.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(2).minimumScaleFactor(0.8)
            }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 20) {
                ring(fact, width: 10).overlay { Image(systemName: fact.symbol).font(.system(size: 28, weight: .semibold)).foregroundStyle(fact.color) }.aspectRatio(1, contentMode: .fit)
                VStack(alignment: .leading, spacing: 4) {
                    Text(fact.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                    Text(fact.value).font(.system(size: 32, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                    Text(fact.detail).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                }
                Spacer(minLength: 0)
            }.padding(20)
        }
    }
    private func label(_ fact: StrataWidgetFacts.Fact) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: fact.symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(fact.color)
            Text(fact.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
        }
    }
    private func ring(_ fact: StrataWidgetFacts.Fact, width: CGFloat) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.14), lineWidth: width)
            Circle().trim(from: 0, to: max(0.004, fact.fraction)).stroke(fact.color, style: StrokeStyle(lineWidth: width, lineCap: .round)).rotationEffect(.degrees(-90))
        }.padding(width / 2)
    }
}

struct StrataStatusWidget: View {
    let small: Bool
    let context: StrataWidgetContext
    @ObservedObject private var refresh = StrataAutoRefresh.shared
    var body: some View {
        let facts = [StrataWidgetFacts.refresh(refresh.installedExpiry), StrataWidgetFacts.storage(nil), StrataWidgetFacts.memory(), StrataWidgetFacts.battery()]
        Group {
            if small {
                VStack(alignment: .leading, spacing: 0) { ForEach(facts.indices, id: \.self) { row(facts[$0]).frame(maxHeight: .infinity) } }
            } else {
                VStack(spacing: 10) { ForEach([0, 2], id: \.self) { first in HStack(spacing: 10) { tile(facts[first]); tile(facts[first + 1]) } } }
            }
        }.padding(small ? 14 : 12)
    }
    private func row(_ fact: StrataWidgetFacts.Fact) -> some View {
        HStack(spacing: 8) {
            Image(systemName: fact.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(fact.color).frame(width: 24)
            Text(fact.value).font(.system(size: 15, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }.accessibilityElement(children: .ignore).accessibilityLabel(fact.title + ", " + fact.value)
    }
    private func tile(_ fact: StrataWidgetFacts.Fact) -> some View {
        HStack(spacing: 10) {
            Image(systemName: fact.symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(fact.color).frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(fact.title).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                Text(fact.value).font(.system(size: 17, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Recently played or favorite apps; tap one to open it.
struct StrataAppsWidget: View {
    let title: String
    let symbol: String
    let empty: String
    let apps: [LCAppModel]
    let small: Bool
    let context: StrataWidgetContext
    @ObservedObject private var names = LiveBoardAppCustomization.shared
    var body: some View {
        let shown = Array(apps.prefix(small ? 4 : 5))
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            if shown.isEmpty { Text(empty).font(.caption).foregroundStyle(.white.opacity(0.7)).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if small {
                VStack(spacing: 10) {
                    ForEach([0, 2], id: \.self) { first in
                        HStack(spacing: 10) { ForEach(first..<first + 2, id: \.self) { index in if shown.indices.contains(index) { icon(shown[index]) } else { Color.clear } } }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(0..<5, id: \.self) { index in
                        if shown.indices.contains(index) {
                            VStack(spacing: 6) { icon(shown[index]); Text(verbatim: names.name(shown[index])).font(.system(size: 11, weight: .medium)).lineLimit(1) }
                        } else { Color.clear }
                    }
                }.frame(maxHeight: .infinity)
            }
        }.padding(16)
    }
    private func icon(_ app: LCAppModel) -> some View {
        Button { context.launch(app) } label: {
            GeometryReader { geometry in
                let side = min(geometry.size.width, geometry.size.height)
                LiveBoardIconImage(app: app, dark: context.dark).frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: side * 0.23, style: .continuous))
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }
        }.buttonStyle(.plain).accessibilityLabel("Open " + names.name(app))
    }
}

struct StrataSurpriseWidget: View {
    let small: Bool
    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "dice.fill").font(.system(size: small ? 40 : 52, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
            if !small { VStack(alignment: .leading, spacing: 4) { Text("Surprise Me").font(.system(size: 22, weight: .bold, design: .rounded)); Text("Tap to open one of your games").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)) }; Spacer(minLength: 0) }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { if small { Text("Surprise Me").font(.system(size: 13, weight: .semibold)).padding(.bottom, 16) } }
    }
}

struct StrataStreakWidget: View {
    let small: Bool
    @ObservedObject private var playtime = StrataPlaytime.shared
    var body: some View {
        let days = playtime.log.streak(), week = playtime.log.week()
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "flame.fill").font(.system(size: small ? 24 : 30)).foregroundStyle(days > 0 ? Color.orange : .gray)
                Text("\(days)").font(.system(size: small ? 34 : 42, weight: .bold, design: .rounded))
                if !small { Text(days == 1 ? "day in a row" : "days in a row").font(.system(size: 16, weight: .medium)).foregroundStyle(.white.opacity(0.75)) }
            }
            if small { Text(days == 1 ? "day in a row" : "days in a row").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75)) }
            Spacer(minLength: 0)
            HStack(spacing: small ? 4 : 12) {
                ForEach(week.indices, id: \.self) { index in
                    VStack(spacing: 4) {
                        Circle().fill(week[index].seconds >= 60 ? Color.orange : .white.opacity(0.15)).frame(maxWidth: 22)
                        Text(week[index].date, format: .dateTime.weekday(.narrow)).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                    }.frame(maxWidth: .infinity)
                }
            }.frame(maxHeight: 42)
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
