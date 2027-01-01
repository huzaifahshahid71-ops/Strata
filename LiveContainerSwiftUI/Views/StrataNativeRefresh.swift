import SwiftUI
import Security
import StosSign_API
import StosSign_Common

// Strata's own refresh.
//
// Normally only the 7-day provisioning profiles are renewed: Apple makes new ones and misagent installs them, so
// nothing is signed or reinstalled (how AltStore, SideStore and BariStore refresh). Strata is signed again only
// when the certificate it was signed with is no longer in the new profile, or a new certificate was made here.

// MARK: - Provisioning profiles

struct StrataProfile {
    let data: Data
    let uuid: String
    let expiration: Date
    let certificates: [Data]
    let devices: Set<String>
    let entitlements: [String: Any]
    var applicationIdentifier: String { entitlements["application-identifier"] as? String ?? "" }

    init?(data: Data) {
        guard data.count < 4_000_000, let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
              let uuid = plist["UUID"] as? String, let expiration = plist["ExpirationDate"] as? Date,
              let entitlements = plist["Entitlements"] as? [String: Any] else { return nil }
        self.data = data; self.uuid = uuid; self.expiration = expiration; self.entitlements = entitlements
        certificates = plist["DeveloperCertificates"] as? [Data] ?? []
        devices = Set(plist["ProvisionedDevices"] as? [String] ?? [])
    }
    init?(file: URL) {
        guard let data = try? Data(contentsOf: file) else { return nil }
        self.init(data: data)
    }

    /// Whether a profile's value for an entitlement allows what an app is signed with ("TEAM.*" and "*" are wildcards).
    static func allows(_ allowed: Any?, _ signed: Any) -> Bool {
        if let list = signed as? [Any] { return list.allSatisfy { allows(allowed, $0) } }
        // A disabled entitlement needs no permission.
        if let number = signed as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID(), !number.boolValue { return true }
        guard let allowed else { return false }
        if let options = allowed as? [Any] { return options.contains { allows($0, signed) } }
        if let pattern = allowed as? String, let value = signed as? String {
            return pattern.hasSuffix("*") ? value.hasPrefix(String(pattern.dropLast())) : pattern == value
        }
        return (allowed as AnyObject).isEqual(signed)
    }

    /// Entitlements an app is signed with that `previous` allows and this profile wouldn't. iOS refuses to open an
    /// app like that, so a profile with any of these is never installed.
    func missing(signed: [String: Any], previous: StrataProfile) -> [String] {
        signed.filter { key, value in Self.allows(previous.entitlements[key], value) && !Self.allows(entitlements[key], value) }.map(\.key).sorted()
    }
}

// MARK: - Saved sign-in and pending certificate

/// Keychain items of the native refresh. This iPhone only; never synchronised or backed up to another device.
enum StrataRefreshKeychain {
    private static let service = "com.strata.native-refresh"
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    static func read(_ account: String) -> [String: Data]? {
        var q = query(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? PropertyListDecoder().decode([String: Data].self, from: data)
    }
    @discardableResult static func write(_ account: String, _ value: [String: Data]) -> Bool {
        guard let data = try? PropertyListEncoder().encode(value) else { return false }
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound { return SecItemAdd(query(account).merging(attributes) { $1 } as CFDictionary, nil) == errSecSuccess }
        return status == errSecSuccess
    }
    static func remove(_ account: String) { SecItemDelete(query(account) as CFDictionary) }
}

struct StrataSavedSession {
    /// `server` is where the sign-in data comes from: an address, or StrataOnDeviceAnisette.route.
    let dsid: String, token: String, server: String, teamID: String, name: String
    static func load() -> StrataSavedSession? {
        guard let item = StrataRefreshKeychain.read("session") else { return nil }
        let text = { (key: String) in item[key].flatMap { String(data: $0, encoding: .utf8) } ?? "" }
        let saved = StrataSavedSession(dsid: text("dsid"), token: text("token"), server: text("server"), teamID: text("team"), name: text("name"))
        return saved.dsid.isEmpty || saved.token.isEmpty ? nil : saved
    }
    func save() { StrataRefreshKeychain.write("session", ["dsid": Data(dsid.utf8), "token": Data(token.utf8), "server": Data(server.utf8), "team": Data(teamID.utf8), "name": Data(name.utf8)]) }
    static func forget() { StrataRefreshKeychain.remove("session") }
}

struct StrataIdentity {
    let p12: Data, password: String
    /// The certificate in the .p12, as DER.
    var certificate: Data? {
        var items: CFArray?
        guard SecPKCS12Import(p12 as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items) == errSecSuccess,
              let identity = (items as? [[String: Any]])?.first?[kSecImportItemIdentity as String] else { return nil }
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity as! SecIdentity, &certificate)
        return certificate.map { SecCertificateCopyData($0) as Data }
    }
    /// Signs the apps added to Strata now.
    static func current() -> StrataIdentity? {
        guard let p12 = LCUtils.certificateData(), let password = LCSharedUtils.certificatePassword() else { return nil }
        return StrataIdentity(p12: p12, password: password)
    }
    /// Made here, but not used until Strata itself is signed with it.
    static func pending() -> StrataIdentity? {
        guard let item = StrataRefreshKeychain.read("pending-identity"), let p12 = item["p12"],
              let password = item["password"].flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        return StrataIdentity(p12: p12, password: password)
    }
}

