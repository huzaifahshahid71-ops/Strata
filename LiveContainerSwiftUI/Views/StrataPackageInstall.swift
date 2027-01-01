import SwiftUI
import UniformTypeIdentifiers
import StosSign_API
import StosSign_Common

// Installing from this iPhone, through the VPN, with the signed-in Apple account:
// a newer Strata over this one, and other apps on the Home Screen.

/// What an .ipa holds, read before anything is unpacked.
struct StrataPackage {
    let file: URL
    let info: [String: Any]
    let unpackedSize: UInt64
    /// Shared app groups it asks for, and whether its code mentions one without asking. See StrataAppPackage.
    let appGroups: [String], mentionsAppGroup: Bool
    var icon: Data? = nil
    /// Why it may not work on the Home Screen, or nil.
    var warning: String? { StrataPackagePolicy.appGroupWarning(name: name, groups: appGroups, mentioned: mentionsAppGroup) }
    var identifier: String { info["CFBundleIdentifier"] as? String ?? "" }
    var name: String { info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? identifier }
    var version: String { info["CFBundleShortVersionString"] as? String ?? "" }
    var isStrata: Bool { StrataPackagePolicy.isStrata(info) }
    var strataRevision: Int { (info["StrataRevision"] as? NSNumber)?.intValue ?? 0 }
    var strataVersion: String { "\(info["StrataMarketingVersion"] as? String ?? version) (r\(strataRevision))" }

    static func read(_ file: URL) async throws -> StrataPackage {
        try await Task.detached(priority: .userInitiated) {
            let scoped = file.startAccessingSecurityScopedResource(); defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            var size: UInt64 = 0
            let info = try StrataAppPackage.info(ofIPA: file, unpackedSize: &size)
            var mentioned = ObjCBool(false)
            let groups = StrataPackagePolicy.isStrata(info as? [String: Any] ?? [:]) ? [] : StrataAppPackage.appGroups(ofIPA: file, info: info, mentioned: &mentioned)
            return StrataPackage(file: file, info: info as? [String: Any] ?? [:], unpackedSize: size, appGroups: groups, mentionsAppGroup: mentioned.boolValue,
                                 icon: StrataAppPackage.icon(ofIPA: file, info: info))
        }.value
    }
    func checkSpace() throws {
        let free = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        let needed = StrataPackagePolicy.spaceNeeded(unpacked: unpackedSize)
        if let free, free < needed { throw StrataAddonError("Installing needs about \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) of free space for a moment; \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) is free.") }
    }
}

/// An app Strata put on the Home Screen, kept so it can be refreshed together with Strata.
struct StrataHomeScreenApp: Codable, Identifiable {
    let id: String   // bundle ID on this account
    var name: String, version: String
    /// The newest profile installed for it, and the certificate it is signed with (DER).
    var profile: Data, certificate: Data
    var problem: String?
    var expires: Date? { StrataProfile(data: profile)?.expiration }
}
@MainActor final class StrataHomeScreenApps: ObservableObject {
    static let shared = StrataHomeScreenApps()
    @Published private(set) var apps: [StrataHomeScreenApp]
    private static let file = LCPath.docPath.appendingPathComponent("Strata3/HomeScreenApps.plist")
    private init() { apps = (try? PropertyListDecoder().decode([StrataHomeScreenApp].self, from: Data(contentsOf: Self.file))) ?? [] }
    func update(_ app: StrataHomeScreenApp) {
        apps.removeAll { $0.id == app.id }; apps.append(app); missing.remove(app.id)
        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        save()
    }
    func forget(_ id: String) { apps.removeAll { $0.id == id }; missing.remove(id); save() }
    /// Apps that were deleted from the Home Screen since, as far as iOS said so.
    @Published private(set) var missing: Set<String> = []
    private var checking = false
    /// Asks iOS which of the apps are still there, and for icons Strata doesn't have yet. Needs the VPN; without it nothing changes.
    func check() async {
        guard !apps.isEmpty, !checking, !StrataAppleAccount.shared.refreshing, let own = Bundle.main.bundleIdentifier,
              StrataAutoRefresh.vpnConnected(), let tunnel = try? StrataAppleAccount.Tunnel.configured() else { return }
        checking = true; defer { checking = false }
        guard await StrataAutoRefresh.tunnelReachable() else { return }
        let ids = apps.map(\.id), icons = Set(ids.filter { !FileManager.default.fileExists(atPath: Self.icon($0).path) })
        guard let found = try? await Task.detached(priority: .utility, operation: {
            try StrataSelfRefresh.installedApps(ids + [own], icons: icons, pairingFile: tunnel.pairing, address: tunnel.address, port: tunnel.port)
        }).value, found[own] != nil else { return }   // an answer without Strata itself says nothing about the others
        for (id, png) in found where !png.isEmpty { Self.saveIcon(png, for: id) }
        missing = Set(ids.filter { found[$0] == nil })
        objectWillChange.send()
    }
    nonisolated static func icon(_ id: String) -> URL { StrataPhoneApps.iconDirectory.appendingPathComponent(id + ".png") }
    static func saveIcon(_ data: Data, for id: String) {
        guard StrataPhoneAppPolicy.validBundleIdentifier(id), let png = UIImage(data: data)?.pngData() else { return }
        try? FileManager.default.createDirectory(at: StrataPhoneApps.iconDirectory, withIntermediateDirectories: true)
        try? png.write(to: icon(id), options: .atomic)
        StrataPhoneApps.invalidateIcons()
    }
    private func save() {
        do {
            try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Background refreshes read it while the iPhone is locked.
            try PropertyListEncoder().encode(apps).write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { NSLog("[Strata install] The list of Home Screen apps couldn't be saved: %@", error.localizedDescription) }
    }
}

extension StrataAppleAccount {
    private nonisolated static var workFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("StrataInstall", isDirectory: true) }

