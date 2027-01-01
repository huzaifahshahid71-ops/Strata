import SwiftUI
import Security
import AVFoundation
import StosSign_API
import StosSign_Auth
import StosSign_Common
import StosSign_Anisette

// MARK: - What this install is signed with

/// Facts read from Strata's own provisioning profile (put there by the installer at install or refresh).
struct StrataInstallSigning {
    let teamID: String?
    let teamName: String?
    let expiration: Date?
    let certificateSerials: Set<String>
    let increasedMemory: Bool
    /// Free accounts get profiles for 7 days, and iOS allows them three apps at a time.
    var free = false

    static let current: StrataInstallSigning = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: url),
              let start = raw.range(of: Data("<?xml".utf8)), let end = raw.range(of: Data("</plist>".utf8)),
              let plist = try? PropertyListSerialization.propertyList(from: raw[start.lowerBound..<end.upperBound], format: nil) as? [String: Any] else {
            return StrataInstallSigning(teamID: nil, teamName: nil, expiration: nil, certificateSerials: [], increasedMemory: false)
        }
        let serials = (plist["DeveloperCertificates"] as? [Data] ?? []).compactMap(StrataInstallSigning.serial(ofDER:))
        let entitlements = plist["Entitlements"] as? [String: Any] ?? [:]
        return StrataInstallSigning(teamID: (plist["TeamIdentifier"] as? [String])?.first, teamName: plist["TeamName"] as? String,
                                    expiration: plist["ExpirationDate"] as? Date, certificateSerials: Set(serials),
                                    increasedMemory: entitlements["com.apple.developer.kernel.increased-memory-limit"] as? Bool ?? false,
                                    free: (plist["TimeToLive"] as? Int).map { $0 <= 7 } ?? false)
    }()

    static func normalize(_ serial: String) -> String {
        let upper = serial.uppercased().filter { $0.isHexDigit }
        let trimmed = upper.drop { $0 == "0" }
        return trimmed.isEmpty ? "0" : String(trimmed)
    }
    static func serial(ofDER der: Data) -> String? {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let data = SecCertificateCopySerialNumberData(certificate, nil) as Data? else { return nil }
        return normalize(data.map { String(format: "%02X", $0) }.joined())
    }
    /// Serial of the certificate Strata currently signs added apps with (its stored .p12).
    static func guestSigningSerial() -> String? {
        guard let data = LCUtils.certificateData(), let password = LCSharedUtils.certificatePassword() else { return nil }
        var items: CFArray?
        guard SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first, let identity = first[kSecImportItemIdentity as String] else { return nil }
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity as! SecIdentity, &certificate)
        guard let certificate, let serial = SecCertificateCopySerialNumberData(certificate, nil) as Data? else { return nil }
        return normalize(serial.map { String(format: "%02X", $0) }.joined())
    }
}

// MARK: - Anisette

/// Where the data that describes a computer to Apple comes from. This iPhone makes it itself (StrataOnDeviceAnisette);
/// the servers are the backup, tried in order. Since 20 Nov 2026 Apple rejects provisioning from the Android-based public
/// servers ("possible environment mismatch", -29003); Mac-based servers still work, so they come first.
enum StrataAnisette {
    static let fallbacks = ["https://ani.iloader.app", "https://mac-ani.jkcoxson.com", "https://ani.sidestore.zip", "https://ani.846969.xyz"]
    static let defaultServer = fallbacks[0]
    private static let service = "com.strata.anisette"