// MARK: - Expiry of the profiles installed by a profile-only refresh

/// A profile-only refresh doesn't touch the file inside Strata, so its new expiry is recorded here. It only counts
/// for the exact install it was made for.
enum StrataRenewedExpiry {
    private static var defaults: UserDefaults { LCUtils.appGroupUserDefault }
    private static var installUUID: String? {
        Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { StrataProfile(file: $0) }?.uuid
    }
    static func record(_ date: Date) {
        guard let installUUID else { return }
        defaults.set(["install": installUUID, "expires": date] as [String: Any], forKey: "StrataRenewedExpiry")
    }
    static func current() -> Date? {
        guard let value = defaults.dictionary(forKey: "StrataRenewedExpiry"), let install = value["install"] as? String,
              install == installUUID else { return nil }
        return value["expires"] as? Date
    }
}

/// This iPhone's identifier. Apps can't ask iOS for it, but Strata's own profile lists the devices it may run on.
enum StrataThisDevice {
    private static let key = "StrataDeviceIdentifier"
    private static let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { StrataProfile(file: $0) }
    private static var installed: Set<String> { profile?.devices ?? [] }
    private static var known: String? {
        if installed.count == 1 { return installed.first }
        // A backup restored on another iPhone brings the old one's along.
        return LCUtils.appGroupUserDefault.string(forKey: key).flatMap { installed.isEmpty || installed.contains($0) ? $0 : nil }
    }
    static func isListed(in devices: Set<String>) -> Bool { known.map(devices.contains) ?? installed.isSubset(of: devices) }
    /// What to register: this iPhone. When it can't be told apart, the devices the same account had before.
    @MainActor static func identifiers(team: String) async throws -> [String] {
        if let known { return [known] }
        if await StrataAutoRefresh.tunnelReachable(), let tunnel = try? StrataAppleAccount.Tunnel.configured(),
           let id = try? await Task.detached(operation: { try StrataSelfRefresh.deviceIdentifier(pairingFile: tunnel.pairing, address: tunnel.address, port: tunnel.port) }).value {
            LCUtils.appGroupUserDefault.set(id, forKey: key)
            return [id]
        }
        if !installed.isEmpty, installed.count <= 10, profile?.applicationIdentifier.hasPrefix(team + ".") == true { return installed.sorted() }
        throw StrataAddonError("This Apple ID doesn't know this iPhone yet. Connect \(StrataVPN.name) and try again, so that Strata can register it.")
    }
}

// MARK: - Developer services

extension StrataAppleAccount {
    /// One request to Apple's developer services; throws Apple's own message when it refuses.
    func portal(_ endpoint: String, _ parameters: [String: String] = [:], session: AppleAPISession, team: Team?) async throws -> [String: Any] {
        let reply: [String: Any]
        do {
            reply = try await AppleAPI.shared.sendRequestWithURL(requestURL: AppleAPI.shared.qhURL.appendingPathComponent(endpoint + ".action"),
                                                                additionalParameters: parameters, session: session, team: team)
        } catch let error as URLError { throw error } catch {
            throw StrataAddonError("Apple's reply couldn't be read. If this keeps happening, sign in again.")
        }
        let code = (reply["resultCode"] as? NSNumber)?.intValue ?? 0
        guard code == 0 else {
            if code == 1100 { throw StrataAddonError(signedOutByApple()) }
            throw StrataAddonError("\((reply["userString"] as? String) ?? (reply["resultString"] as? String) ?? "Apple refused the request.") (\(code))")
        }
        return reply
    }

