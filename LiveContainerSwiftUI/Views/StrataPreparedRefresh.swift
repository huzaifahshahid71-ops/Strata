import Foundation

/// Mobile data is the only connection, and iOS doesn't accept the new profiles while it is on.
struct StrataMobileDataError: LocalizedError {
    var errorDescription: String? { "Almost done: Apple's new signature is ready. Now turn mobile data off for a few seconds and leave \(StrataVPN.name) on. Strata finishes by itself, then turn mobile data on again. Wi-Fi works too." }
}

/// The same with WireGuard, where turning mobile data off doesn't help: without any connection WireGuard pauses.
struct StrataWaitsForWiFi: LocalizedError {
    var errorDescription: String? { "Almost done: Apple's new signature is ready. Strata finishes on the next Wi-Fi." }
}

/// New profiles that Strata got from Apple but hasn't given to iOS yet. Getting them needs the internet; installing them
/// needs only the VPN. Keeping them lets a refresh finish later, with mobile data off, without asking Apple again.
struct StrataPreparedRefresh: Codable {
    let profiles: [Data], homeApps: [StrataHomeScreenApp], notes: [String]
    let expires: Date, made: Date, folder: String
    private static let file = LCPath.docPath.appendingPathComponent("Strata3/PreparedRefresh.plist")

    @MainActor static func current() -> StrataPreparedRefresh? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let value = try? PropertyListDecoder().decode(Self.self, from: data), !value.profiles.isEmpty,
              StrataRefreshPolicy.preparedIsUsable(made: value.made, expires: value.expires, folder: value.folder, installedFolder: StrataAppleAccount.installFolder,
                                                   installedExpiry: StrataRefreshExpiry.installedExpiry(), now: Date()) else { forget(); return nil }
        return value
    }
    func save() {
        do {
            try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Background refreshes read it while the iPhone is locked.
            try PropertyListEncoder().encode(self).write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // Tells the Shortcut, which may start in the next minutes when the iPhone joins Wi-Fi.
            LCUtils.appGroupUserDefault.set(made.addingTimeInterval(StrataRefreshPolicy.preparedLasts).timeIntervalSince1970, forKey: Self.pendingKey)
        } catch { NSLog("[Strata refresh] The new profiles couldn't be kept for later: %@", error.localizedDescription) }
    }
    static func forget() { try? FileManager.default.removeItem(at: file); LCUtils.appGroupUserDefault.removeObject(forKey: pendingKey) }
    private static let pendingKey = "StrataPreparedRefreshUntil"   // also read by StrataShortcutRefresh
}

extension StrataAppleAccount {
    /// Gives the prepared profiles to iOS through the VPN.
    func installPrepared(_ prepared: StrataPreparedRefresh, tunnel: Tunnel, report: @escaping @MainActor (String, Double) -> Void) async throws -> String {
        let refresh = StrataAutoRefresh.shared
        await refresh.networkKnown()
        report("Connecting through \(StrataVPN.name)…", 0.3)
        let mobileOnly = refresh.mobileOnly
        // The VPN may still be starting.
        let answers = mobileOnly ? false : await StrataAutoRefresh.tunnelAnswers(within: 12)
        StrataRefreshLog.add("install: mobile data only \(mobileOnly), tunnel answers \(answers)")
        try Task.checkCancellation()
        switch StrataRefreshPolicy.installStep(mobileOnly: mobileOnly, tunnelAnswers: answers) {
        case .needsMobileDataOff where StrataVPN.usesWireGuard:
            throw StrataWaitsForWiFi()
        case .needsMobileDataOff: throw StrataMobileDataError()
        case .needsVPN: throw StrataAddonError("Apple's new signature is ready, but \(StrataVPN.name) isn't connected. Connect it; Strata then finishes by itself.")
        case .install: break
        }
        let data = prepared.profiles, uuids = data.compactMap { StrataProfile(data: $0)?.uuid }
        do {
            try await Task.detached(priority: .userInitiated) {
                try StrataSelfRefresh.installProfiles(data, uuids: uuids, pairingFile: tunnel.pairing, address: tunnel.address, port: tunnel.port) { fraction, step in
                    Task { @MainActor in report(step, 0.3 + fraction * 0.5) }
                }
            }.value
        } catch {
            // Reached the iPhone and still refused: the next attempt starts over with Apple.
            if await StrataAutoRefresh.tunnelReachable() { StrataPreparedRefresh.forget() }
            throw error
        }
        StrataRefreshLog.add("Strata's profiles installed")
        StrataRenewedExpiry.record(prepared.expires)
        report("Refreshing your Home Screen apps…", 0.85)
        let others = await installHomeScreenProfiles(prepared.homeApps, tunnel: tunnel)
        StrataPreparedRefresh.forget()
        return (["Refreshed. Strata works until \(prepared.expires.formatted(date: .abbreviated, time: .shortened))."] + others + prepared.notes).joined(separator: " ")
    }
}

/// When each part of a refresh happened, for finding out why one didn't finish. Holds no account details.
enum StrataRefreshLog {
    private static let file = LCPath.docPath.appendingPathComponent("Strata3/RefreshLog.txt")
    @MainActor static func add(_ event: String) {
        let format = DateFormatter(); format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy-MM-dd HH:mm:ss.S"
        var lines = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        lines.append(format.string(from: Date()) + " " + event)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(lines.suffix(200).joined(separator: "\n").utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