    // MARK: Updating Strata

    /// Signs a newer Strata with this install's identity and installs it over this one. Apps and data stay.
    func updateStrata(_ package: StrataPackage) async throws -> String {
        try await exclusively {
            guard package.isStrata else { throw StrataAddonError("This isn't a Strata package.") }
            try package.checkSpace()
            let tunnel = try Tunnel.configured()
            guard await StrataAutoRefresh.tunnelReachable() else { throw StrataAddonError("Connect \(StrataVPN.name) first.") }
            let plan = try await planRenewal { self.progress($0, $1) }
            guard let identity = [StrataIdentity.pending(), StrataIdentity.current()].compactMap({ $0 }).first(where: plan.covers) else {
                throw StrataAddonError("There is no valid certificate on this iPhone to sign the update with. Tap Create a certificate in Apple Account & Signing, then try again.")
            }
            guard let main = plan.mainProfile else { throw StrataAddonError("Strata's new profile is missing. Nothing was changed.") }
            let installed = plan.bundles, profiles = plan.profiles, work = Self.workFolder
            defer { try? FileManager.default.removeItem(at: work) }
            _ = await renewHomeScreenApps(plan: plan, tunnel: tunnel) { self.progress($0, 0.25) }
            try Task.checkCancellation()
            progress("Unpacking Strata \(package.strataVersion)…", 0.3)
            let ipa = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                let folder = work.appendingPathComponent("ipa", isDirectory: true), file = package.file
                let scoped = file.startAccessingSecurityScopedResource(); defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                let app = try StrataAppPackage.unpackIPA(file, into: folder) { _ in }
                let entitlements = try StrataSelfRefresh.adoptInstalledIdentity(inApp: app)
                Task { @MainActor in self.progress("Signing Strata \(package.strataVersion)…", 0.35) }
                // Extensions this Strata doesn't have yet share its main App ID.
                let byBundle = entitlements.reduce(into: [String: Data]()) { $0[$1.key] = (installed[$1.key].flatMap { profiles[$0.appID] } ?? main).data }
                try StrataSelfRefresh.signApp(app, p12: identity.p12, password: identity.password, profiles: byBundle, entitlements: entitlements, work: work)
                let signed = work.appendingPathComponent("Strata.ipa")
                try StrataAppPackage.packPayload(in: folder, toIPA: signed)
                return signed
            }.value
            try Task.checkCancellation()
            try await replaceStrata(with: ipa, profile: main.uuid, updatedFrom: StrataVersion.display, tunnel: tunnel) { self.progress($0, 0.45 + $1 * 0.55) }
            return "Strata \(package.strataVersion) is installed. Close Strata and open it again."
        }
    }

    // MARK: Installing another app

    func installOnHomeScreen(_ package: StrataPackage, extensions: Bool, extraMemory: Bool) async throws -> String {
        try await exclusively {
            guard !package.isStrata else { throw StrataAddonError("This is Strata itself, so it is installed as an update.") }
            guard !StrataPackagePolicy.requires(newerThan: UIDevice.current.systemVersion, minimum: package.info["MinimumOSVersion"] as? String) else {
                throw StrataAddonError("\(package.name) needs iOS \(package.info["MinimumOSVersion"] as? String ?? "") or later.")
            }
            try package.checkSpace()
            let tunnel = try Tunnel.configured()
            guard await StrataAutoRefresh.tunnelReachable() else { throw StrataAddonError("Connect \(StrataVPN.name) first.") }
            guard let identity = StrataIdentity.current(), let certificate = identity.certificate else {
                throw StrataAddonError("There is no certificate to sign apps with yet. See Apple Account & Signing.")
            }
            progress("Signing in to Apple…", 0.02)
            let (session, team) = try await activeSession()
            let identifier = StrataPackagePolicy.identifier(original: package.identifier, team: team.identifier)
            // Never over Strata or one of its extensions.
            guard let own = Bundle.main.bundleIdentifier, identifier != own, !identifier.hasPrefix(own + ".") else {
                throw StrataAddonError("This app has Strata's own ID, so installing it would replace Strata. Add it inside Strata instead.")
            }

            let work = Self.workFolder, folder = work.appendingPathComponent("ipa", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: work) }
            progress("Unpacking \(package.name)…", 0.05)
            // Before Apple is asked for anything: a package that can't be used shouldn't cost an App ID.
            let app = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                let file = package.file
                let scoped = file.startAccessingSecurityScopedResource(); defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                let app = try StrataAppPackage.unpackIPA(file, into: folder) { fraction in Task { @MainActor in self.progress("Unpacking \(package.name)…", 0.05 + fraction * 0.15) } }
                guard !StrataAppPackage.isEncrypted(app) else { throw StrataAddonError("\(package.name) is still encrypted by the App Store, so it can't be signed. It needs a decrypted package.") }
                try Self.prepare(app, original: package.identifier, identifier: identifier, extensions: extensions)
                return app
            }.value
            try Task.checkCancellation()

            progress("Registering the app with Apple…", 0.22)
            let listed = try await portal("ios/listAppIds", session: session, team: team)["appIds"] as? [[String: Any]] ?? []
            let profile = try await appProfile(identifier: identifier, name: package.name, extraMemory: extraMemory, listed: listed, session: session, team: team)
            guard profile.certificates.contains(certificate) else {
                throw StrataAddonError("Apple no longer accepts the certificate on this iPhone. Create one in Apple Account & Signing, refresh Strata, then try again.")
            }
            guard StrataThisDevice.isListed(in: profile.devices) else {
                throw StrataAddonError("Apple's profile for this app doesn't list this iPhone, so it wasn't installed.")
            }

            progress("Signing \(package.name)…", 0.3)
            let ipa = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                try StrataSelfRefresh.signOtherApp(app, p12: identity.p12, password: identity.password, profile: profile.data,
                                                   applicationIdentifier: team.identifier + "." + identifier, work: work)
                let signed = work.appendingPathComponent("App.ipa")
                try StrataAppPackage.packPayload(in: folder, toIPA: signed)
                try? FileManager.default.removeItem(at: folder)   // frees the space before iOS makes its copy
                return signed
            }.value
            try Task.checkCancellation()
            do { try await self.install(ipa, replacingStrata: false, tunnel: tunnel) { self.progress($0, 0.45 + $1 * 0.55) } } catch {
                throw StrataAddonError(StrataPackagePolicy.explain(installError: error.localizedDescription))
            }
            if let icon = package.icon { StrataHomeScreenApps.saveIcon(icon, for: identifier) }
            StrataHomeScreenApps.shared.update(StrataHomeScreenApp(id: identifier, name: package.name, version: package.version, profile: profile.data, certificate: certificate))
            return "\(package.name) is on your Home Screen. Strata refreshes it together with itself."
        }
    }

    /// The app's own files: new ID, and without what can't work in a copy signed here.
    private nonisolated static func prepare(_ app: URL, original: String, identifier: String, extensions: Bool) throws {
        let files = FileManager.default
        for name in ["_CodeSignature", "SC_Info", "Watch", "com.apple.WatchPlaceholder", "AppClips", "embedded.mobileprovision"] + (extensions ? [] : ["PlugIns", "Extensions"]) {
            let item = app.appendingPathComponent(name)
            if files.fileExists(atPath: item.path) { try files.removeItem(at: item) }
        }
        try edit(app) { $0["CFBundleIdentifier"] = identifier; $0["UISupportedDevices"] = nil }
        for folder in ["PlugIns", "Extensions"] {
            for item in (try? files.contentsOfDirectory(at: app.appendingPathComponent(folder), includingPropertiesForKeys: nil)) ?? [] where item.pathExtension == "appex" {
                let current = NSDictionary(contentsOf: item.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String ?? ""
                if let new = StrataPackagePolicy.extensionIdentifier(current, original: original, new: identifier) { try edit(item) { $0["CFBundleIdentifier"] = new } }
                else { try files.removeItem(at: item) }   // iOS refuses the app with an extension that isn't named after it
            }
        }
    }
    private nonisolated static func edit(_ bundle: URL, _ change: (inout [String: Any]) -> Void) throws {
        let file = bundle.appendingPathComponent("Info.plist")
        guard var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any] else { throw StrataAddonError("The app's Info.plist can't be read.") }
        change(&info)
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: file, options: .atomic)
    }

    /// The App ID's profile, registering the App ID first when Apple doesn't have it (any more).
    private func appProfile(identifier: String, name: String, extraMemory: Bool, listed: [[String: Any]], session: AppleAPISession, team: Team) async throws -> StrataProfile {
        var item = listed.first { $0["identifier"] as? String == identifier }
        let appIDName = StrataPackagePolicy.appIDName(name)
        if item == nil { item = try await portal("ios/addAppId", ["identifier": identifier, "name": appIDName], session: session, team: team)["appId"] as? [String: Any] }
        guard let id = item?["appIdId"] as? String else { throw StrataAddonError("Apple didn't register an App ID for \(name).") }
        var profile = try await freshProfile(id, always: false, session: session, team: team)
        let memoryKey = "com.apple.developer.kernel.increased-memory-limit"
        if extraMemory, profile.entitlements[memoryKey] == nil {
            _ = try await AppleAPI.shared.updateAppID(AppID(name: appIDName, identifier: id, bundleIdentifier: identifier, expirationDate: nil, features: [:]),
                                                      capabilities: ["INCREASED_MEMORY_LIMIT"], team: team, session: session)
            profile = try await freshProfile(id, always: true, session: session, team: team)
        }
        guard profile.applicationIdentifier == team.identifier + "." + identifier, profile.expiration > Date() else { throw StrataAddonError("Apple's profile for \(name) can't be used.") }
        return profile
    }

    /// Uploads and installs. The call that waits for iOS has no time limit of its own, so this stops waiting after
    /// five minutes without any news, and shows meanwhile that it is still waiting.
    func install(_ ipa: URL, replacingStrata: Bool, tunnel: Tunnel, report: @escaping @MainActor (String, Double) -> Void) async throws {
        var news = Date(), step = "", fraction = 0.0
        var watch: Task<Void, Never>?
        defer { watch?.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var waiting: CheckedContinuation<Void, Error>? = continuation
            let finish: @MainActor (Result<Void, Error>) -> Void = { waiting?.resume(with: $0); waiting = nil }
            Task.detached(priority: .userInitiated) {
                do {
                    try StrataSelfRefresh.installIPA(ipa, replacingStrata: replacingStrata, pairingFile: tunnel.pairing, address: tunnel.address, port: tunnel.port) { now, text in
                        Task { @MainActor in
                            guard waiting != nil else { return }
                            news = Date(); step = text; fraction = now; report(text, now)
                        }
                    }
                    await finish(.success(()))
                } catch { await finish(.failure(error)) }
            }
            watch = Task { @MainActor in
                while (try? await Task.sleep(nanoseconds: 1_000_000_000)) != nil {
                    let quiet = Int(Date().timeIntervalSince(news))
                    if quiet >= 300 { finish(.failure(StrataAddonError("iOS hasn't answered for 5 minutes, so the installation isn't confirmed. Check \(StrataVPN.name) and try again."))); return }
                    if quiet >= 5, !replacingStrata { report("\(step) Waiting for iOS (\(quiet) s)", fraction) }
                }
            }
        }
    }

    // MARK: Refreshing the installed apps

    /// New profiles for the apps Strata put on the Home Screen. A problem with one of them never stops Strata's own refresh.
    func renewHomeScreenApps(plan: RenewalPlan, tunnel: Tunnel, report: (String) -> Void) async -> [String] {
        let prepared = await prepareHomeScreenApps(plan: plan, report: report)
        return await installHomeScreenProfiles(prepared.apps, tunnel: tunnel) + prepared.problems
    }
    /// The part that needs Apple.
    func prepareHomeScreenApps(plan: RenewalPlan, only: String? = nil, report: (String) -> Void) async -> (apps: [StrataHomeScreenApp], problems: [String]) {
        let store = StrataHomeScreenApps.shared
        guard !store.apps.isEmpty else { return ([], []) }
        if only == nil { report("Refreshing your Home Screen apps…") }
        var renewed: [StrataHomeScreenApp] = [], problems: [String] = []
        for var app in store.apps where only == nil || app.id == only {
            if Task.isCancelled { return ([], []) }
            do {
                guard let previous = StrataProfile(data: app.profile) else { throw StrataAddonError("its record is damaged. Install it again.") }
                let extraMemory = previous.entitlements["com.apple.developer.kernel.increased-memory-limit"] != nil
                let profile = try await appProfile(identifier: app.id, name: app.name, extraMemory: extraMemory, listed: plan.registered, session: plan.session, team: plan.team)
                guard profile.certificates.contains(app.certificate) else { throw StrataAddonError("it was signed with a certificate that is no longer valid. Install it again; its data stays.") }
                let lacking = profile.missing(signed: previous.entitlements, previous: previous)
                guard lacking.isEmpty else { throw StrataAddonError("Apple's new profile lacks \(lacking.joined(separator: ", ")).") }
                app.profile = profile.data; app.problem = nil
                renewed.append(app)
            } catch { app.problem = error.localizedDescription; store.update(app); problems.append("\(app.name) wasn't refreshed: \(error.localizedDescription)") }
        }
        return (renewed, problems)
    }
    /// The part that needs the VPN.
    func installHomeScreenProfiles(_ prepared: [StrataHomeScreenApp], tunnel: Tunnel) async -> [String] {
        // One removed from the list in the meantime stays removed.
        let store = StrataHomeScreenApps.shared, renewed = prepared.filter { app in store.apps.contains { $0.id == app.id } }
        guard !renewed.isEmpty else { return [] }
        let data = renewed.map(\.profile), uuids = data.compactMap { StrataProfile(data: $0)?.uuid }
        do {
            try await Task.detached(priority: .userInitiated) {
                try StrataSelfRefresh.installProfiles(data, uuids: uuids, pairingFile: tunnel.pairing, address: tunnel.address, port: tunnel.port) { _, _ in }
            }.value
            renewed.forEach(store.update)
            return ["\(renewed.count) Home Screen app\(renewed.count == 1 ? "" : "s") refreshed too."]
        } catch { return ["Your Home Screen apps weren't refreshed: \(error.localizedDescription)"] }
    }

    /// Only one of them, when its own days button is tapped.
    func renewHomeScreenApp(_ id: String, report: @escaping @MainActor (String, Double) -> Void) async throws -> String {
        guard let app = StrataHomeScreenApps.shared.apps.first(where: { $0.id == id }) else { throw StrataAddonError("This app is no longer in the list.") }
        let tunnel = try Tunnel.configured()
        report("Signing in to Apple…", 0.05)
        let (session, team) = try await activeSession()
        report("Getting a new profile for \(app.name)…", 0.25)
        let registered = try await portal("ios/listAppIds", session: session, team: team)["appIds"] as? [[String: Any]] ?? []
        try Task.checkCancellation()
        let prepared = await prepareHomeScreenApps(plan: RenewalPlan(session: session, team: team, bundles: [:], profiles: [:], registered: registered), only: id) { report($0, 0.4) }
        try Task.checkCancellation()
        guard let renewed = prepared.apps.first else { throw StrataAddonError(prepared.problems.first ?? "\(app.name) wasn't refreshed.") }
        report("Connecting through \(StrataVPN.name)…", 0.6)
        guard await StrataAutoRefresh.tunnelAnswers(within: 12) else { throw StrataAddonError("\(StrataVPN.name) isn't connected. Connect it, then refresh \(app.name) again.") }
        report("Refreshing \(app.name)…", 0.75)
        let data = renewed.profile, uuid = StrataProfile(data: renewed.profile)?.uuid ?? ""
        try await Task.detached(priority: .userInitiated) {
            try StrataSelfRefresh.installProfiles([data], uuids: [uuid], pairingFile: tunnel.pairing, address: tunnel.address, port: tunnel.port) { _, _ in }
        }.value
        StrataHomeScreenApps.shared.update(renewed)
        return "\(app.name) is refreshed" + (renewed.expires.map { ". It works until \($0.formatted(date: .abbreviated, time: .shortened))." } ?? ".")
    }

    // MARK: Deleting one

    func deleteHomeScreenApp(_ app: StrataHomeScreenApp) async throws -> String {
        try await exclusively {
            let tunnel = try Tunnel.configured(), id = app.id
            progress("Deleting \(app.name)…", 0.2)
            guard await StrataAutoRefresh.tunnelReachable() else { throw StrataAddonError("Connect \(StrataVPN.name) first, or delete \(app.name) from the Home Screen.") }
            try await Task.detached(priority: .userInitiated) { try StrataSelfRefresh.deleteApp(id, pairingFile: tunnel.pairing, address: tunnel.address, port: tunnel.port) }.value
            StrataHomeScreenApps.shared.forget(id)
            return "\(app.name) was deleted."
        }
    }
}