    // MARK: App IDs

    /// Makes sure the App ID has what Strata is signed with. Returns whether something was changed.
    func restore(_ missing: [String], signed: [String: Any], appID: (id: String, identifier: String, name: String, groupsOn: Bool),
                         session: AppleAPISession, team: Team) async throws -> Bool {
        var changed = false
        let groupsKey = "com.apple.security.application-groups", memoryKey = "com.apple.developer.kernel.increased-memory-limit"
        if missing.contains(memoryKey) {
            _ = try await AppleAPI.shared.updateAppID(AppID(name: appID.name, identifier: appID.id, bundleIdentifier: appID.identifier, expirationDate: nil, features: [:]),
                                                      capabilities: ["INCREASED_MEMORY_LIMIT"], team: team, session: session)
            changed = true
        }
        if missing.contains(groupsKey), let wanted = signed[groupsKey] as? [String], !wanted.isEmpty {
            if !appID.groupsOn { _ = try await portal("ios/updateAppId", ["appIdId": appID.id, "APG3427HIY": "true"], session: session, team: team) }
            let listed = try await portal("ios/listApplicationGroups", session: session, team: team)["applicationGroupList"] as? [[String: Any]] ?? []
            var ids: [String] = []
            for group in wanted {
                if let known = listed.first(where: { $0["identifier"] as? String == group })?["applicationGroup"] as? String { ids.append(known); continue }
                let made = try await portal("ios/addApplicationGroup", ["identifier": group, "name": "Strata " + group.filter { $0.isLetter || $0.isNumber }], session: session, team: team)
                if let id = (made["applicationGroup"] as? [String: Any])?["applicationGroup"] as? String { ids.append(id) }
            }
            _ = try await portal("ios/assignApplicationGroupToAppId", ["appIdId": appID.id, "applicationGroups": ids.joined(separator: ",")], session: session, team: team)
            changed = true
        }
        return changed
    }

    private func downloadProfile(_ appIDID: String, session: AppleAPISession, team: Team) async throws -> (profile: StrataProfile, portalID: String) {
        let reply = try await portal("ios/downloadTeamProvisioningProfile", ["appIdId": appIDID, "DTDK_Platform": "ios"], session: session, team: team)
        guard let item = reply["provisioningProfile"] as? [String: Any], let data = item["encodedProfile"] as? Data, let profile = StrataProfile(data: data) else {
            throw StrataAddonError("Apple sent no usable provisioning profile.")
        }
        return (profile, item["provisioningProfileId"] as? String ?? "")
    }
    /// Apple keeps handing out the profile it already made, so an older one is deleted there first. That doesn't
    /// touch the profile installed on this iPhone.
    func freshProfile(_ appIDID: String, always: Bool, session: AppleAPISession, team: Team) async throws -> StrataProfile {
        var always = always, first: (profile: StrataProfile, portalID: String)
        do {
            first = try await downloadProfile(appIDID, session: session, team: team)
            // Apple knows other devices of this account, but not this one (any more).
            if !StrataThisDevice.isListed(in: first.profile.devices), try await registerDevice(session: session, team: team) { always = true }
        } catch let error as StrataAddonError where error.text.contains("(8220)") {   // "Your team has no devices"
            _ = try await registerDevice(session: session, team: team)
            first = try await downloadProfile(appIDID, session: session, team: team)
        }
        guard always || first.profile.expiration.timeIntervalSinceNow < 6.5 * 86_400, !first.portalID.isEmpty else { return first.profile }
        _ = try? await portal("ios/deleteProvisioningProfile", ["provisioningProfileId": first.portalID], session: session, team: team)
        return try await downloadProfile(appIDID, session: session, team: team).profile
    }

