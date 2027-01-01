import Foundation
let now = Date(timeIntervalSince1970: 1_800_000_000), day = 86_400.0
typealias P = StrataRefreshPolicy
precondition(P.intervalDays(0) == 1 && P.intervalDays(8) == 5)
for days in 1...5 {
 let expiry = now.addingTimeInterval(7 * day), due = now.addingTimeInterval(Double(days) * day)
 // A signature made now is due after the interval, and always at least two days before it expires.
 precondition(P.due(lastSuccess: nil, expiry: expiry, days: days) == due)
 precondition(expiry.timeIntervalSince(due) >= P.urgent)
 precondition(P.due(lastSuccess: now, expiry: nil, days: days) == due)
 precondition(!P.shouldAttempt(now: due.addingTimeInterval(-1), lastSuccess: nil, lastAttempt: nil, expiry: expiry, days: days))
 precondition(P.shouldAttempt(now: due, lastSuccess: nil, lastAttempt: nil, expiry: expiry, days: days))
 precondition(!P.shouldAttempt(now: due, lastSuccess: nil, lastAttempt: due.addingTimeInterval(-3599), expiry: expiry, days: days))
 precondition(P.shouldAttempt(now: due, lastSuccess: nil, lastAttempt: due.addingTimeInterval(-3600), expiry: expiry, days: days))
 precondition(P.nextRequest(now: now, lastSuccess: nil, lastAttempt: nil, expiry: expiry, days: days) == due)
}
// Reinstalled by an installer yesterday: an old "last refresh" must not make it due.
precondition(!P.shouldAttempt(now: now, lastSuccess: now.addingTimeInterval(-30 * day), lastAttempt: nil, expiry: now.addingTimeInterval(6 * day), days: 3))
precondition(P.shouldAttempt(now: now, lastSuccess: nil, lastAttempt: nil, expiry: nil, days: 3))
precondition(P.nextRequest(now: now, lastSuccess: nil, lastAttempt: now, expiry: nil, days: 3) == now.addingTimeInterval(3600))
precondition(P.nextRequest(now: now, lastSuccess: nil, lastAttempt: nil, expiry: now, days: 3) == now.addingTimeInterval(60))
print("Refresh policy: intervals, expiry-based due dates, reinstall, retry throttling and next request passed")
var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
let noon = calendar.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 12))!
func left(_ hours: Double) -> String { P.timeLeft(now: noon, expiry: noon.addingTimeInterval(hours * 3600), calendar: calendar) }
precondition(left(7 * 24 - 0.1) == "7 days" && left(7 * 24) == "7 days" && left(49) == "2 days" && left(47) == "1 day" && left(30) == "1 day" && left(25) == "1 day")
precondition(left(23.9) == "23 hours" && left(1.5) == "1 hour" && left(0.5) == "30 min" && left(0) == "Expired" && left(-5) == "Expired")
print("Time left: days, hours, minutes and expired passed")