    private static func account(_ server: URL) -> String { (server.host ?? "") + (server.port.map { ":\($0)" } ?? "") }
    /// The identity a server provisioned for this iPhone, kept so Apple keeps seeing the same "computer".
    /// One with the serial number all of Strata shared (before version 3) only serves the saved sign-in it belongs to.
    static func saved(for server: URL, newSignIn: Bool) -> (identifier: String, adiPb: String, serial: String)? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account(server),
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let identifier = dict["identifier"], let adiPb = dict["adiPb"], !newSignIn || dict["version"] == "3" else { return nil }
        return (identifier, adiPb, dict["serial"] ?? StrataOnDeviceAnisette.sharedSerial)
    }
    static func save(identifier: String?, adiPb: String?, serial: String, for server: URL) {
        guard let identifier, let adiPb, let data = try? JSONSerialization.data(withJSONObject: ["identifier": identifier, "adiPb": adiPb, "serial": serial, "version": "3"]) else { return }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account(server)]
        SecItemDelete(base as CFDictionary)
        var add = base; add[kSecValueData as String] = data; add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
    static func forget(_ server: URL) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account(server)] as CFDictionary)
    }

    static var onDevice: Bool { source != .server }
    /// The order for a new sign-in.
    static func newRoutes() -> [String] {
        if source == .iPhone { return [StrataOnDeviceAnisette.route] }
        return (onDevice ? [StrataOnDeviceAnisette.route] : []) + [server] + (triesOthers ? fallbacks : [])
    }
    /// The order for a saved sign-in: Apple knows it by the machine it was made with, so that one always comes first.
    static func routes(savedRoute: String) -> [String] { savedRoute == StrataOnDeviceAnisette.route ? [savedRoute] : [savedRoute] + (triesOthers ? fallbacks : []) }
    static func name(_ route: String) -> String { route == StrataOnDeviceAnisette.route ? "this iPhone" : URL(string: route).flatMap { url in url.host.map { $0 + (url.port.map { ":\($0)" } ?? "") } } ?? route }

    /// Whether Apple turned the machine away, not the account. Another route may work then.
    static func refusedMachine(_ error: Error) -> Bool {
        let text = "\(error)"
        if ["-20970", "-80044", "-80045", "-80046", "-22410", "-22411", "-29003", "-29004", "-45061", "invalidAnisetteData", "503"].contains(where: text.contains) { return true }
        // Its error page instead of a reply.
        return (error as? CocoaError)?.code == .propertyListReadCorrupt || (error as? URLError)?.code == .badServerResponse
    }

    /// Apple refuses computers whose system is written "macOS", as some servers still do.
    static func renamed(_ data: AnisetteData) -> AnisetteData {
        AnisetteData(machineID: data.machineID, oneTimePassword: data.oneTimePassword, localUserID: data.localUserID, routingInfo: data.routingInfo,
                     deviceUniqueIdentifier: data.deviceUniqueIdentifier, deviceSerialNumber: data.deviceSerialNumber,
                     deviceDescription: data.deviceDescription.replacingOccurrences(of: "<macOS;", with: "<Mac OS X;"), date: data.date, locale: data.locale, timeZone: data.timeZone)
    }

    /// Gets the data from the first route that works. Returns it with that route.
    static func fetch(routes: [String], newSignIn: Bool = false, keepIdentity: Bool = false, report: @escaping (String) -> Void) async throws -> (AnisetteData, String) {
        var tried: [String] = []
        var lastError: Error?
        for candidate in routes where !tried.contains(candidate) {
            tried.append(candidate)
            if candidate == StrataOnDeviceAnisette.route {
                do { return (try await StrataOnDeviceAnisette.fetch(newSignIn: newSignIn, report: report), candidate) } catch {
                    if error is CancellationError { throw error }
                    NSLog("[Strata sign-in] On-device data failed: %@", error.localizedDescription)
                    lastError = error; continue
                }
            }
            guard let url = address(candidate) else { continue }
            report("Getting sign-in data from \(url.host ?? candidate)…")
            let saved = saved(for: url, newSignIn: newSignIn)
            let serial = saved?.serial ?? StrataOnDeviceAnisette.newSerial()
            do {
                let response = try await AnisetteManager(serialNumber: serial).getAnisetteData(anisetteURL: url, identifier: saved?.identifier, adiPb: saved?.adiPb)
                if saved == nil { save(identifier: response.localIdentifier, adiPb: response.adiPb, serial: serial, for: url) }
                return (renamed(response.anisette), candidate)
            } catch {
                lastError = error
                if saved != nil, !keepIdentity { forget(url) }   // a stale saved identity is the usual cause; the next attempt provisions fresh
            }
        }
        throw StrataAddonError("The data Apple's sign-in needs couldn't be made (tried \(tried.map(name).joined(separator: ", "))). Last error: \(lastError?.localizedDescription ?? "unknown").")
    }

    /// Newer one-time data from the same computer, for a sign-in that is waiting for its code. None if that fails.
    static func renewed(route: String, serial: String) async -> AnisetteData? {
        guard let data = try? await fetch(routes: [route], keepIdentity: true, report: { _ in }).0, data.deviceSerialNumber == serial else { return nil }
        return data
    }

    /// Only the error's number or name, for the log: never anything about the account.
    static func code(_ error: Error) -> String {
        if case let AppleAPIError.customError(code, _) = error { return "\(code)" }
        if error is AppleAPIError { return "\(error)" }
        let other = error as NSError; return "\(other.domain) \(other.code)"
    }

    /// Plain-language version of Apple's sign-in errors.
    /// With Apple's number, so a screenshot is enough to find out what happened.
    static func explain(_ error: Error) -> String {
        let text = reason(error), code = code(error)
        return !(error is AppleAPIError) || text.contains(code) ? text : "\(text) [\(code)]"
    }
    private static func reason(_ error: Error) -> String {
        let text = "\(error)"
        if text.contains("incorrectCredentials") || text.contains("-20101") || text.contains("-22406") { return "Apple says the Apple ID or password is wrong." }
        if text.contains("-20209") || text.contains("accountLocked") { return "Apple has locked this Apple ID for security reasons. Unlock it at iforgot.apple.com, then wait before signing in again." }
        if text.contains("503") || (error as? CocoaError)?.code == .propertyListReadCorrupt { return "Apple is temporarily refusing sign-ins from this device after several attempts. Wait 30–60 minutes and try once." }
        if text.contains("-20970") || text.contains("-29004") {
            return "Apple didn't accept this sign-in. Check that the Apple ID is written correctly. If it is, this isn't about your password: wait an hour, then try once more. If it still fails, Apple may have changed something again, so look for a newer Strata."
        }
        if text.contains("-36607") || text.contains("(-1)") || text.contains("code: -1,") {
            return "Apple can't sign this Apple ID in. Check that it is written correctly, and that it signs in at account.apple.com: it may be locked there. Then try once more."
        }
        if text.contains("-29003") || text.contains("environment mismatch") || text.contains("invalidEndProvisioningData") {
            return "Apple rejected the sign-in data. Try again in a while, or choose another source under Sign-in data."
        }
        if text.contains("requiresTwoFactorAuthentication") { return "Signing in was cancelled before a code was entered." }
        if text.contains("invalidAnisetteData") {
            return "Apple says the sign-in data is out of date. Turn on Set Automatically in iOS Settings → General → Date & Time, then try again."
        }
        if text.contains("incorrectVerificationCode") { return "The verification code was wrong or expired. Sign in again." }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

// MARK: - Account model

/// Strata's own Apple account connection (no SideStore screens). The password is used for this sign-in only
/// and never stored. With "Stay signed in", Apple's session token is kept in this iPhone's Keychain for refreshes.
@MainActor final class StrataAppleAccount: ObservableObject {
    static let shared = StrataAppleAccount()
    struct CertificateRow: Identifiable { let id: String; let name: String; let machine: String; let serial: String; let rawSerial: String; let expires: Date? }

    @Published var appleID = ""
    @Published var password = ""
    @Published var code = ""
    @Published var needsCode = false
    @Published private(set) var codeNumbers: [Authentication.TrustedNumber] = []
    @Published private(set) var busy = false
    @Published var status = ""
    @Published private(set) var signedIn = false
    @Published private(set) var teamName = ""
    @Published private(set) var certificates: [CertificateRow] = []
    @Published private(set) var appIDs: [AppID] = []
    @Published private(set) var deviceCount = 0
    @Published private(set) var guestSerial = StrataInstallSigning.guestSigningSerial()

    private var session: AppleAPISession?
    private var team: Team?
    private var anisetteDate = Date.distantPast
    private var verification: ((String?) -> Void)?
    /// The route the data in use came from, and whether it is the one the sign-in was made with.
    @Published private(set) var route = StrataSavedSession.load()?.server ?? ""
    private var onOwnRoute = true
    static var staySignedIn: Bool { LCUtils.appGroupUserDefault.object(forKey: "StrataStaySignedIn") as? Bool ?? true }

    func signIn() {
        guard !busy else { return }
        guard !appleID.isEmpty, !password.isEmpty else { status = "Enter your Apple ID and password."; return }
        busy = true; status = "Signing in…"
        let email = appleID, secret = password
        Task {
            defer { password = ""; code = ""; busy = false }
            do {
                let (account, authenticated, used) = try await authenticate(email: email, password: secret, routes: StrataAnisette.newRoutes())
                let teams = try await AppleAPI.shared.fetchTeamsForAccount(account: account, session: authenticated)
                let wanted = StrataInstallSigning.current.teamID
                guard let chosen = teams.first(where: { $0.identifier == wanted }) ?? teams.first else {
                    throw StrataAddonError("This Apple ID has no development team.")
                }
                session = authenticated; team = chosen; teamName = chosen.name; signedIn = true; anisetteDate = Date()
                if Self.staySignedIn { StrataSavedSession(dsid: authenticated.dsid, token: authenticated.authToken, server: used, teamID: chosen.identifier, name: chosen.name).save() }
                route = used; onOwnRoute = true
                if let wanted, chosen.identifier != wanted {
                    status = "Signed in. Note: Strata is installed with a different team (\(wanted)); use the Apple ID that installed Strata."
                } else { status = "Signed in." }
                StrataAutoRefresh.shared.schedule()   // possible from now on
                await reload()
            } catch { status = StrataAnisette.explain(error) }
        }
    }
    /// Asks Apple once. Only when Apple turns this iPhone's own sign-in data away, before asking for a code, does it
    /// try once more with a server's: repeated sign-ins can get an account locked.
    private func authenticate(email: String, password: String, routes: [String], retried: Bool = false) async throws -> (Account, AppleAPISession, String) {
        let (anisette, used) = try await StrataAnisette.fetch(routes: routes, newSignIn: true) { [weak self] message in Task { @MainActor in self?.status = message } }
        status = "Signing in to Apple…"
        var askedForCode = false
        Authentication.codeTrace = { event in Task { @MainActor in StrataRefreshLog.add("sign-in code: " + event) } }
        do {
            let (account, session) = try await AppleAPI.shared.authenticate(appleID: email, password: password, anisetteData: anisette, renewData: { await StrataAnisette.renewed(route: used, serial: anisette.deviceSerialNumber) }) { [weak self] callback in
                await MainActor.run {
                    guard let self else { callback(nil); return }
                    askedForCode = true
                    self.verification = callback; self.code = ""; self.needsCode = true
                    self.status = Authentication.lastCodeDelivery; self.codeNumbers = Authentication.trustedNumbers
                }
            }
            return (account, session, used)
        } catch {
            StrataRefreshLog.add("sign-in: with data from \(StrataAnisette.name(used)): \(StrataAnisette.code(error))")
            let others = routes.filter { $0 != StrataOnDeviceAnisette.route }
            guard used == StrataOnDeviceAnisette.route, !askedForCode, StrataAnisette.refusedMachine(error) else { throw error }
            NSLog("[Strata sign-in] Apple refused the on-device data: %@", "\(error)")
            // These mean the identity itself is no good; anything else may be a temporary refusal, so it is kept.
            let unusable = ["-20970", "-22410", "-29004", "-45061"].contains(where: "\(error)".contains)
            if unusable { StrataOnDeviceAnisette.forget() }
            // Apple refuses some computers before it looks at the account. Another one, with another serial number, usually works.
            if !retried, unusable {
                status = "Trying once more as another computer…"
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return try await authenticate(email: email, password: password, routes: routes, retried: true)
            }
            guard !others.isEmpty else { throw error }
            status = "Trying a sign-in server instead…"
            try await Task.sleep(nanoseconds: 2_000_000_000)
            return try await authenticate(email: email, password: password, routes: others)
        }
    }
    func submitCode() {
        // Pasted codes can have a space in the middle, and some keyboards type other digits.
        let value = code.compactMap(\.wholeNumberValue).map(String.init).joined()
        guard let callback = verification else { return }
        guard value.count == 6 else {   // the question has just closed, so ask again instead of waiting forever
            status = "The code has 6 digits. Enter it again."
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if self.verification != nil { self.needsCode = true } }
            return
        }
        verification = nil; needsCode = false; callback(value)
    }
    func resendCode() {
        Task { status = await Authentication.resendTrustedDeviceCode(); needsCode = true }
    }
    func textCode(to number: Int? = nil) {
        Task { status = await Authentication.sendCodeBySMS(to: number); codeNumbers = Authentication.trustedNumbers; needsCode = true }
    }
    func cancelCode() {
        let callback = verification; verification = nil; needsCode = false; callback?(nil)
    }
    /// The signed-in session with fresh one-time data, restoring the saved sign-in when Strata was just opened.
    func activeSession() async throws -> (AppleAPISession, Team) {
        let saved = StrataSavedSession.load()
        // Without "Stay signed in" nothing is saved, and the route of this session is the one in memory.
        let own = saved?.server ?? (route.isEmpty ? StrataAnisette.defaultServer : route)
        let routes = StrataAnisette.routes(savedRoute: own)
        if let session, let team {
            if Date().timeIntervalSince(anisetteDate) > 20 {   // the one-time password only works briefly
                let (data, used) = try await StrataAnisette.fetch(routes: routes) { _ in }
                session.anisetteData = data; onOwnRoute = used == own
                anisetteDate = Date()
            }
            return (session, team)
        }
        guard let saved else { throw StrataAddonError("Sign in first: Settings → Apple Account & Signing.") }
        let (data, used) = try await StrataAnisette.fetch(routes: routes) { _ in }
        onOwnRoute = used == own
        let restored = AppleAPISession(dsid: saved.dsid, authToken: saved.token, anisetteData: data)
        anisetteDate = Date()
        let teams = try await portal("listTeams", session: restored, team: nil)["teams"] as? [[String: Any]] ?? []
        let account = try await AppleAPI.shared.fetchAccount(session: restored)
        let parsed = teams.compactMap { Team(account: account, responseDictionary: $0) }
        guard let chosen = parsed.first(where: { $0.identifier == saved.teamID }) else { throw StrataAddonError("The saved Apple ID no longer has the team Strata uses. Sign in again.") }
        session = restored; team = chosen; teamName = chosen.name; signedIn = true; route = own
        if saved.name != chosen.name { StrataSavedSession(dsid: saved.dsid, token: saved.token, server: saved.server, teamID: saved.teamID, name: chosen.name).save() }
        return (restored, chosen)
    }
    /// Shows the saved sign-in's account when the screen opens.
    func restoreSignIn() {
        guard !signedIn, !busy, StrataSavedSession.load() != nil else { return }
        busy = true; status = "Restoring your sign-in…"
        Task {
            defer { busy = false }
            do { _ = try await activeSession(); status = ""; await reload() } catch { status = error.localizedDescription }
        }
    }
    /// Apple no longer accepts the session. Returns what to tell the user.
    func signedOutByApple() -> String {
        // With a backup server's machine Apple may refuse a sign-in that is still good, so that one is kept.
        guard onOwnRoute else { session = nil; signedIn = false; return "\(StrataAnisette.name(route)) didn't answer, and Apple didn't accept another server for your sign-in. Try again later, or sign in again." }
        StrataSavedSession.forget(); session = nil; team = nil; signedIn = false
        return "Your Apple sign-in has expired. Sign in again in Apple Account & Signing."
    }
    /// For work outside this file that must not overlap a refresh. Keeps going when you leave Strata.
    func exclusively(_ work: () async throws -> String) async throws -> String {
        guard !refreshing, !busy else { throw StrataAddonError("Strata is still busy with something else. Try again when it's done.") }
        refreshing = true; refreshProgress = 0
        let keepAlive = AVAudioPlayerKeepAlive(); keepAlive.start()
        defer { refreshing = false; keepAlive.stop() }
        do { let message = try await work(); status = message; return message } catch { status = error.localizedDescription; throw error }
    }
    func progress(_ step: String, _ fraction: Double) { status = step; refreshProgress = fraction }
    func createCertificate() {
        guard !busy, !refreshing else { return }
        busy = true; status = "Creating a certificate…"
        Task {
            defer { busy = false }
            do { let message = try await makeCertificate(); await reload(); status = message } catch { status = error.localizedDescription }
        }
    }
    func signOut() { StrataSavedSession.forget(); StrataPreparedRefresh.forget(); session = nil; team = nil; signedIn = false; certificates = []; appIDs = []; deviceCount = 0; route = ""; status = "Signed out." }

    func reload() async {
        guard let session, let team else { return }
        do {
            // Apple's developer services (the same endpoints every sideloading signer uses).
            let response = try await AppleAPI.shared.sendRequestWithURL(requestURL: AppleAPI.shared.qhURL.appendingPathComponent("ios/listAllDevelopmentCerts.action"),
                                                                       additionalParameters: nil, session: session, team: team)
            let list = response["certificates"] as? [[String: Any]] ?? []
            certificates = list.compactMap { item in
                guard let raw = (item["serialNumber"] as? String) ?? (item["serialNum"] as? String) else { return nil }
                return CertificateRow(id: (item["certificateId"] as? String) ?? raw, name: item["name"] as? String ?? "Development certificate",
                                      machine: item["machineName"] as? String ?? "", serial: StrataInstallSigning.normalize(raw), rawSerial: raw,
                                      expires: item["expirationDate"] as? Date)
            }
            guestSerial = StrataInstallSigning.guestSigningSerial()
            // No certificate for added apps, or one Apple no longer lists (revoked): use the one Strata came with.
            if !list.isEmpty, !certificates.contains(where: { $0.serial == guestSerial }), adoptInstallerCertificate(list) { status = Self.adopted }
            appIDs = try await AppleAPI.shared.fetchAppIDsForTeam(team: team, session: session)
            deviceCount = (try? await AppleAPI.shared.fetchDevicesForTeam(team: team, session: session, types: .iPhone).count) ?? 0
        } catch { status = error.localizedDescription }
    }

    func revoke(_ row: CertificateRow) {
        guard let session, let team, !busy else { return }
        guard !StrataInstallSigning.current.certificateSerials.contains(row.serial) else {
            status = "That certificate signs Strata itself. Revoking it would stop Strata from opening, so Strata won't do it."; return
        }
        busy = true; status = "Revoking…"
        Task {
            defer { busy = false }
            do {
                let response = try await AppleAPI.shared.sendRequestWithURL(requestURL: AppleAPI.shared.qhURL.appendingPathComponent("ios/revokeDevelopmentCert.action"),
                                                                           additionalParameters: ["serialNumber": row.rawSerial], session: session, team: team)
                if let code = response["resultCode"] as? Int, code != 0 {
                    throw StrataAddonError((response["userString"] as? String) ?? (response["resultString"] as? String) ?? "Apple refused (\(code)).")
                }
                status = "Revoked \(row.name) (\(row.machine)). Apps signed only with it stop opening."
                await reload()
            } catch { status = error.localizedDescription }
        }
    }

    // MARK: Refresh Strata itself

    @Published private(set) var refreshing = false
    @Published private(set) var refreshProgress = 0.0

    /// The refresh with its progress shown here; used by Sideload & Refresh, the reminder and automatic refresh.
    func runRefresh(_ scope: StrataRefreshScope = .all, interactive: Bool = true) async throws -> String {
        guard !refreshing else { throw StrataAddonError("A Strata refresh is already running.") }
        refreshing = true; refreshProgress = 0
        // Keeps a refresh you started going when you leave Strata.
        let keepAlive = interactive ? AVAudioPlayerKeepAlive() : nil; keepAlive?.start()
        defer { refreshing = false; keepAlive?.stop() }
        do {
            let report: @MainActor (String, Double) -> Void = { [weak self] step, fraction in self?.status = step; self?.refreshProgress = fraction }
            let message: String
            if case .app(let id) = scope { message = try await renewHomeScreenApp(id, report: report) }
            else { message = try await renew(interactive: interactive, others: scope == .all, report: report) }
            status = message
            return message
        } catch let error as StrataMobileDataError { status = error.localizedDescription; throw error }
        catch { status = "Refresh didn't finish: " + error.localizedDescription; throw error }
    }

    /// Certificate files an installer (iloader, AltServer) left inside Strata: in the app itself, or in the
    /// InstallerCompatibility framework (see the packager), where iloader puts it.
    nonisolated static func installerCertificates(in app: URL) -> [Data] {
        let frameworks = (try? FileManager.default.contentsOfDirectory(at: app.appendingPathComponent("Frameworks"), includingPropertiesForKeys: nil)) ?? []
        return ([app] + frameworks.filter { $0.pathExtension == "framework" }).compactMap { try? Data(contentsOf: $0.appendingPathComponent("ALTCertificate.p12")) }
    }
    /// Installers protect that file with the certificate's machine ID, which Apple's certificate list contains.
    private func adoptInstallerCertificate(_ list: [[String: Any]]) -> Bool {
        let machineIDs = list.compactMap { $0["machineId"] as? String }.filter { !$0.isEmpty }
        for p12 in Self.installerCertificates(in: Bundle.main.bundleURL) {
            for machineID in machineIDs {
                guard let readable = LCUtils.strataAppleReadableP12(p12, password: machineID),
                      let der = StrataIdentity(p12: readable, password: machineID).certificate,
                      list.contains(where: { $0["certContent"] as? Data == der }) else { continue }   // Apple still lists it
                do { try store(readable, password: machineID); return true } catch { status = error.localizedDescription; return false }
            }
        }
        return false
    }
    private func store(_ p12: Data, password: String) throws {
        try LCSharedUtils.strataStoreSigningIdentity(p12, password: password)
        for defaults in [LCUtils.appGroupUserDefault, UserDefaults.standard] {
            defaults.removeObject(forKey: "LCCertificateData"); defaults.removeObject(forKey: "LCCertificatePassword")
        }
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        guestSerial = StrataInstallSigning.guestSigningSerial()
    }
    /// Uses the certificate Strata was installed with. Needs the Apple sign-in.
    func useInstalledCertificate() {
        guard !busy, !refreshing else { return }
        guard signedIn || StrataSavedSession.load() != nil else {
            status = useSideStoreCertificate() ? Self.adopted : "Sign in with your Apple ID first. Strata then picks up its certificate by itself."; return
        }
        busy = true; status = "Looking for Strata's certificate…"
        Task {
            defer { busy = false }
            do {
                let (session, team) = try await activeSession()
                let list = try await portal("ios/listAllDevelopmentCerts", session: session, team: team)["certificates"] as? [[String: Any]] ?? []
                if adoptInstallerCertificate(list) || useSideStoreCertificate() { await reload(); status = Self.adopted }
                else { status = "The app that installed Strata didn't leave a certificate that is still valid. Tap Create a certificate, then Refresh Strata now." }
            } catch { status = error.localizedDescription }
        }
    }
    private static let adopted = "Strata now signs added apps with the certificate it is installed with."
    /// The one the SideStore in earlier versions saved.
    private func useSideStoreCertificate() -> Bool {
        let query: (String) -> Data? = { account in
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne, kSecAttrService as String: "com.kdt.livecontainer",
                                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
            var item: CFTypeRef?
            return SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess ? item as? Data : nil
        }
        guard let saved = query("signingCertificate") else { return false }
        let password = query("signingCertificatePassword").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let certificate = LCUtils.strataAppleReadableP12(saved, password: password) ?? saved
        // An old one Strata isn't signed with any more would only make added apps fail to open.
        guard let der = StrataIdentity(p12: certificate, password: password).certificate, let serial = StrataInstallSigning.serial(ofDER: der),
              StrataInstallSigning.current.certificateSerials.contains(serial) else { return false }
        return (try? store(certificate, password: password)) != nil
    }
}

