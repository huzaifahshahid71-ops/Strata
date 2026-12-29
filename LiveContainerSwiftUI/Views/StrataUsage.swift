import SwiftUI

enum StrataUsageSpan: String, CaseIterable, Identifiable {
    case day, week, month, year
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var component: Calendar.Component { self == .day ? .day : self == .week ? .weekOfYear : self == .month ? .month : .year }
    var barComponent: Calendar.Component { self == .day ? .hour : self == .year ? .month : .day }
}

/// Adds up the log for one day, week, month or year of the calendar. `back` counts how many of them ago it was.
struct StrataUsage {
    struct App { let key: String; let seconds: Double; let opened: Int }
    struct Part { let key: String; let seconds: Double }
    struct Bar: Identifiable { let id: Int; let label: String; let name: String; let parts: [Part]; let date: Date; let future: Bool; var total: Double { parts.reduce(0) { $0 + $1.seconds } } }
    static let rest = "rest"
    private static let palette: [Color] = [.blue, .teal, .orange]

    let span: StrataUsageSpan
    let title: String
    let apps: [App]
    let bars: [Bar]
    let total: Double
    /// Per day, counting only days up to today since the first use.
    let average: Double
    let daysUsed: Int
    let daysCounted: Int
    let hasEarlier: Bool
    let change: (text: String, more: Bool)?
    let busiestHour: String?
    let legend: [(key: String, color: Color)]
    var opened: Int { apps.reduce(0) { $0 + $1.opened } }

    static func interval(_ span: StrataUsageSpan, back: Int, now: Date, calendar: Calendar) -> DateInterval {
        let start = calendar.dateInterval(of: span.component, for: now)?.start ?? now
        let moved = calendar.date(byAdding: span.component, value: -back, to: start) ?? start
        return calendar.dateInterval(of: span.component, for: moved) ?? DateInterval(start: moved, duration: 86_400)
    }
    /// How many days, weeks, months or years ago a date was.
    static func back(to date: Date, _ span: StrataUsageSpan, now: Date = Date(), calendar: Calendar = .current) -> Int {
        guard let a = calendar.dateInterval(of: span.component, for: date)?.start, let b = calendar.dateInterval(of: span.component, for: now)?.start else { return 0 }
        return max(0, calendar.dateComponents([span.component], from: a, to: b).value(for: span.component) ?? 0)
    }
    /// The first day anything was used.
    static func first(_ log: StrataPlaytimeLog, _ keys: Set<String>) -> String? { log.days.filter { day in day.value.keys.contains(where: keys.contains) }.keys.min() }
    private static func dates(_ interval: DateInterval, _ component: Calendar.Component, _ calendar: Calendar) -> [Date] {
        var result: [Date] = [], date = interval.start
        while date < interval.end { result.append(date); guard let next = calendar.date(byAdding: component, value: 1, to: date), next > date else { break }; date = next }
        return result
    }

