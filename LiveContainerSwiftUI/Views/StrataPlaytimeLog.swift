import Foundation

// Adapted from Omni by HKL95 (https://github.com/HKL95/Omni), AGPL-3.0.
/// Hours played per game. Each stretch of play is one small file, written while playing; finished ones are added up here.
struct StrataPlaytimeLog: Codable, Equatable {
    struct Stretch: Codable, Equatable {
        var id: String
        var key: String
        /// Seconds since 1970.
        var start: Double
        var updated: Double
        var seconds: Double
        var done: Bool
        /// A game that closed unexpectedly never says it is done.
        func finished(_ now: Double) -> Bool { done || now - updated > 180 }
    }
    var totals: [String: Double] = [:]
    var last: [String: Double] = [:]
    /// Seconds per day ("2026-12-27") and game.
    var days: [String: [String: Double]] = [:]
    /// Seconds in each hour of a day, per game.
    var hours: [String: [String: [Double]]] = [:]
    /// How often a game was opened, per day.
    var opened: [String: [String: Int]] = [:]
    /// The longest time without a break.
    var longest: [String: Double] = [:]
    /// Added already, in case a file could not be removed.
    var counted: [String] = []

    init() {}
    /// Parts added by a later version may be missing; the rest must still be read.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        totals = try box.decodeIfPresent([String: Double].self, forKey: .totals) ?? [:]
        last = try box.decodeIfPresent([String: Double].self, forKey: .last) ?? [:]
        days = try box.decodeIfPresent([String: [String: Double]].self, forKey: .days) ?? [:]
        hours = try box.decodeIfPresent([String: [String: [Double]]].self, forKey: .hours) ?? [:]
        opened = try box.decodeIfPresent([String: [String: Int]].self, forKey: .opened) ?? [:]
        longest = try box.decodeIfPresent([String: Double].self, forKey: .longest) ?? [:]
        counted = try box.decodeIfPresent([String].self, forKey: .counted) ?? []
    }
    static func day(_ date: Date, _ calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
    mutating func add(_ stretch: Stretch, calendar: Calendar = .current) {
        guard !counted.contains(stretch.id) else { return }
        counted = Array((counted + [stretch.id]).suffix(400))
        // Never more than the time that really passed.
        let seconds = min(stretch.seconds, stretch.updated - stretch.start + 5)
        guard seconds >= 10, !stretch.key.isEmpty else { return }
        totals[stretch.key, default: 0] += seconds
        let before = last[stretch.key]
        last[stretch.key] = max(last[stretch.key] ?? 0, stretch.updated)
        longest[stretch.key] = max(longest[stretch.key] ?? 0, seconds)
        // Coming back within five minutes is the same visit.
        if stretch.start - (before ?? 0) > 300 { opened[Self.day(Date(timeIntervalSince1970: stretch.start), calendar), default: [:]][stretch.key, default: 0] += 1 }
        // Shared out over the hours, so play past midnight belongs to both days.
        var from = Date(timeIntervalSince1970: stretch.start), left = seconds
        while left > 0 {
            let next = calendar.dateInterval(of: .hour, for: from)?.end ?? from.addingTimeInterval(3600)
            let part = min(left, max(1, next.timeIntervalSince(from))), day = Self.day(from, calendar)
            days[day, default: [:]][stretch.key, default: 0] += part
            var clock = hours[day]?[stretch.key] ?? Array(repeating: 0, count: 24)
            clock[min(23, calendar.component(.hour, from: from))] += part.rounded()
            hours[day, default: [:]][stretch.key] = clock
            left -= part; from = next
        }
        // Days are kept for good; the hours within them for about two years.
        for old in hours.keys.sorted().dropLast(750) { hours[old] = nil }
    }
    mutating func forget(_ key: String) {
        totals[key] = nil; last[key] = nil; longest[key] = nil
        for day in days.keys { days[day]?[key] = nil; hours[day]?[key] = nil; opened[day]?[key] = nil }
    }
    /// Seconds played on each of the last seven days, today last.
    func week(_ key: String? = nil, today: Date = Date(), calendar: Calendar = .current) -> [(date: Date, seconds: Double)] {
        (0..<7).reversed().map { back in
            let date = calendar.date(byAdding: .day, value: -back, to: today) ?? today
            let played = days[Self.day(date, calendar)] ?? [:]
            let seconds = key.map { played[$0] ?? 0 } ?? played.values.reduce(0, +)
            return (date: date, seconds: seconds)
        }
    }
    /// Days played in a row. Today only counts once something was played, so a streak lasts until the day is over.
    func streak(today: Date = Date(), calendar: Calendar = .current) -> Int {
        func played(_ back: Int) -> Bool {
            guard let date = calendar.date(byAdding: .day, value: -back, to: today) else { return false }
            return (days[Self.day(date, calendar)] ?? [:]).values.reduce(0, +) >= 60
        }
        var count = played(0) ? 1 : 0, back = 1
        while played(back) { count += 1; back += 1 }
        return count
    }
    static func text(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return seconds > 0 ? "< 1 min" : "0 min" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 || minutes >= 6000 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