// MARK: - Signing in (the account screen and the welcome screens use the same one)

struct StrataSignInSection: View {
    @ObservedObject private var account = StrataAppleAccount.shared
    @AppStorage("StrataStaySignedIn", store: LCUtils.appGroupUserDefault) private var staySignedIn = true
    var body: some View {
        Section {
            TextField("Apple ID", text: $account.appleID).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress).textContentType(.username)
                .accessibilityIdentifier("account.appleID")
            SecureField("Password", text: $account.password).textContentType(.password).submitLabel(.go).onSubmit { account.signIn() }
                .accessibilityIdentifier("account.password")
            Toggle("Stay signed in for refreshes", isOn: $staySignedIn).onChange(of: staySignedIn) { on in if !on { StrataSavedSession.forget() } }
            Button { account.signIn() } label: { HStack { Text("Sign In"); if account.busy { Spacer(); ProgressView() } } }
                .disabled(account.busy || account.appleID.isEmpty || account.password.isEmpty).accessibilityIdentifier("account.signIn")
            NavigationLink { StrataAnisetteSettingsView() } label: { Label("Sign-in data (anisette)", systemImage: "desktopcomputer") }.accessibilityIdentifier("account.anisette")
        } header: { Text("Apple Account") } footer: {
            Text("Use the Apple ID Strata was installed with. Your password goes only to Apple and isn't stored. Staying signed in keeps Apple's session token in this iPhone's Keychain, which automatic refresh needs.")
        }
    }
}
extension View {
    /// Apple's two-factor question, for any screen that shows StrataSignInSection.
    func strataVerificationCode() -> some View { modifier(StrataVerificationCode()) }
}
private struct StrataVerificationCode: ViewModifier {
    @ObservedObject private var account = StrataAppleAccount.shared
    func body(content: Content) -> some View {
        content.alert("Apple verification code", isPresented: $account.needsCode) {
            TextField("6-digit code", text: $account.code).keyboardType(.numberPad).textContentType(.oneTimeCode)
            Button("Continue") { account.submitCode() }
            if account.codeNumbers.count > 1 {
                ForEach(account.codeNumbers) { number in Button("Text the Number Ending in \(number.lastDigits)") { account.textCode(to: number.id) } }
            } else { Button("Text Me a Code") { account.textCode() } }
            Button("Ask My Devices Again") { account.resendCode() }
            Button("Cancel", role: .cancel) { account.cancelCode() }
        } message: { Text(account.status.isEmpty ? "Enter the code Apple shows on your devices." : account.status) }
    }
}