    /// Registers this iPhone on the Apple account, without which Apple makes no profile for it. Returns whether that was new.
    private func registerDevice(session: AppleAPISession, team: Team) async throws -> Bool {
        let plain = { (id: String) in id.filter { $0 != "-" }.lowercased() }
        let listed = Set((try await portal("ios/listDevices", session: session, team: team)["devices"] as? [[String: Any]] ?? []).compactMap { ($0["deviceNumber"] as? String).map(plain) })
        var added = false
        for id in try await StrataThisDevice.identifiers(team: team.identifier) where !listed.contains(plain(id)) {
            do { _ = try await portal("ios/addDevice", ["deviceNumber": id, "name": UIDevice.current.model + " (Strata)", "DTDK_Platform": "ios"], session: session, team: team); added = true }
            catch let error as StrataAddonError where error.text.contains("(35)") {}   // already registered
        }
        StrataRefreshLog.add("this device was \(added ? "registered with Apple" : "already registered with Apple")")
        return added
    }

    // MARK: Refresh

    /// How to reach this iPhone's own services through the VPN.
    struct Tunnel {
        let pairing: String, address: String, port: UInt16
        @MainActor static func configured() throws -> Tunnel {
            let pairing = LiveBoardBuiltInJIT.pairingURL.path
            guard FileManager.default.fileExists(atPath: pairing) else { throw StrataAddonError("Make a pairing file first: Apple Account & Signing → Pairing file.") }
            let defaults = LCUtils.appGroupUserDefault
            StrataVPN.ready()
            return Tunnel(pairing: pairing, address: defaults.string(forKey: "StrataJITDeviceAddress") ?? "10.7.0.1",
                          port: UInt16(defaults.string(forKey: "StrataJITRemotePairPort") ?? "") ?? 49152)
        }
    }
    /// New profiles for everything in the installed Strata, checked so that it can open with them.
    struct RenewalPlan {
        let session: AppleAPISession, team: Team
        let bundles: [String: (appID: String, entitlements: [String: Any], previous: StrataProfile)]   // by path in Strata.app
        let profiles: [String: StrataProfile]   // by App ID
        let registered: [[String: Any]]   // Apple's App ID list
        var mainProfile: StrataProfile? { bundles[""].flatMap { profiles[$0.appID] } }
        func covers(_ identity: StrataIdentity) -> Bool { identity.certificate.map { der in profiles.values.allSatisfy { $0.certificates.contains(der) } } ?? false }
    }

