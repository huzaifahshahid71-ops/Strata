import SwiftUI

/// Names of the apps in the history, so that removed apps can still be told apart.
@MainActor enum StrataUsageNames {
    private static let saved = "StrataScreenTimeNames"
    static var hidden: Set<String> { Set(DataManager.shared.model.hiddenApps.map(liveBoardAppKey)) }
    static func remember() {
        var names = LCUtils.appGroupUserDefault.dictionary(forKey: saved) as? [String: String] ?? [:]
        let old = names, used = StrataPlaytime.shared.log.totals
        for app in DataManager.shared.model.apps where used[liveBoardAppKey(app)] != nil { names[liveBoardAppKey(app)] = LiveBoardAppCustomization.shared.name(app) }
        if names != old { LCUtils.appGroupUserDefault.set(names, forKey: saved) }
    }
    static func name(_ key: String) -> String {
        if let app = DataManager.shared.model.apps.first(where: { liveBoardAppKey($0) == key }) { return LiveBoardAppCustomization.shared.name(app) }
        if let name = (LCUtils.appGroupUserDefault.dictionary(forKey: saved) as? [String: String])?[key] { return name }
        return "Removed app"
    }
    /// Everything in the history, removed apps included. Hidden apps stay out of it.
    static func keys(_ log: StrataPlaytimeLog, _ apps: [LCAppModel]) -> Set<String> { Set(log.totals.keys).subtracting(hidden).union(apps.map(liveBoardAppKey)).subtracting(hidden) }
}

struct StrataUsageIcon: View {
    let app: LCAppModel?
    let size: CGFloat
    var body: some View {
        Group {
            if let app { LiveBoardIconImage(app: app, dark: false) }
            else { ZStack { Color.gray.opacity(0.3); Image(systemName: "app.dashed").font(.system(size: size * 0.5)).foregroundStyle(.secondary) } }
        }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
    }
}

/// Settings › Screen Time: how long each app was used in Strata, by day, week, month and year.
struct StrataScreenTimeView: View {
    let apps: [LCAppModel]
    @ObservedObject private var playtime = StrataPlaytime.shared
    @ObservedObject private var names = LiveBoardAppCustomization.shared
    @AppStorage(StrataPlaytime.enabledKey, store: LCUtils.appGroupUserDefault) private var enabled = true
    @AppStorage("LiveBoardCategories", store: LCUtils.appGroupUserDefault) private var categories = "{}"
    @State private var span = StrataUsageSpan.week
    @State private var back = 0
    @State private var confirming = false

