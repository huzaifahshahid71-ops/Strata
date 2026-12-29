import Foundation
let now = Date(timeIntervalSince1970: 1_800_000_000)
for days in 1...5 {
 assert(StrataAutomationPolicy.due(enabled: true, days: days, success: now.addingTimeInterval(-Double(days) * 86400), attempt: nil, runningUntil: 0, now: now))
 assert(!StrataAutomationPolicy.due(enabled: true, days: days, success: now, attempt: nil, runningUntil: 0, now: now))
}
assert(!StrataAutomationPolicy.due(enabled: false, days: 1, success: nil, attempt: nil, runningUntil: 0, now: now))
assert(!StrataAutomationPolicy.due(enabled: true, days: 1, success: nil, attempt: now, runningUntil: 0, now: now))
assert(!StrataAutomationPolicy.due(enabled: true, days: 1, success: nil, attempt: nil, runningUntil: now.timeIntervalSince1970 + 5, now: now))
assert(StrataAutomationPolicy.mayDisconnect(jitProcessAlive: false, jitUntil: 0, refreshUntil: 0, now: now))
assert(!StrataAutomationPolicy.mayDisconnect(jitProcessAlive: true, jitUntil: 0, refreshUntil: 0, now: now))
assert(!StrataAutomationPolicy.mayDisconnect(jitProcessAlive: false, jitUntil: now.timeIntervalSince1970 + 5, refreshUntil: 0, now: now))
assert(!StrataAutomationPolicy.mayDisconnect(jitProcessAlive: false, jitUntil: 0, refreshUntil: now.timeIntervalSince1970 + 5, now: now))
// Run by hand on an unlocked iPhone it refreshes early; the timed automation doesn't, and neither repeats itself.
func start(_ due: Bool, _ unlocked: Bool, _ success: Date?, _ until: TimeInterval = 0) -> StrataAutomationPolicy.Start { StrataAutomationPolicy.start(due: due, unlocked: unlocked, success: success, runningUntil: until, now: now) }
assert(start(true, false, now) == .run && start(false, true, nil) == .run && start(false, true, now.addingTimeInterval(-7 * 3600)) == .run)
assert(start(false, false, now.addingTimeInterval(-86400)) == .notDue && start(false, true, now.addingTimeInterval(-3600)) == .fresh)
assert(start(false, true, nil, now.timeIntervalSince1970 + 5) == .busy)
print("Automation policy passed: 1–5 days, disabled/not due/retry/active refresh, cleanup guards including suspended live JIT owner")