    func planRenewal(report: @escaping @MainActor (String, Double) -> Void) async throws -> RenewalPlan {

        report("Signing in to Apple…", 0.02)
        let (session, team) = try await activeSession()
        try Task.checkCancellation()

        // What Strata and each extension are signed with now. With "Use Main Profile" they share one App ID.
        let bundle = Bundle.main.bundleURL
        let signed = StrataSelfRefresh.installedEntitlements(inApp: bundle) as? [String: [String: Any]] ?? [:]
        guard let mainProfile = StrataProfile(file: bundle.appendingPathComponent("embedded.mobileprovision")), signed[""] != nil else {
            throw StrataAddonError("Strata's own signature couldn't be read, so nothing was changed.")
        }
        var bundles: [String: (appID: String, entitlements: [String: Any], previous: StrataProfile)] = [:]
        for (relative, entitlements) in signed {
            let own = entitlements["application-identifier"] as? String ?? signed[""]?["application-identifier"] as? String
            guard let appID = own, appID.hasPrefix(team.identifier + ".") else {
                throw StrataAddonError("Strata is installed with a different Apple ID (team \(mainProfile.applicationIdentifier.prefix(10))). Sign in with that one.")
            }
            let previous = relative.isEmpty ? mainProfile : StrataProfile(file: bundle.appendingPathComponent(relative + "/embedded.mobileprovision")) ?? mainProfile
            bundles[relative] = (String(appID.dropFirst(team.identifier.count + 1)), entitlements, previous)
        }

        report("Getting new profiles from Apple…", 0.1)
        var registered = try await portal("ios/listAppIds", session: session, team: team)["appIds"] as? [[String: Any]] ?? []
        var profiles: [String: StrataProfile] = [:]   // by App ID
        for identifier in Set(bundles.values.map(\.appID)).sorted() {
            try Task.checkCancellation()
            let users = bundles.values.filter { $0.appID == identifier }
            if !registered.contains(where: { $0["identifier"] as? String == identifier }) {
                report("Registering Strata's App ID again…", 0.15)
                guard let made = try await portal("ios/addAppId", ["identifier": identifier, "name": "Strata"], session: session, team: team)["appId"] as? [String: Any] else {
                    throw StrataAddonError("Apple didn't register the App ID \(identifier).")
                }
                registered.append(made)
            }
            guard let item = registered.first(where: { $0["identifier"] as? String == identifier }), let id = item["appIdId"] as? String else {
                throw StrataAddonError("Apple didn't return the App ID \(identifier).")
            }
            let missing = { (profile: StrataProfile) in users.flatMap { profile.missing(signed: $0.entitlements, previous: $0.previous) } }
            var profile = try await freshProfile(id, always: false, session: session, team: team)
            if !missing(profile).isEmpty {
                report("Restoring Strata's permissions…", 0.2)
                let groupsOn = ((item["features"] as? [String: Any])?["APG3427HIY"] as? NSNumber)?.boolValue ?? false
                var restored = false
                for user in users {
                    let lacking = profile.missing(signed: user.entitlements, previous: user.previous)
                    if !lacking.isEmpty, try await restore(lacking, signed: user.entitlements, appID: (id, identifier, item["name"] as? String ?? "Strata", groupsOn), session: session, team: team) { restored = true }
                }
                if restored { profile = try await freshProfile(id, always: true, session: session, team: team) }
            }
            // Everything below protects an app that opens now from getting a profile it can't open with.
            let still = Set(missing(profile)).sorted()
            guard still.isEmpty else { throw StrataAddonError("Apple's new profile lacks \(still.joined(separator: ", ")), so it wasn't installed. Strata is unchanged.") }
            guard profile.applicationIdentifier == team.identifier + "." + identifier else { throw StrataAddonError("Apple's new profile is for another App ID, so it wasn't installed.") }
            guard StrataThisDevice.isListed(in: profile.devices) else { throw StrataAddonError("Apple's new profile doesn't list this iPhone, so it wasn't installed.") }
            guard profile.expiration > Date() else { throw StrataAddonError("Apple's new profile has already expired. Check this iPhone's date.") }
            profiles[identifier] = profile
        }
        return RenewalPlan(session: session, team: team, bundles: bundles, profiles: profiles, registered: registered)
    }