    var body: some View {
        let known = Dictionary(apps.map { (liveBoardAppKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        let keys = StrataUsageNames.keys(playtime.log, apps)
        let usage = StrataUsage(log: playtime.log, keys: keys, span: span, back: back)
        List {
            StrataUsageCard(usage: usage, span: $span, back: $back)
            Section {
                ForEach(usage.apps, id: \.key) { item in NavigationLink { StrataAppUsageView(key: item.key, app: known[item.key], span: span, back: back) } label: { row(known[item.key], item, usage) } }
                if usage.apps.isEmpty { Text(playtime.log.totals.isEmpty ? "Open an app to see it here." : "Nothing was used in this time.").foregroundStyle(.secondary) }
            } header: { Text("Apps") } footer: { if !usage.apps.isEmpty { Text("Tap an app for its own chart, time of day and longest session.") } }
            let groups = byCategory(usage)
            if groups.count > 1 {
                Section("Categories") { ForEach(groups, id: \.name) { group in HStack { Text(group.name); Spacer(); Text(StrataPlaytimeLog.text(group.seconds)).foregroundStyle(.secondary) } } }
            }
            if !playtime.log.days.isEmpty {
                Section { NavigationLink { StrataUsageHistory(keys: keys) } label: { Label("History", systemImage: "calendar") }.accessibilityIdentifier("screentime.history") } footer: { Text("Every day since you started, kept until you delete it.") }
            }
            Section { Toggle("Count screen time", isOn: $enabled).accessibilityIdentifier("screentime.enabled") } footer: {
                Text("Counted only while an app is open in front, and kept only on this device. Apps opened before this was added aren't included.")
            }
            if !playtime.log.totals.isEmpty { Section { Button("Delete All Screen Time", role: .destructive) { confirming = true } } }
        }
        .navigationTitle("Screen Time").navigationBarTitleDisplayMode(.inline)
        .onAppear { playtime.reload(); StrataUsageNames.remember() }
        .alert("Delete all screen time?", isPresented: $confirming) {
            Button("Delete", role: .destructive) { playtime.forgetAll() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your apps and their data stay.") }
    }
    private func row(_ app: LCAppModel?, _ item: StrataUsage.App, _ usage: StrataUsage) -> some View {
        HStack(spacing: 12) {
            StrataUsageIcon(app: app, size: 40)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(verbatim: StrataUsageNames.name(item.key)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(StrataPlaytimeLog.text(item.seconds)).foregroundStyle(.secondary).layoutPriority(1)
                }
                GeometryReader { geometry in
                    Capsule().fill(usage.color(item.key)).frame(width: max(4, geometry.size.width * CGFloat(item.seconds / max(1, usage.apps.first?.seconds ?? 1))))
                }.frame(height: 5)
                Text("\(Int((item.seconds / max(1, usage.total) * 100).rounded()))%" + (item.opened == 0 ? "" : item.opened == 1 ? " · opened once" : " · opened \(item.opened) times")).font(.caption).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }
    private func byCategory(_ usage: StrataUsage) -> [(name: String, seconds: Double)] {
        let sorted = (try? JSONDecoder().decode([String: String].self, from: Data(categories.utf8))) ?? [:]
        let sums = usage.apps.reduce(into: [String: Double]()) { $0[sorted[$1.key] ?? "Other", default: 0] += $1.seconds }
        return sums.map { (name: $0.key, seconds: $0.value) }.sorted { $0.seconds > $1.seconds }
    }
}

struct StrataAppUsageView: View {
    let key: String
    let app: LCAppModel?
    @ObservedObject private var playtime = StrataPlaytime.shared
    @State var span = StrataUsageSpan.week
    @State var back = 0
    @State private var confirming = false
    var body: some View {
        let log = playtime.log
        let usage = StrataUsage(log: log, keys: [key], span: span, back: back)
        List {
            Section {
                HStack(spacing: 14) {
                    StrataUsageIcon(app: app, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: StrataUsageNames.name(key)).font(.headline).lineLimit(2)
                        if let last = log.last[key] { Text("Last used " + Date(timeIntervalSince1970: last).formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            StrataUsageCard(usage: usage, span: $span, back: $back)
            Section("In this time") {
                fact("Opened", usage.opened == 1 ? "Once" : "\(usage.opened) times")
                if usage.opened > 0 { fact("Average visit", StrataPlaytimeLog.text(usage.total / Double(usage.opened))) }
                if span != .day { fact("Days used", "\(usage.daysUsed) of \(usage.daysCounted)") }
                if let busiest = usage.busiestHour { fact("Mostly around", busiest) }
            }
            Section("Altogether") {
                fact("Total", StrataPlaytimeLog.text(log.totals[key] ?? 0))
                fact("Longest session", StrataPlaytimeLog.text(log.longest[key] ?? 0))
                fact("Share of all apps", "\(Int(((log.totals[key] ?? 0) / max(1, log.totals.values.reduce(0, +)) * 100).rounded()))%")
            }
            Section { NavigationLink { StrataUsageHistory(keys: [key]) } label: { Label("History", systemImage: "calendar") } }
            Section { Button("Delete This App's Screen Time", role: .destructive) { confirming = true } }
        }
        .navigationTitle(StrataUsageNames.name(key)).navigationBarTitleDisplayMode(.inline)
        .alert("Delete this app's screen time?", isPresented: $confirming) {
            Button("Delete", role: .destructive) { playtime.forget(key) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The app and its data stay.") }
    }
    private func fact(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary) }.accessibilityElement(children: .combine)
    }
}

/// The total, the comparison with the time before, and the chart.
struct StrataUsageCard: View {
    let usage: StrataUsage
    @Binding var span: StrataUsageSpan
    @Binding var back: Int
    var body: some View {
        Section {
            Picker("Time", selection: Binding(get: { span }, set: { span = $0; back = 0 })) { ForEach(StrataUsageSpan.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).accessibilityIdentifier("screentime.span")
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button { back += 1 } label: { Image(systemName: "chevron.left").frame(width: 36, height: 32) }.disabled(!usage.hasEarlier).accessibilityLabel("Earlier")
                    Spacer()
                    Text(usage.title).font(.subheadline.weight(.semibold))
                    Spacer()
                    Button { back -= 1 } label: { Image(systemName: "chevron.right").frame(width: 36, height: 32) }.disabled(back == 0).accessibilityLabel("Later")
                }.buttonStyle(.borderless)
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(span == .day ? "Total" : "Daily average").font(.caption).foregroundStyle(.secondary)
                        Text(StrataPlaytimeLog.text(span == .day ? usage.total : usage.average)).font(.title.weight(.semibold)).accessibilityIdentifier("screentime.main")
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        if span != .day { Text(StrataPlaytimeLog.text(usage.total) + " in total").font(.subheadline) }
                        if let change = usage.change { HStack(spacing: 4) { Image(systemName: change.more ? "arrow.up" : "arrow.down").accessibilityLabel(change.more ? "Up" : "Down"); Text(change.text) }.font(.caption).foregroundStyle(.secondary) }
                    }
                }
                chart
                if usage.legend.count > 1 {
                    HStack(spacing: 14) {
                        ForEach(usage.legend, id: \.key) { item in
                            HStack(spacing: 5) { Circle().fill(item.color).frame(width: 8, height: 8); Text(verbatim: name(item.key)).lineLimit(1) }
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 6)
        }
    }
    private var gap: CGFloat { span == .week || span == .year ? 10 : 2 }
    private func name(_ key: String) -> String {
        key == StrataUsage.rest ? "Others" : StrataUsageNames.name(key)
    }
    /// A month of the year view opens as that month, a day as that day.
    private func open(_ bar: StrataUsage.Bar) {
        guard span != .day, !bar.future else { return }
        let next: StrataUsageSpan = span == .year ? .month : .day
        back = StrataUsage.back(to: bar.date, next); span = next
    }
    private var chart: some View {
        let top = usage.scale
        return HStack(alignment: .top, spacing: 6) {
            VStack(spacing: 4) {
                GeometryReader { geometry in
                    ZStack(alignment: .bottom) {
                        VStack(spacing: 0) { ForEach(0..<3, id: \.self) { line in Rectangle().fill(.secondary.opacity(0.25)).frame(height: 0.5); if line < 2 { Spacer(minLength: 0) } } }
                        if span == .week || span == .month, usage.average > 0 {
                            Rectangle().fill(.clear).frame(height: 1).overlay { StrataDash().stroke(Color.green, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) }
                                .offset(y: -geometry.size.height * CGFloat(min(1, usage.average / top))).zIndex(1).allowsHitTesting(false).accessibilityHidden(true)
                        }
                        HStack(alignment: .bottom, spacing: gap) {
                            ForEach(usage.bars) { bar in
                                VStack(spacing: 0) {
                                    ForEach(bar.parts.reversed(), id: \.key) { part in
                                        Rectangle().fill(usage.color(part.key)).frame(height: geometry.size.height * CGFloat(part.seconds / top))
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: gap > 2 ? 4 : 2, style: .continuous))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                                .contentShape(Rectangle())
                                .onTapGesture { open(bar) }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(bar.name + ", " + StrataPlaytimeLog.text(bar.total))
                                .accessibilityAddTraits(span == .day ? [] : .isButton)
                            }
                        }
                    }
                }.frame(height: 150)
                HStack(spacing: gap) {
                    // Labels may be wider than their bar.
                    ForEach(usage.bars) { bar in Color.clear.frame(maxWidth: .infinity).frame(height: 14).overlay { Text(bar.label).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).fixedSize() } }
                }.accessibilityHidden(true)
            }
            VStack(alignment: .leading) { Text(StrataUsage.short(top)); Spacer(); Text(StrataUsage.short(top / 2)); Spacer(); Text("0") }
                .font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 34, height: 158, alignment: .leading).offset(y: -5).accessibilityHidden(true)
        }
    }
}

private struct StrataDash: Shape {
    func path(in rect: CGRect) -> Path { Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) } }
}

/// Every day on record, newest first, grouped by month.
struct StrataUsageHistory: View {
    let keys: Set<String>
    @ObservedObject private var playtime = StrataPlaytime.shared
    @State private var months: [(id: String, title: String, total: Double, days: [(name: String, date: Date, seconds: Double)])] = []
    var body: some View {
        List {
            ForEach(months, id: \.id) { month in
                let most = month.days.map { $0.seconds }.max() ?? 1
                Section {
                    ForEach(month.days, id: \.name) { day in
                        NavigationLink { StrataUsageDay(keys: keys, date: day.date) } label: {
                            HStack(spacing: 12) {
                                Text(day.date.formatted(.dateTime.weekday(.abbreviated).day())).frame(width: 74, alignment: .leading)
                                GeometryReader { geometry in Capsule().fill(Color.blue).frame(width: max(4, geometry.size.width * CGFloat(day.seconds / max(1, most)))).frame(maxHeight: .infinity) }.frame(height: 6)
                                Text(StrataPlaytimeLog.text(day.seconds)).foregroundStyle(.secondary).monospacedDigit()
                            }.accessibilityElement(children: .combine)
                        }
                    }
                } header: { HStack { Text(month.title); Spacer(); Text(StrataPlaytimeLog.text(month.total)) } }
            }
            if months.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
        }
        .navigationTitle("History").navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }.onChange(of: playtime.log) { _ in load() }
    }
    private func load() {
        let calendar = Calendar(identifier: .gregorian)
        let days = playtime.log.days.compactMap { name, values -> (name: String, date: Date, seconds: Double)? in
            let parts = name.split(separator: "-").compactMap { Int($0) }, seconds = values.filter { keys.contains($0.key) }.values.reduce(0, +)
            guard parts.count == 3, seconds > 0, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
            return (name: name, date: date, seconds: seconds)
        }
        months = Dictionary(grouping: days) { String($0.name.prefix(7)) }.map { key, days in
            (id: key, title: days[0].date.formatted(.dateTime.month(.wide).year()), total: days.reduce(0) { $0 + $1.seconds }, days: days.sorted { $0.name > $1.name })
        }.sorted { $0.id > $1.id }
    }
}

/// One day out of the history.
struct StrataUsageDay: View {
    let keys: Set<String>
    let date: Date
    @ObservedObject private var playtime = StrataPlaytime.shared
    @State private var span = StrataUsageSpan.day
    @State private var back: Int?
    var body: some View {
        let shown = back ?? StrataUsage.back(to: date, .day)
        let usage = StrataUsage(log: playtime.log, keys: keys, span: span, back: shown)
        List {
            StrataUsageCard(usage: usage, span: $span, back: Binding(get: { shown }, set: { back = $0 }))
            Section("Apps") {
                ForEach(usage.apps, id: \.key) { item in
                    HStack(spacing: 12) {
                        StrataUsageIcon(app: DataManager.shared.model.apps.first { liveBoardAppKey($0) == item.key }, size: 32)
                        Text(verbatim: StrataUsageNames.name(item.key)).lineLimit(1)
                        Spacer()
                        Text(StrataPlaytimeLog.text(item.seconds)).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                }
                if usage.apps.isEmpty { Text("Nothing was used in this time.").foregroundStyle(.secondary) }
            }
        }.navigationTitle("Screen Time").navigationBarTitleDisplayMode(.inline)
    }
}
