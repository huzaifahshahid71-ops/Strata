import Foundation

enum StrataRefreshPolicy {
    static let retryInterval: TimeInterval = 3_600
    /// This close to expiry Strata may ask for help.
    static let urgent: TimeInterval = 48 * 3_600
    static func intervalDays(_ value: Int) -> Int { max(1, min(5, value)) }
    /// A signature lasts 7 days, so its expiry says when it was made, also when an installer made it.
    /// The last refresh only counts when the expiry can't be read.
    static func due(lastSuccess: Date?, expiry: Date?, days: Int) -> Date {
        let interval = Double(intervalDays(days)) * 86_400
        if let expiry { return expiry.addingTimeInterval(interval - 7 * 86_400) }
        return lastSuccess?.addingTimeInterval(interval) ?? .distantPast
    }
    static func shouldAttempt(now: Date, lastSuccess: Date?, lastAttempt: Date?, expiry: Date?, days: Int) -> Bool {
        now >= due(lastSuccess: lastSuccess, expiry: expiry, days: days) && (lastAttempt.map { now.timeIntervalSince($0) >= retryInterval } ?? true)
    }
    /// When to ask iOS for background time next.
    static func nextRequest(now: Date, lastSuccess: Date?, lastAttempt: Date?, expiry: Date?, days: Int) -> Date {
        max(due(lastSuccess: lastSuccess, expiry: expiry, days: days), (lastAttempt ?? .distantPast).addingTimeInterval(retryInterval), now.addingTimeInterval(60))
    }

    // MARK: Time left

    /// What the button next to an app says. Days are counted like on a calendar: a new signature has 7.
    static func timeLeft(now: Date, expiry: Date, calendar: Calendar = .current) -> String {
        let left = expiry.timeIntervalSince(now)
        if left <= 0 { return "Expired" }
        if left < 86_400 { let hours = Int(left / 3_600); return hours < 1 ? "\(max(1, Int(left / 60))) min" : hours == 1 ? "1 hour" : "\(hours) hours" }
        // Close to the end the calendar would promise more than there is.
        if left < 172_800 { return "1 day" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expiry)).day ?? 0
        return "\(days) days"
    }

    // MARK: Reminders

    enum Notice: String, CaseIterable { case waiting, twoDays, oneDay, lastHours }
    /// The reminders to plan ahead. Every refresh plans them again from the new expiry, so while refreshing works none is ever shown.
    static func notices(now: Date, expiry: Date, due: Date, automatic: Bool, calendar: Calendar = .current) -> [(notice: Notice, date: Date)] {
        var wanted: [(Notice, Date)] = [(.twoDays, expiry.addingTimeInterval(-48 * 3_600)), (.oneDay, expiry.addingTimeInterval(-24 * 3_600)), (.lastHours, expiry.addingTimeInterval(-3 * 3_600))]
        // A day of trying without success, unless the two-day reminder is about to say it anyway.
        let waiting = due.addingTimeInterval(24 * 3_600)
        if automatic, waiting < expiry.addingTimeInterval(-60 * 3_600) { wanted.insert((.waiting, waiting), at: 0) }
        return wanted.compactMap { notice, date in
            let day = daytime(date, calendar: calendar)
            if day > now { return (notice, day) }
            return date > now ? (notice, date) : nil
        }
    }
    /// Never at night, and always earlier rather than later.
    static func daytime(_ date: Date, calendar: Calendar) -> Date {
        let hour = calendar.component(.hour, from: date)
        guard hour < 9 || hour >= 22 else { return date }
        let day = hour < 9 ? calendar.date(byAdding: .day, value: -1, to: date) ?? date : date
        return calendar.date(bySettingHour: 20, minute: 0, second: 0, of: day) ?? date
    }

    // MARK: Mobile data

    enum Step: Equatable { case install, needsMobileDataOff, needsVPN }
    /// iOS takes a new profile only from its own address, and over mobile data refuses that connection, or leaves it
    /// hanging, until mobile data is off for a moment. So it isn't even tried then.
    static func installStep(mobileOnly: Bool, tunnelAnswers: Bool) -> Step {
        mobileOnly ? .needsMobileDataOff : tunnelAnswers ? .install : .needsVPN
    }
    static let preparedLasts: TimeInterval = 12 * 3_600
    /// A prepared refresh is only for the installed copy of Strata it was made for, and only while it is recent.
    static func preparedIsUsable(made: Date, expires: Date, folder: String, installedFolder: String, installedExpiry: Date?, now: Date) -> Bool {
        let age = now.timeIntervalSince(made)
        return folder == installedFolder && age >= -300 && age < preparedLasts && expires > now && expires >= (installedExpiry ?? .distantPast).addingTimeInterval(-60)   // Apple gives the same one again for half a day
    }
}
