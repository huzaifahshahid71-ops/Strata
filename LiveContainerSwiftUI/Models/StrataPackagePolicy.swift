import Foundation

/// Rules for updating Strata and installing apps, without anything that needs an iPhone (tested on the Mac).
enum StrataPackagePolicy {
    /// The ID an app gets on this Apple account. IDs are unique worldwide, so the original one is usually taken.
    static func identifier(original: String, team: String) -> String {
        let clean = String(original.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") ? $0 : "-" })
        return clean.hasSuffix("." + team) ? clean : clean + "." + team
    }
    static func extensionIdentifier(_ current: String, original: String, new: String) -> String? {
        guard current.hasPrefix(original + "."), current.count > original.count + 1 else { return nil }
        return new + current.dropFirst(original.count)
    }
    /// Apple only accepts plain letters, digits and spaces in an App ID's name.
    static func appIDName(_ name: String) -> String {
        let words = String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : " " }).split(separator: " ")
        return words.isEmpty ? "App" : String(words.joined(separator: " ").prefix(40))
    }
    static func isStrata(_ info: [String: Any]) -> Bool { info["StrataRevision"] is NSNumber && info["CFBundleIdentifier"] as? String == "com.kdt.livecontainer" }
    static func requires(newerThan system: String, minimum: String?) -> Bool {
        guard let minimum else { return false }
        return system.compare(minimum, options: .numeric) == .orderedAscending && !minimum.hasPrefix(system + ".0")
    }
    /// Unpacked app, signed package and iOS's own copy exist at the same time.
    static func spaceNeeded(unpacked: UInt64) -> Int64 { Int64(clamping: unpacked) * 3 + 200_000_000 }
    static func appGroupWarning(name: String, groups: [String], mentioned: Bool) -> String? {
        let advice = "If it closes right after opening, add it inside Strata instead, or look for a version made for sideloading."
        if !groups.isEmpty { return "\(name) asks for storage it shares with other apps from its developer (an app group). Apps signed here don't get that, so it may crash or lack features. \(advice)" }
        if mentioned { return "\(name) may use storage it shares with other apps from its developer (an app group), which apps signed here don't get. Some versions cope without it, others crash. \(advice)" }
        return nil
    }
    enum Replacement { case replaced, waiting, failed }
    /// Whether the running Strata is the one that was just installed. Its folder proves it; the profile alone doesn't,
    /// because Apple can hand out the same one again. Versions before r73 didn't note the folder.
    static func replacement(oldFolder: String?, folder: String, profileMatches: Bool, started: Date?, now: Date) -> Replacement {
        if let oldFolder, oldFolder == folder { return now.timeIntervalSince(started ?? .distantPast) < 600 ? .waiting : .failed }
        return profileMatches ? .replaced : .failed
    }
    static func explain(installError text: String) -> String {
        if text.localizedCaseInsensitiveContains("maximum number") {
            return "iOS allows three apps from a free Apple account at a time, and Strata is one of them. Delete one from the Home Screen, then try again. (Apps inside Strata don't count.)"
        }
        if text.localizedCaseInsensitiveContains("MismatchedApplicationIdentifier") {
            return "This app is already installed with another signature. Delete it from the Home Screen first; that also deletes its data."
        }
        return text
    }
}