    /// Renews Strata's signature. `interactive` also allows signing Strata again, which closes it.
    /// Returns one plain sentence for the screen or the Shortcut.
    /// `others`: also the apps Strata put on the Home Screen.
    func renew(interactive: Bool, others includeOthers: Bool = true, report: @escaping @MainActor (String, Double) -> Void) async throws -> String {
        let tunnel = try Tunnel.configured()
        // An earlier attempt got everything from Apple but couldn't reach the iPhone's own address.
        if let prepared = StrataPreparedRefresh.current(), !interactive || StrataIdentity.pending() == nil {
            return try await installPrepared(prepared, tunnel: tunnel, report: report)
        }
        let plan = try await planRenewal(report: report)
        let bundle = Bundle.main.bundleURL, bundles = plan.bundles, profiles = plan.profiles

        // A signature contains its certificate, so the certificate Strata is signed with is one found in its executable.
        let listed = bundles.mapValues { profiles[$0.appID]?.certificates ?? [] }
        let sameCertificate = await Task.detached(priority: .userInitiated) {
            listed.allSatisfy { relative, certificates in StrataSelfRefresh.bundle(relative, inApp: bundle, isSignedWithAnyOf: certificates) }
        }.value
        let pending = StrataIdentity.pending().flatMap { plan.covers($0) ? $0 : nil }

        if sameCertificate && (pending == nil || !interactive) {
            try Task.checkCancellation()
            let others = includeOthers ? await prepareHomeScreenApps(plan: plan) { report($0, 0.25) } : (apps: [], problems: [])
            try Task.checkCancellation()
            let list = Array(profiles.values)
            let prepared = StrataPreparedRefresh(profiles: list.map(\.data), homeApps: others.apps, notes: others.problems,
                                                 expires: list.map(\.expiration).min() ?? Date(), made: Date(), folder: Self.installFolder)
            prepared.save()
            return try await installPrepared(prepared, tunnel: tunnel, report: report)
        }

        guard interactive else { throw StrataAddonError("Strata has to be signed with a new certificate, which needs a tap: open Sideload & Refresh and tap Refresh All.") }
        guard let identity = pending ?? StrataIdentity.current().flatMap({ plan.covers($0) ? $0 : nil }) else {
            throw StrataAddonError("The certificate Strata is signed with isn't valid any more, and this iPhone has no other one. Tap Create a certificate, then refresh again.")
        }
        guard !StrataAutoRefresh.shared.mobileOnly else { throw StrataAddonError("Strata has to be signed again completely this time, which needs Wi-Fi. Connect to Wi-Fi with \(StrataVPN.name) on, then refresh again.") }
        if includeOthers { _ = await renewHomeScreenApps(plan: plan, tunnel: tunnel) { report($0, 0.25) } }   // Strata closes at the end of this
        report("Signing a copy of Strata on this iPhone…", 0.3)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("StrataRefresh", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let byBundle = bundles.compactMapValues { profiles[$0.appID]?.data }
        let ipa = try await Task.detached(priority: .userInitiated) { () throws -> URL in
            let directory = work.appendingPathComponent("ipa", isDirectory: true)
            let app = try StrataSelfRefresh.copyInstalledApp(to: directory)
            try StrataSelfRefresh.signApp(app, p12: identity.p12, password: identity.password, profiles: byBundle, entitlements: nil, work: work)
            return try StrataSelfRefresh.zipPayload(in: directory)
        }.value
        try Task.checkCancellation()
        try await replaceStrata(with: ipa, profile: plan.mainProfile?.uuid, tunnel: tunnel) { report($0, 0.4 + $1 * 0.6) }
        return "Strata was signed again. Close it and open it once more."
    }

    /// The folder iOS keeps this copy of Strata in. Every installation gets a new one.
    static var installFolder: String { Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent }
    private static func forgetReplacement() {
        for key in ["StrataReinstallUUID", "StrataUpdatedFrom", "StrataReplacedFolder", "StrataReplaceStarted"] { LCUtils.appGroupUserDefault.removeObject(forKey: key) }
    }
    /// Installs a signed Strata over this one. iOS doesn't replace an app that is on the screen (seen on iOS 27), so
    /// once iOS has the package Strata goes to the Home Screen, and closes itself if iOS still hasn't done it.
    func replaceStrata(with ipa: URL, profile: String?, updatedFrom: String? = nil, tunnel: Tunnel, report: @escaping @MainActor (String, Double) -> Void) async throws {
        let defaults = LCUtils.appGroupUserDefault
        defaults.set(profile, forKey: "StrataReinstallUUID"); defaults.set(updatedFrom, forKey: "StrataUpdatedFrom")
        defaults.set(Self.installFolder, forKey: "StrataReplacedFolder"); defaults.set(Date(), forKey: "StrataReplaceStarted")
        var leaving: Task<Void, Never>?
        defer { leaving?.cancel() }
        do {
            try await install(ipa, replacingStrata: true, tunnel: tunnel) { step, fraction in
                guard fraction >= 0.5 else { report(step, fraction); return }
                guard leaving == nil else { return }
                leaving = Task { @MainActor in
                    do {
                        for left in stride(from: 6, to: 0, by: -1) {
                            report("Strata goes to the Home Screen in \(left) s so that iOS can replace it. Wait about 30 seconds there, then open Strata again.", 0.5)
                            try await Task.sleep(nanoseconds: 1_000_000_000)
                        }
                        defaults.synchronize()
                        UIApplication.shared.perform(NSSelectorFromString("suspend"))
                        try await Task.sleep(nanoseconds: 25_000_000_000)
                        // Cancelled as soon as iOS answers. The package is already with iOS, which finishes without Strata.
                        exit(0)
                    } catch {}
                }
            }
        } catch { Self.forgetReplacement(); throw error }
    }

    /// At launch: when the Strata that is running is the one just signed here, start using its certificate for the
    /// added apps too, and record the refresh.
    static func finishReinstall() {
        let defaults = LCUtils.appGroupUserDefault
        if let expected = defaults.string(forKey: "StrataReinstallUUID") {
            let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { StrataProfile(file: $0)?.uuid }
            let outcome = StrataPackagePolicy.replacement(oldFolder: defaults.string(forKey: "StrataReplacedFolder"), folder: installFolder, profileMatches: profile == expected,
                                                          started: defaults.object(forKey: "StrataReplaceStarted") as? Date, now: Date())
            let from = defaults.string(forKey: "StrataUpdatedFrom")
            let result: String
            switch outcome {
            case .replaced:
                defaults.set(Date(), forKey: "StrataRefreshLastSuccess")
                result = from.map { $0 == StrataVersion.display ? "Strata was installed again and refreshed." : "Strata was updated from \($0) to \(StrataVersion.display) and refreshed." } ?? "Strata was signed again and refreshed."
            case .waiting: result = "iOS hasn't replaced Strata yet. Close Strata, wait a minute, then open it again."
            case .failed: result = "iOS didn't replace Strata, so you still have \(StrataVersion.display). Nothing was lost; you can try again."
            }
            defaults.set(result, forKey: "StrataRefreshStatus"); defaults.set(result, forKey: "StrataUpdateResult")
            if outcome != .waiting { forgetReplacement() }
        }
        guard let pending = StrataIdentity.pending(), let certificate = pending.certificate,
              StrataSelfRefresh.bundle("", inApp: Bundle.main.bundleURL, isSignedWithAnyOf: [certificate]) else { return }
        do {
            try LCSharedUtils.strataStoreSigningIdentity(pending.p12, password: pending.password)
            defaults.set(NSDate.now, forKey: "LCCertificateUpdateDate")
            StrataRefreshKeychain.remove("pending-identity")
        } catch { NSLog("[Strata refresh] The new certificate couldn't be stored: %@", error.localizedDescription) }
    }

    // MARK: Certificate

    /// Makes a development certificate whose key never leaves this iPhone. Never revokes anything.
    func makeCertificate() async throws -> String {
        let (session, team) = try await activeSession()
        guard let request = LCUtils.strataCertificateRequest(), let csr = request["request"].flatMap({ String(data: $0, encoding: .utf8) }), let key = request["key"] else {
            throw StrataAddonError("A certificate request couldn't be made on this iPhone.")
        }
        do {
            _ = try await portal("ios/submitDevelopmentCSR", ["csrContent": csr, "machineId": UUID().uuidString.uppercased(), "machineName": "Strata"], session: session, team: team)
        } catch let error as StrataAddonError where error.text.contains("(7460)") {
            throw StrataAddonError("Apple allows no more certificates on this account. Swipe one you no longer use in the list, revoke it, then try again. Apps signed with it stop opening.")
        }
        // Apple's answer has no certificate in it; the list does. The right one is the one this key belongs to.
        let password = UUID().uuidString
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(nanoseconds: 1_500_000_000) }
            let list = try await portal("ios/listAllDevelopmentCerts", session: session, team: team)["certificates"] as? [[String: Any]] ?? []
            for case let der as Data in list.map({ $0["certContent"] as Any }) {
                guard let p12 = LCUtils.strataP12(withCertificate: der, privateKey: key, password: password) else { continue }
                guard StrataRefreshKeychain.write("pending-identity", ["p12": p12, "password": Data(password.utf8)]) else {
                    throw StrataAddonError("The certificate was made, but the Keychain couldn't save it. Unlock the iPhone, revoke “Strata” in the list and try again.")
                }
                return "Certificate created. Now tap Refresh Strata now: Strata is signed with it, then uses it for your added apps too."
            }
        }
        throw StrataAddonError("Apple accepted the request but didn't list the certificate. Tap Reload in a minute; if “Strata” appears, revoke it and try again.")
    }
}

