import Foundation
import Security
import AppleDevice
import StosSign_Common

/// Apple's sign-in wants data that describes a registered computer. This registers one Mac identity for this iPhone
/// with Apple, once, keeps it in the Keychain, and makes the one-time data here instead of asking an anisette server.
enum StrataOnDeviceAnisette {
    /// Stands for "made on this iPhone" where a server address would be.
    static let route = "on-device"
    // Apple refuses identities whose system is written "macOS" (since 20 Nov 2026); "Mac OS X" with a current version works.
    // Since December 2026 it also refuses ones that weren't registered as Xcode's (-20970, -29004): those are version 1.
    // It also never answers a registration from a Mac that calls itself current (tested 29 Dec 2026), but does this one.
    static let clientInfo = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    private static let firstClientInfo = "<Mac14,15> <Mac OS X;27.0.1;26A434> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    static let userAgent = "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0"
    /// The serial number every Strata gave until 5.0.2. Apple refuses it since 1 Jan 2027 (-20970), for everyone at once.
    static let sharedSerial = "C02000000000"
    /// So every computer gets its own. No real Mac can have one of these: a 0 is never used for the year, the fourth character.
    static func newSerial() -> String { "C020" + String((0..<8).map { _ in "0123456789ABCDEFGHJKLMNPQRSTUVWXYZ".randomElement()! }) }
    private static let version = 3   // has its own serial number

    struct Machine: Codable {
        let deviceID: String, hardware: Data, state: Data, routing: String
        var version: Int? = nil   // none: registered before December 2026
        var identity: [String]? = nil   // what it was registered as, when that isn't the default: computer, serial number, user agent
        var ownSerial: Bool? = nil   // Strata made the serial number up, nobody chose it
        var registeredAs: StrataAnisetteIdentity {
            guard let identity, identity.count == 3 else { return StrataAnisetteIdentity(clientInfo: clientInfo, serial: sharedSerial, userAgent: userAgent) }
            return StrataAnisetteIdentity(clientInfo: identity[0], serial: identity[1], userAgent: identity[2])
        }
        func fits(_ wanted: StrataAnisetteIdentity) -> Bool {
            var mine = registeredAs
            if ownSerial == true { mine.serial = "" }
            return mine == wanted
        }
        /// What a Mac sends as its local user, derived from the device ID.
        static func localUser(_ deviceID: String) -> String { Data(deviceID.utf8).base64EncodedString() }
    }

