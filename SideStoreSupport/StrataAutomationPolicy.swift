import Foundation

enum StrataAutomationPolicy {
    static func due(enabled: Bool, days: Int, success: Date?, attempt: Date?, nextDue: Date? = nil, requestedUntil: TimeInterval = 0, runningUntil: TimeInterval, now: Date) -> Bool {
        guard runningUntil < now.timeIntervalSince1970 else { return false }
        if requestedUntil > now.timeIntervalSince1970 { return true }   // asked for in Strata just now
        guard enabled else { return false }
        // Strata writes down when the next refresh is due, worked out from the signature's real expiry.
        if let nextDue { if now < nextDue { return false } }
        else if let success, now.timeIntervalSince(success) < Double(max(1, min(5, days))) * 86_400 { return false }
        // Strata's own attempts fail mostly because the VPN is off, which a Shortcut fixes, so only a very recent one counts.
        if let attempt, now.timeIntervalSince(attempt) < (nextDue == nil ? 3600 : 300) { return false }
        return true
    }
    /// What the Shortcut does. Run by hand (the iPhone is unlocked) it refreshes even when none is due yet, but not again and again.
    enum Start: Equatable { case run, fresh, busy, notDue }
    static func start(due: Bool, unlocked: Bool, success: Date?, runningUntil: TimeInterval, now: Date) -> Start {
        if due { return .run }
        if runningUntil >= now.timeIntervalSince1970 { return .busy }
        guard unlocked else { return .notDue }
        if let success, now.timeIntervalSince(success) < 6 * 3600, now >= success { return .fresh }
        return .run
    }
    static func mayDisconnect(jitProcessAlive: Bool, jitUntil: TimeInterval, refreshUntil: TimeInterval, connectedBefore: Bool = false, now: Date) -> Bool {
        !connectedBefore && !jitProcessAlive && jitUntil < now.timeIntervalSince1970 && refreshUntil < now.timeIntervalSince1970
    }
}