// MARK: - Account screen

struct StrataAppleAccountView: View {
    @ObservedObject private var account = StrataAppleAccount.shared
    @State private var confirmRevoke: StrataAppleAccount.CertificateRow?
    private var expiration: Date? { StrataRefreshExpiry.installedExpiry() }
    private let install = StrataInstallSigning.current

    var body: some View {
        Form {
            Section { HStack { Spacer(); StrataAccountPictureButton(size: 96); Spacer() } }.listRowBackground(Color.clear)
            Section("This install") {
                row("Team", install.teamName.map { "\($0) (\(install.teamID ?? ""))" } ?? "Unknown")
                row("Signature valid until", expiration.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Unknown")
                if let expiration {
                    let days = Calendar.current.dateComponents([.day], from: Date(), to: expiration).day ?? 0
                    Label(days >= 0 ? "\(days) day\(days == 1 ? "" : "s") left" : "Expired", systemImage: days < 2 ? "exclamationmark.triangle.fill" : "checkmark.seal")
                        .foregroundStyle(days < 2 ? .orange : .green)
                }
                row("Extra memory", install.increasedMemory ? "Included" : "Not in this signature")
                Label(account.guestSerial == nil ? "No certificate for signing added apps. Sign in below and Strata picks it up." : "Signing added apps: ready", systemImage: account.guestSerial == nil ? "circle.dashed" : "checkmark.circle.fill")
                    .foregroundStyle(account.guestSerial == nil ? Color.secondary : Color.green)
                Button { account.useInstalledCertificate() } label: { Label("Use the certificate Strata is installed with", systemImage: "key.fill") }
                    .accessibilityIdentifier("account.useInstalled")
            }
            if !account.signedIn {
                StrataSignInSection()
            } else {
                Section {
                    row("Team", account.teamName)
                    row("App IDs", "\(account.appIDs.count) registered")
                    row("Devices", "\(account.deviceCount)")
                    NavigationLink { StrataAnisetteSettingsView() } label: { row("Sign-in data from", account.route.isEmpty ? "" : StrataAnisette.name(account.route)) }
                        .accessibilityIdentifier("account.anisette")
                    Button("Reload") { Task { await account.reload() } }
                    Button("Sign Out", role: .destructive) { account.signOut() }
                } header: { Text("Apple Account") } footer: {
                    if account.route != StrataOnDeviceAnisette.route, StrataAnisette.onDevice { Text("This sign-in still depends on a server. Sign out and in again to use data made on this iPhone.") }
                }
                Section {
                    ForEach(account.certificates) { cert in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(cert.machine.isEmpty ? cert.name : cert.machine).font(.headline)
                                if install.certificateSerials.contains(cert.serial) { badge("Strata", .blue) }
                                if cert.serial == account.guestSerial { badge("Signs added apps", .green) }
                            }
                            Text(cert.name).font(.caption).foregroundStyle(.secondary)
                            if let expires = cert.expires { Text("Expires " + expires.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary) }
                        }
                        .swipeActions {
                            if !install.certificateSerials.contains(cert.serial) {
                                Button("Revoke", role: .destructive) { confirmRevoke = cert }
                            }
                        }
                    }
                    Button { account.createCertificate() } label: { Label("Create a certificate", systemImage: "plus.circle") }
                        .disabled(account.busy || account.refreshing)
                        .accessibilityIdentifier("account.createCertificate")
                } header: { Text("Development certificates") } footer: {
                    Text("Swipe to revoke a certificate you no longer use (free accounts have a small limit). The one marked Strata signs Strata itself and can't be revoked here. You only need to create one if a refresh asks for it, or to sign added apps when no certificate is ready.")
                }
                Section("App IDs") {
                    ForEach(account.appIDs, id: \.identifier) { id in
                        VStack(alignment: .leading) {
                            Text(id.name)
                            Text(id.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                            if let date = id.expirationDate { Text("Expires " + date.formatted(date: .abbreviated, time: .omitted)).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            if account.busy { Section { ProgressView() } }
            if !account.status.isEmpty { Section { Text(account.status).font(.footnote).textSelection(.enabled) } }
            Section {
                NavigationLink { StrataPairingView() } label: { Label("Pairing file", systemImage: "link.badge.plus") }
            } footer: { Text("Strata makes its own pairing file on this iPhone (iOS 27 and later) for built-in JIT.") }
        }
        .navigationTitle("Apple Account & Signing").navigationBarTitleDisplayMode(.inline)
        .onAppear { account.restoreSignIn() }
        .strataVerificationCode()
        .confirmationDialog("Revoke this certificate?", isPresented: Binding(get: { confirmRevoke != nil }, set: { if !$0 { confirmRevoke = nil } }), titleVisibility: .visible) {
            Button("Revoke", role: .destructive) { if let cert = confirmRevoke { account.revoke(cert) }; confirmRevoke = nil }
            Button("Cancel", role: .cancel) { confirmRevoke = nil }
        } message: { Text("Apps signed only with \(confirmRevoke?.machine ?? "it") stop opening until they're signed again. This can't be undone.") }
    }
    private func row(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
    }
    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2).background(color.opacity(0.18), in: Capsule()).foregroundStyle(color)
    }
}

// MARK: - On-device pairing

@MainActor final class StrataPairingSession: NSObject, ObservableObject, NetServiceDelegate {
    @Published var phase = "idle"
    @Published var pin: String?
    @Published var running = false
    @Published var hasPairing = FileManager.default.fileExists(atPath: LiveBoardBuiltInJIT.pairingURL.path)
    private let host = StrataPairingHost()
    private var service: NetService?
    private var keepAlive: AVAudioPlayerKeepAlive?

    func start() {
        guard !running else { return }
        guard #available(iOS 27.0, *) else { phase = "On-device pairing needs iOS 27 or later. Import a pairing file made on a computer instead."; return }
        running = true; pin = nil; phase = "Starting…"
        keepAlive = AVAudioPlayerKeepAlive(); keepAlive?.start()
        host.start(withName: "Strata", ready: { [weak self] id, port, txt in
            guard let self else { return }
            let service = NetService(domain: "local.", type: "_remotepairing-pairable-host._tcp.", name: id, port: Int32(port))
            service.delegate = self
            service.setTXTRecord(NetService.data(fromTXTRecord: txt))
            service.publish()
            self.service = service
            self.phase = "In the Settings app, open Privacy & Security › Developer Mode and choose \"Pair with Strata\". Then come back here for the code."
        }, pin: { [weak self] pin in
            self?.pin = pin
            self?.phase = "Go back to the Settings app and type it there."
        }, completion: { [weak self] data, device, error in
            guard let self else { return }
            self.stopAdvertising()
            if let data {
                do {
                    try StrataPairingRecord.validate(data)
                    try FileManager.default.createDirectory(at: LiveBoardBuiltInJIT.pairingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: LiveBoardBuiltInJIT.pairingURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    self.hasPairing = true
                    self.phase = "Paired\(device.map { " with \($0)" } ?? ""). Built-in JIT can use it now."
                } catch { self.phase = error.localizedDescription }
            } else { self.phase = error?.localizedDescription ?? "Pairing failed." }
        })
    }
    func cancel() { host.cancel(); stopAdvertising(); phase = hasPairing ? "idle" : "Cancelled." }
    private func stopAdvertising() { service?.stop(); service = nil; keepAlive?.stop(); keepAlive = nil; running = false; pin = nil }
    nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        Task { @MainActor in self.phase = "Strata couldn't advertise itself on the local network (\(errorDict)). Allow Local Network for Strata in Settings." }
    }
}

/// Silent audio so Strata keeps listening while the user is in Settings typing the PIN.
final class AVAudioPlayerKeepAlive {
    private var engine: AVAudioEngine?
    func start() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        let format = engine.mainMixerNode.outputFormat(forBus: 0)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0
        if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate)) {
            buffer.frameLength = buffer.frameCapacity
            try? engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
        }
        self.engine = engine
    }
    func stop() { engine?.stop(); engine = nil }
}

