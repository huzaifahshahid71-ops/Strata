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