    init(log: StrataPlaytimeLog, keys: Set<String>, span: StrataUsageSpan, back: Int, now: Date = Date(), calendar: Calendar = .current) {
        self.span = span
        let period = Self.interval(span, back: back, now: now, calendar: calendar), before = Self.interval(span, back: back + 1, now: now, calendar: calendar)
        let since = Self.first(log, keys)
        let name = { (date: Date) in StrataPlaytimeLog.day(date, calendar) }
        let seconds = { (date: Date) -> [String: Double] in (log.days[name(date)] ?? [:]).filter { keys.contains($0.key) } }
        let counts = { (date: Date) -> Bool in date <= now && since != nil && name(date) >= since! }
        var sums: [String: Double] = [:], opened: [String: Int] = [:], clock = Array(repeating: 0.0, count: 24), used = 0
        let days = Self.dates(period, .day, calendar)
        for day in days {
            let values = seconds(day)
            if values.values.reduce(0, +) >= 60 { used += 1 }
            for (key, value) in values { sums[key, default: 0] += value }
            for (key, value) in log.opened[name(day)] ?? [:] where keys.contains(key) { opened[key, default: 0] += value }
            for (key, values) in log.hours[name(day)] ?? [:] where keys.contains(key) { for (hour, value) in values.enumerated() where hour < 24 { clock[hour] += value } }
        }
        daysUsed = used
        let apps = sums.filter { $0.value > 0 }.map { App(key: $0.key, seconds: $0.value, opened: opened[$0.key] ?? 0) }.sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.key < $1.key }
        self.apps = apps
        let total = apps.reduce(0) { $0 + $1.seconds }; self.total = total
        let shown = apps.prefix(3).map { $0.key }
        let split = { (values: [String: Double]) -> [Part] in
            var parts = shown.compactMap { key in values[key].map { Part(key: key, seconds: $0) } }
            let others = values.filter { !shown.contains($0.key) }.values.reduce(0, +)
            if others > 0 { parts.append(Part(key: Self.rest, seconds: others)) }
            return parts
        }
        switch span {
        case .day:
            let hours = (log.hours[name(period.start)] ?? [:]).filter { keys.contains($0.key) }
            bars = (0..<24).map { hour in
                let parts = split(hours.compactMapValues { $0.indices.contains(hour) && $0[hour] > 0 ? $0[hour] : nil })
                return Bar(id: hour, label: hour % 6 == 0 ? Self.hour(hour, calendar) : "", name: Self.hour(hour, calendar), parts: parts, date: period.start, future: false)
            }
        case .week, .month:
            bars = days.enumerated().map { index, day in
                let label = span == .week ? day.formatted(.dateTime.weekday(.abbreviated)) : index % 7 == 0 ? day.formatted(.dateTime.day()) : ""
                return Bar(id: index, label: label, name: day.formatted(.dateTime.weekday(.wide).day().month(.wide)), parts: split(seconds(day)), date: day, future: day > now)
            }
        case .year:
            var months: [Int: [String: Double]] = [:]
            for day in days { for (key, value) in seconds(day) { months[calendar.component(.month, from: day), default: [:]][key, default: 0] += value } }
            bars = Self.dates(period, .month, calendar).enumerated().map { index, month in
                Bar(id: index, label: month.formatted(.dateTime.month(.narrow)), name: month.formatted(.dateTime.month(.wide).year()), parts: split(months[calendar.component(.month, from: month)] ?? [:]), date: month, future: month > now)
            }
        }
        let counted = days.filter(counts).count
        daysCounted = counted
        average = total / Double(max(1, counted))
        hasEarlier = since.map { $0 < name(period.start) } ?? false
        // Daily averages are compared, since the current week isn't over. Today isn't either, so it isn't compared.
        let earlierDays = Self.dates(before, .day, calendar).filter(counts)
        let earlier = earlierDays.reduce(0.0) { $0 + seconds($1).values.reduce(0, +) } / Double(max(1, earlierDays.count))
        if earlier >= 60, total > 0, back > 0 || span != .day {
            let percent = Int(((average - earlier) / earlier * 100).rounded())
            change = percent == 0 ? nil : ("\(abs(percent))% from " + (back == 0 ? "last " + span.rawValue : "the " + span.rawValue + " before"), percent > 0)
        } else { change = nil }
        busiestHour = clock.enumerated().max { $0.element < $1.element }.flatMap { $0.element >= 60 ? Self.hour($0.offset, calendar) : nil }
        var legend = shown.enumerated().map { (key: $0.element, color: Self.palette[$0.offset]) }
        if apps.count > 3 { legend.append((key: Self.rest, color: .gray)) }
        self.legend = legend
        let start = period.start, thisYear = calendar.isDate(start, equalTo: now, toGranularity: .year)
        switch span {
        case .day: title = back == 0 ? "Today" : back == 1 ? "Yesterday" : start.formatted(thisYear ? .dateTime.weekday(.wide).day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
        case .week: title = back == 0 ? "This Week" : back == 1 ? "Last Week" : start.formatted(.dateTime.day().month(.abbreviated)) + " – " + (days.last ?? start).formatted(thisYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
        case .month: title = start.formatted(.dateTime.month(.wide).year())
        case .year: title = start.formatted(.dateTime.year())
        }
    }
    func color(_ key: String) -> Color { legend.first { $0.key == key }?.color ?? .gray }
    /// The top of the chart: a round time above the tallest bar.
    var scale: Double {
        let most = bars.map { $0.total }.max() ?? 0
        let steps: [Double] = [600, 1200, 1800, 3600, 7200, 14_400, 21_600, 28_800, 43_200, 57_600, 86_400]
        return steps.first { $0 >= most } ?? (most / 72_000).rounded(.up) * 72_000
    }
    static func short(_ seconds: Double) -> String { seconds >= 3600 ? "\(Int(seconds / 3600)) h" : "\(Int(seconds / 60)) min" }
    private static func hour(_ hour: Int, _ calendar: Calendar) -> String {
        (calendar.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()).formatted(.dateTime.hour())
    }
}
