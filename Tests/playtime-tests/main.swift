import Foundation

var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Singapore")!
let midnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 27))!.timeIntervalSince1970
func stretch(_ id: String, _ key: String, start: Double, seconds: Double, real: Double? = nil, done: Bool = true) -> StrataPlaytimeLog.Stretch {
    .init(id: id, key: key, start: start, updated: start + (real ?? seconds), seconds: seconds, done: done)
}
var log = StrataPlaytimeLog()
// Half an hour before and after midnight.
log.add(stretch("1", "zelda", start: midnight - 1800, seconds: 3600), calendar: calendar)
precondition(log.totals["zelda"] == 3600 && log.days["2026-12-26"]?["zelda"] == 1800 && log.days["2026-12-27"]?["zelda"] == 1800)
// The same file twice, a moment's play, and a clock that ran wild.
log.add(stretch("1", "zelda", start: midnight - 1800, seconds: 3600), calendar: calendar)
log.add(stretch("2", "zelda", start: midnight, seconds: 4), calendar: calendar)
log.add(stretch("3", "mario", start: midnight, seconds: 90_000, real: 60), calendar: calendar)
precondition(log.totals["zelda"] == 3600 && log.totals["mario"] == 65)
let week = log.week(today: Date(timeIntervalSince1970: midnight + 3600), calendar: calendar)
precondition(week.count == 7 && week[6].seconds == 1865 && week[5].seconds == 1800 && week[0].seconds == 0)
precondition(!stretch("4", "a", start: 0, seconds: 60, done: false).finished(100) && stretch("4", "a", start: 0, seconds: 60, done: false).finished(400))
let read = try JSONDecoder().decode(StrataPlaytimeLog.self, from: JSONEncoder().encode(log)); precondition(read == log)
log.forget("zelda"); precondition(log.totals["zelda"] == nil && log.days["2026-12-26"]?["zelda"] == nil && log.totals["mario"] == 65)
precondition(StrataPlaytimeLog.text(30) == "< 1 min" && StrataPlaytimeLog.text(3600) == "1 h" && StrataPlaytimeLog.text(3900) == "1 h 5 min")
// What the game's side writes.
let objc = #"{"id":"x","key":"local:a.app","start":1000,"updated":1030.5,"seconds":30.5,"done":false}"#
let written = try JSONDecoder().decode(StrataPlaytimeLog.Stretch.self, from: Data(objc.utf8)); precondition(written.seconds == 30.5)
var streak = StrataPlaytimeLog()
let noon = Date(timeIntervalSince1970: midnight + 12 * 3600)
for back in [1, 2, 3, 5] { streak.days[StrataPlaytimeLog.day(noon.addingTimeInterval(Double(-back) * 86_400), calendar)] = ["zelda": 600] }
precondition(streak.streak(today: noon, calendar: calendar) == 3)
streak.days[StrataPlaytimeLog.day(noon, calendar)] = ["zelda": 30]
precondition(streak.streak(today: noon, calendar: calendar) == 3)
streak.days[StrataPlaytimeLog.day(noon, calendar)] = ["zelda": 90]
precondition(streak.streak(today: noon, calendar: calendar) == 4 && StrataPlaytimeLog().streak(today: noon, calendar: calendar) == 0)
// The breakdown: hours, visits, averages and the time before.
var use = StrataPlaytimeLog()
use.add(stretch("a", "zelda", start: midnight - 1800, seconds: 3600), calendar: calendar)          // 23:30–0:30
use.add(stretch("b", "zelda", start: midnight + 1900, seconds: 600), calendar: calendar)           // two minutes later: same visit
use.add(stretch("c", "mario", start: midnight + 10 * 3600, seconds: 1200), calendar: calendar)
use.add(stretch("d", "mario", start: midnight - 8 * 86_400, seconds: 1800), calendar: calendar)
let evening = Date(timeIntervalSince1970: midnight + 20 * 3600), both: Set = ["zelda", "mario"]
calendar.firstWeekday = 5   // the 27th is a Sunday, so its week runs from the 24th
let today = StrataUsage(log: use, keys: both, span: .day, back: 0, now: evening, calendar: calendar)
precondition(today.total == 3600 && today.bars.count == 24 && today.bars[0].total == 2400 && today.bars[10].total == 1200 && today.apps.map(\.key) == ["zelda", "mario"] && today.change == nil)
let yesterday = StrataUsage(log: use, keys: both, span: .day, back: 1, now: evening, calendar: calendar)
precondition(yesterday.total == 1800 && yesterday.bars[23].total == 1800 && yesterday.opened == 1)
let lately = StrataUsage(log: use, keys: both, span: .week, back: 0, now: evening, calendar: calendar)
precondition(lately.total == 5400 && lately.bars.count == 7 && lately.bars[3].total == 3600 && lately.bars[2].total == 1800 && lately.bars[4].future && !lately.bars[3].future)
precondition(lately.average == 1350 && lately.daysCounted == 4 && lately.daysUsed == 2 && lately.hasEarlier && lately.change?.more == true)
precondition(StrataUsage(log: use, keys: ["zelda"], span: .week, back: 0, now: evening, calendar: calendar).average == 2100 && use.longest["zelda"] == 3600)
let last = StrataUsage(log: use, keys: both, span: .week, back: 1, now: evening, calendar: calendar)
precondition(last.total == 1800 && !last.hasEarlier && last.daysCounted == 5)
precondition(StrataUsage(log: use, keys: both, span: .month, back: 0, now: evening, calendar: calendar).total == 7200)
precondition(StrataUsage.back(to: Date(timeIntervalSince1970: midnight - 8 * 86_400), .day, now: evening, calendar: calendar) == 8 && StrataUsage.back(to: Date(timeIntervalSince1970: midnight - 40 * 86_400), .month, now: evening, calendar: calendar) == 1)
// Three years of days stay.
for day in 1...1100 { use.add(stretch("old\(day)", "zelda", start: midnight - Double(day) * 86_400 + 3600, seconds: 60), calendar: calendar) }
let year = StrataUsage(log: use, keys: both, span: .year, back: 3, now: evening, calendar: calendar)
precondition(use.days.count == 1101 && use.hours.count == 750 && year.bars.count == 12 && year.bars[11].total > 0 && StrataUsage(log: use, keys: both, span: .year, back: 1, now: evening, calendar: calendar).total == 365 * 60)
use.forget("zelda"); precondition(StrataUsage(log: use, keys: both, span: .week, back: 0, now: evening, calendar: calendar).total == 1200)
// A log from a version that knew less.
let less = try JSONDecoder().decode(StrataPlaytimeLog.self, from: Data(#"{"totals":{"a":60},"days":{"2026-12-27":{"a":60}}}"#.utf8)); precondition(less.totals["a"] == 60 && less.hours.isEmpty)
print("Playtime passed")