// MARK: - Entry point for the Shortcut (called by name from SideStoreSupport)

@objc(StrataNativeRefreshBridge)
@MainActor final class StrataNativeRefreshBridge: NSObject {
    private static var operation: Task<Void, Never>?
    /// Signed in and paired, so a refresh can run without a screen.
    @objc static func isReady() -> Bool {
        StrataSavedSession.load() != nil && FileManager.default.fileExists(atPath: LiveBoardBuiltInJIT.pairingURL.path)
    }
    /// `completion(message, failed)`
    @objc(refreshWithCompletion:)
    static func refresh(completion: @escaping (String, Bool) -> Void) {
        guard operation == nil, !StrataAppleAccount.shared.refreshing else { completion("A Strata refresh is already running.", true); return }
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                // A Shortcut may have turned mobile data off just now, and that news takes a moment to arrive.
                await StrataAutoRefresh.shared.networkKnown()
                if StrataPreparedRefresh.current() != nil {
                    for _ in 0..<12 where StrataAutoRefresh.shared.mobileOnly { try await Task.sleep(nanoseconds: 500_000_000) }
                }
                StrataRefreshLog.add("second step: start, mobile data only \(StrataAutoRefresh.shared.mobileOnly), VPN \(StrataAutoRefresh.vpnConnected()), prepared \(StrataPreparedRefresh.current() != nil)")
                let message = try await StrataAppleAccount.shared.renew(interactive: false) { _, _ in }
                StrataRefreshLog.add("second step: DONE")
                StrataAutoRefresh.shared.refreshedElsewhere(message)
                completion(message, false)
            }
            catch { StrataRefreshLog.add("second step: FAILED " + error.localizedDescription); StrataAutoRefresh.shared.schedule(); completion(error.localizedDescription, true) }
        }
    }
    /// The Shortcut's first step: everything that needs the internet, and the rest too when that already works.
    /// `completion(outcome, message)`, outcome DONE, MOBILE (mobile data has to be off for the second step), WAIT (for Wi-Fi) or FAILED.
    @objc(prepareWithCompletion:)
    static func prepare(completion: @escaping (String, String) -> Void) {
        if prepared == nil && preparing == nil {
            guard operation == nil, !StrataAppleAccount.shared.refreshing else { completion("FAILED", "A Strata refresh is already running."); return }
            let id = UUID(); preparing = id
            let background = UIApplication.shared.beginBackgroundTask(withName: "Strata refresh", expirationHandler: nil)
            operation = Task { @MainActor in
                var last = "", result: (String, String)
                do {
                    await StrataAutoRefresh.shared.networkKnown()
                    StrataRefreshLog.add("shortcut: start, mobile data only \(StrataAutoRefresh.shared.mobileOnly), VPN \(StrataAutoRefresh.vpnConnected())")
                    let message = try await StrataAppleAccount.shared.renew(interactive: false) { step, _ in if step != last { last = step; StrataRefreshLog.add("shortcut: " + step) } }
                    StrataAutoRefresh.shared.refreshedElsewhere(message)
                    result = ("DONE", message)
                }
                catch let error as StrataMobileDataError { result = ("MOBILE", error.localizedDescription) }
                catch let error as StrataWaitsForWiFi { result = ("WAIT", error.localizedDescription) }
                catch { StrataAutoRefresh.shared.schedule(); result = ("FAILED", error.localizedDescription) }
                if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
                guard preparing == id else { return }   // given up on in the meantime
                StrataRefreshLog.add("shortcut: \(result.0)" + (result.0 == "FAILED" ? " " + result.1 : ""))
                prepared = result; preparing = nil; operation = nil
            }
        }
        // iOS stops a Shortcut step after about 30 seconds. The work goes on, and the Shortcut's next step asks again.
        Task { @MainActor in
            for _ in 0..<80 where prepared == nil && preparing != nil { try? await Task.sleep(nanoseconds: 250_000_000) }
            if let prepared { completion(prepared.0, prepared.1) }
            else { completion("MORE", "Still working…") }
        }
    }
    private static var preparing: UUID?
    private static var prepared: (String, String)?
    /// A new run of the Shortcut starts from the beginning.
    @objc static func forgetPreparation() { prepared = nil }
    @objc static func vpnConnected() -> Bool { StrataAutoRefresh.vpnConnected() }
    @objc(log:) static func log(_ event: String) { StrataRefreshLog.add(event) }
    /// Also lets go of an attempt that is stuck in a connection, which can't be interrupted.
    @objc static func cancel() { operation?.cancel(); operation = nil; preparing = nil }
}