struct StrataPairingView: View {
    @StateObject private var pairing = StrataPairingSession()
    @State private var importing = false
    var body: some View {
        Form {
            Section {
                if pairing.running {
                    HStack(spacing: 10) { ProgressView(); Text(pairing.pin == nil ? "Waiting for you in the Settings app" : "Type this code in the Settings app") }
                    if pairing.hasPairing { Text("Your current pairing file stays until the new one is made. If JIT and refresh work, you don't need a new one: tap Cancel.").font(.footnote).foregroundStyle(.secondary) }
                    if let pin = pairing.pin { Text(pin).font(.system(size: 40, weight: .bold, design: .monospaced)).frame(maxWidth: .infinity) }
                    Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                    Button("Cancel", role: .destructive) { pairing.cancel() }
                } else {
                    Label(pairing.hasPairing ? "This iPhone is paired. Nothing left to do." : "Not paired yet", systemImage: pairing.hasPairing ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(pairing.hasPairing ? Color.green : Color.secondary)
                    Button { pairing.start() } label: { Label(pairing.hasPairing ? "Make a new pairing file" : "Pair this iPhone with Strata", systemImage: "link.badge.plus") }
                        .accessibilityIdentifier("pairing.start")
                    Button { importing = true } label: { Label("Import Pairing File", systemImage: "square.and.arrow.down") }
                        .accessibilityIdentifier("pairing.import")
                }
                if pairing.phase != "idle" { Text(pairing.phase).font(.footnote) }
            } footer: {
                Text("Strata shows up as a computer in Settings › Privacy & Security › Developer Mode (Developer Mode must be on). Pick \"Pair with Strata\" and type the code. Strata saves the pairing file for built-in JIT. Allow Local Network if iOS asks. Uses idevice's pairing support, like AirCard and StikPair.\n\nPairing on the device needs iOS 27. On older versions, or if you already have one, import a remote pairing file made for this device on a computer.")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .propertyList]) { result in
            do {
                try LiveBoardBuiltInJIT.importPairing(try result.get())
                pairing.hasPairing = true; pairing.phase = "Pairing file imported. Refresh and built-in JIT can use it now."
            } catch { if (error as? CocoaError)?.code != .userCancelled { pairing.phase = error.localizedDescription } }
        }
        .navigationTitle("Pairing File").navigationBarTitleDisplayMode(.inline)
        .onDisappear { if pairing.running { pairing.cancel() } }
    }
}