    // MARK: Keychain (this iPhone only, never synchronised)

    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.strata.apple-device", kSecAttrAccount as String: "machine"]
    static func saved() throws -> Machine? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        // A locked Keychain must not look like "no device yet", or every try would register another one.
        guard status == errSecSuccess, let data = item as? Data else { throw StrataAddonError("The Keychain can't be read right now (\(status)).") }
        return try? PropertyListDecoder().decode(Machine.self, from: data)
    }
    private static func save(_ machine: Machine) throws {
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = try PropertyListEncoder().encode(machine)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw StrataAddonError("The new sign-in identity couldn't be saved (\(status)).") }
    }
    static func forget() { SecItemDelete(query as CFDictionary) }

    // MARK: Data for one request

    /// A saved sign-in belongs to the machine it was made with, so only a new sign-in replaces an old identity.
    static func fetch(newSignIn: Bool, report: (String) -> Void) async throws -> AnisetteData {
        let machine: Machine
        let wanted = StrataAnisetteIdentity.current
        if let known = try saved(), !newSignIn || ((known.version ?? 1) >= version && known.fits(wanted) && !StrataAnisetteIdentity.renew) { machine = known } else {
            report("Setting up sign-in on this iPhone…")
            machine = try await register(as: wanted)
            try save(machine)
            StrataAnisetteIdentity.renew = false
        }
        let now = Date(), current = (machine.version ?? 1) >= 2
        let proof = try AppleDeviceProof(state: machine.state, hardware: machine.hardware, date: now)
        guard let routing = UInt64(machine.routing) else { throw StrataAddonError("The saved sign-in identity is damaged.") }
        return AnisetteData(machineID: proof.machineID, oneTimePassword: proof.oneTimePassword, localUserID: Machine.localUser(machine.deviceID), routingInfo: routing,
                            deviceUniqueIdentifier: machine.deviceID, deviceSerialNumber: current ? machine.registeredAs.serial : "0", deviceDescription: current ? machine.registeredAs.clientInfo : firstClientInfo, date: now, locale: .current, timeZone: .current)
    }

    // MARK: Registration

    private static func register(as wanted: StrataAnisetteIdentity) async throws -> Machine {
        var identity = wanted
        if wanted.serial.isEmpty { identity.serial = newSerial() }
        let deviceID = UUID().uuidString.uppercased()
        var random = [UInt8](repeating: 0, count: 20)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { throw StrataAddonError("This iPhone couldn't make random data.") }
        let hardware = Data(random)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        let lookup = try await send(URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup")!, body: nil, deviceID: deviceID, identity: identity, session: session)
        guard let urls = lookup["urls"] as? [String: Any], let start = appleURL(urls["midStartProvisioning"]), let finish = appleURL(urls["midFinishProvisioning"]) else {
            throw StrataAddonError("Apple's list of sign-in services couldn't be read.")
        }
        let started = try response(try await send(start, body: [:], deviceID: deviceID, identity: identity, session: session))
        let registration = try AppleDeviceRegistration(challenge: try field(started, "spim"), hardware: hardware, date: Date())
        let finished = try response(try await send(finish, body: ["cpim": registration.request.base64EncodedString()], deviceID: deviceID, identity: identity, session: session))
        guard let routing = finished["X-Apple-I-MD-RINFO"] as? String, UInt64(routing) != nil else { throw StrataAddonError("Apple's answer lacks routing data.") }
        let state = try registration.finish(withPTM: try field(finished, "ptm"), trustKey: try field(finished, "tk"))
        return Machine(deviceID: deviceID, hardware: hardware, state: state, routing: routing, version: version,
                       identity: [identity.clientInfo, identity.serial, identity.userAgent], ownSerial: wanted.serial.isEmpty)
    }
    private static func appleURL(_ value: Any?) -> URL? {
        guard let text = value as? String, let url = URL(string: text), url.scheme == "https", url.host?.hasSuffix(".apple.com") == true else { return nil }
        return url
    }
    private static func field(_ reply: [String: Any], _ key: String) throws -> Data {
        if let data = reply[key] as? Data { return data }
        guard let text = reply[key] as? String, let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { throw StrataAddonError("Apple's answer lacks “\(key)”.") }
        return data
    }
    private static func response(_ reply: [String: Any]) throws -> [String: Any] {
        let inner = reply["Response"] as? [String: Any] ?? [:]
        guard let status = inner["Status"] as? [String: Any], let code = (status["ec"] as? NSNumber)?.intValue else { throw StrataAddonError("Apple's answer has no result.") }
        guard code == 0 else { throw StrataAddonError("Apple refused to register this iPhone's sign-in identity: \(status["em"] as? String ?? "no reason given") (\(code))") }
        return inner
    }
    private static func send(_ url: URL, body: [String: Any]?, deviceID: String, identity: StrataAnisetteIdentity, session: URLSession) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: 20)
        let time = ISO8601DateFormatter()   // UTC, no fractions
        for (key, value) in ["User-Agent": identity.userAgent, "X-MMe-Client-Info": identity.clientInfo, "X-Mme-Device-Id": deviceID, "X-Apple-I-MD-LU": Machine.localUser(deviceID),
                             "X-Apple-Client-App-Name": "Xcode", "X-Apple-I-Client-Bundle-Id": "com.apple.dt.Xcode", "X-Apple-I-SRL-NO": identity.serial, "X-Apple-I-Client-Time": time.string(from: Date()), "X-Apple-I-TimeZone": "UTC", "X-Apple-Locale": "en_US",
                             "Content-Type": "application/x-www-form-urlencoded", "Accept": "*/*"] { request.setValue(value, forHTTPHeaderField: key) }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try PropertyListSerialization.data(fromPropertyList: ["Header": [String: Any](), "Request": body], format: .xml, options: 0)
        }
        let (data, reply) = try await session.data(for: request)
        let status = (reply as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw StrataAddonError("Apple's registration service answered \(status).") }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw StrataAddonError("Apple's registration answer couldn't be read.") }
        return plist
    }
}
