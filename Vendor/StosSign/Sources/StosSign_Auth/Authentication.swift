//
//  Authentication.swift
//  StosSign
//
//  Created by Stossy11 on 18/12/2025.
//

import Foundation
import StosSign_API
import StosSign_Common
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public typealias AppleAPISession = StosSign_API.AppleAPISession
public typealias AppleAPIError = StosSign_API.AppleAPIError

public final class Authentication {
    public init() { }
    
    public static let dateFormatter = ISO8601DateFormatter()
    
    /// Keyboards and AutoFill like to add a space.
    static func cleanAppleID(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    public static func authenticate(
        appleID unsanitizedAppleID: String,
        password: String,
        anisetteData: AnisetteData,
        smsClientInfo: String? = nil,
        renewData: (() async -> AnisetteData?)? = nil,
        verificationHandler: ((@escaping (String?) -> Void) async -> Void)? = nil
    ) async throws -> (Account, AppleAPISession) {
        let sanitizedAppleID = cleanAppleID(unsanitizedAppleID)
        let macOSClientInfo: AnisetteData = .init(machineID: anisetteData.machineID, oneTimePassword: anisetteData.oneTimePassword, localUserID: anisetteData.localUserID, routingInfo: anisetteData.routingInfo, deviceUniqueIdentifier: anisetteData.deviceUniqueIdentifier, deviceSerialNumber: anisetteData.deviceSerialNumber, deviceDescription: smsClientInfo ?? anisetteData.deviceDescription, date: anisetteData.date, locale: anisetteData.locale, timeZone: anisetteData.timeZone)
        
        
        let clientDictionary: [String: Any] = [
            "bootstrap": true,
            "icscrec": true,
            "pbe": false,
            "prkgen": true,
            "svct": "iCloud",
            "capp": "Xcode",
            "loc": Locale.current.identifier,
            "X-Apple-Locale": Locale.current.identifier,
            "X-Apple-I-MD": anisetteData.oneTimePassword,
            "X-Apple-I-MD-M": anisetteData.machineID,
            "X-Mme-Device-Id": anisetteData.deviceUniqueIdentifier,
            "X-Apple-I-MD-LU": anisetteData.localUserID,
            "X-Apple-I-MD-RINFO": anisetteData.routingInfo,
            "X-Apple-I-SRL-NO": anisetteData.deviceSerialNumber,
            "X-Apple-I-Client-Time": dateFormatter.string(from: anisetteData.date),
            "X-Apple-I-TimeZone": TimeZone.current.abbreviation() ?? "PST"
        ]
        
        let context = GSAContext(username: sanitizedAppleID, password: password)
        guard let publicKey = context.start() else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        
        let initialParameters: [String: Any] = [
            "A2k": publicKey,
            "cpd": clientDictionary,
            "ps": ["s2k", "s2k_fo"],
            "o": "init",
            "u": sanitizedAppleID
        ]
        
        let responseDictionary = try await sendAuthenticationRequest(
            parameters: initialParameters,
            anisetteData: anisetteData
        )
        
        guard let c = responseDictionary["c"] as? String,
              let salt = responseDictionary["s"] as? Data,
              let iterations = responseDictionary["i"] as? Int,
              let serverPublicKey = responseDictionary["B"] as? Data
        else {
            throw URLError(.badServerResponse)
        }
        
        context.salt = salt
        context.serverPublicKey = serverPublicKey
        
        let sp = responseDictionary["sp"] as? String
        let isHexadecimal = (sp == "s2k_fo")
        
        guard let verificationMessage = context.makeVerificationMessage(
            iterations: iterations,
            isHexadecimal: isHexadecimal
        ) else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        
        let verificationParameters: [String: Any] = [
            "c": c,
            "cpd": clientDictionary,
            "M1": verificationMessage,
            "o": "complete",
            "u": sanitizedAppleID
        ]
        
        let verificationResponse = try await sendAuthenticationRequest(
            parameters: verificationParameters,
            anisetteData: anisetteData
        )
        
        guard let serverVerificationMessage = verificationResponse["M2"] as? Data,
              let serverDictionary = verificationResponse["spd"] as? Data,
              let statusDictionary = verificationResponse["Status"] as? [String: Any]
        else {
            throw URLError(.badServerResponse)
        }
        
        guard context.verifyServerVerificationMessage(serverVerificationMessage) else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        
        guard let decryptedData = serverDictionary.decryptedCBC(context: context) else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        
        guard let decryptedDictionary = try PropertyListSerialization.propertyList(
            from: decryptedData,
            format: nil
        ) as? [String: Any],
              let dsid = decryptedDictionary["adsid"] as? String,
              let idmsToken = decryptedDictionary["GsIdmsToken"] as? String
        else {
            throw URLError(.badServerResponse)
        }
        
        context.dsid = dsid
        
        let authType = statusDictionary["au"] as? String
        switch authType {
        case "trustedDeviceSecondaryAuth":
            guard let verificationHandler = verificationHandler else {
                throw AppleAPIError.requiresTwoFactorAuthentication
            }
            
            try await requestTrustedDeviceTwoFactorCode(
                dsid: dsid,
                idmsToken: idmsToken,
                anisetteData: macOSClientInfo,
                renewData: renewData,
                verificationHandler: verificationHandler
            )
            
            return try await authenticate(
                appleID: unsanitizedAppleID,
                password: password,
                anisetteData: await renewData?() ?? anisetteData,   // entering the code took a while
                smsClientInfo: smsClientInfo,
                renewData: renewData,
                verificationHandler: verificationHandler
            )
            
        case "secondaryAuth":
            guard let verificationHandler = verificationHandler else {
                throw AppleAPIError.requiresTwoFactorAuthentication
            }
            
            try await requestSMSTwoFactorCode(
                dsid: dsid,
                idmsToken: idmsToken,
                anisetteData: macOSClientInfo,
                renewData: renewData,
                verificationHandler: verificationHandler
            )
            
            return try await authenticate(
                appleID: unsanitizedAppleID,
                password: password,
                anisetteData: await renewData?() ?? anisetteData,   // entering the code took a while
                smsClientInfo: smsClientInfo,
                renewData: renewData,
                verificationHandler: verificationHandler
            )
            
        default:
            guard let sessionKey = decryptedDictionary["sk"] as? Data,
                  let c = decryptedDictionary["c"] as? Data
            else {
                throw URLError(.badServerResponse)
            }
            
            context.sessionKey = sessionKey
            
            let app = "com.apple.gs.xcode.auth"
            guard let checksum = context.makeChecksum(appName: app) else {
                throw AppleAPIError.authenticationHandshakeFailed
            }
            
            let tokenParameters: [String: Any] = [
                "app": [app],
                "c": c,
                "checksum": checksum,
                "cpd": clientDictionary,
                "o": "apptokens",
                "t": idmsToken,
                "u": dsid
            ]
            
            let token: String
            do {
                token = try await fetchAuthToken(
                    app: app,
                    parameters: tokenParameters,
                    context: context,
                    anisetteData: anisetteData
                )
            } catch AppleAPIError.customError(code: -22411, message: _) {
                // Apple accepted the password but wants the code only now, and says it has already sent it.
                guard let verificationHandler = verificationHandler else {
                    throw AppleAPIError.requiresTwoFactorAuthentication
                }
                try await requestTrustedDeviceTwoFactorCode(
                    dsid: dsid,
                    idmsToken: idmsToken,
                    alreadySent: true,
                    anisetteData: macOSClientInfo,
                    renewData: renewData,
                    verificationHandler: verificationHandler
                )
                return try await authenticate(
                    appleID: unsanitizedAppleID,
                    password: password,
                    anisetteData: await renewData?() ?? anisetteData,   // entering the code took a while
                    smsClientInfo: smsClientInfo,
                    renewData: renewData,
                    verificationHandler: verificationHandler
                )
            }
            
            let session = AppleAPISession(
                dsid: dsid,
                authToken: token,
                anisetteData: anisetteData
            )
            
            let account = try await AppleAPI.shared.fetchAccount(session: session)
            return (account, session)
        }
    }
    
    public static func authenticate(
        appleID unsanitizedAppleID: String,
        password: String,
        anisetteData: AnisetteData,
        smsClientInfo: String? = nil,
        verificationHandler: ((@escaping (String?) -> Void) -> Void)? = nil,
        completionHandler: @escaping (Account?, AppleAPISession?, Error?) -> Void
    ) {
        Task {
            do {
                let success = try await authenticate(appleID: unsanitizedAppleID, password: password, anisetteData: anisetteData, smsClientInfo: smsClientInfo) { veri in
                    verificationHandler?(veri)
                }
                
                completionHandler(success.0, success.1, nil)
            } catch {
                completionHandler(nil, nil, error)
            }
        }
    }
    

    public static func sendAuthenticationRequest(
        parameters requestParameters: [String: Any],
        anisetteData: AnisetteData
    ) async throws -> [String: Any] {
        guard let requestURL = URL(string: "https://gsa.apple.com/grandslam/GsService2") else {
            throw AppleAPIError.unknown
        }
        
        let parameters: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": requestParameters
        ]
        
        var httpHeaders = [
            "Content-Type": "text/x-xml-plist",
            "X-MMe-Client-Info": anisetteData.deviceDescription,
            "Accept": "*/*",
            "User-Agent": "AuthKit/1 (Macintosh; OS X 26.6) (com.apple.dt.Xcode/26.0)",
            // Since December 2026 Apple refuses clients that don't say they are Xcode (-20970, -29004).
            "X-Apple-I-Client-Bundle-Id": "com.apple.dt.Xcode",
            "X-Apple-Client-App-Name": "Xcode",
            "Connection": "close"
        ]
        
        let bodyData = try PropertyListSerialization.data(
            fromPropertyList: parameters,
            format: .xml,
            options: 0
        )
        
        var request = URLRequest(url: requestURL)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        httpHeaders.forEach { request.addValue($0.value, forHTTPHeaderField: $0.key) }
        
        let (data, _) = try await AppleAPI.shared.session.data(for: request)
        
        guard let responseDictionary = try PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) as? [String: Any],
              let dictionary = responseDictionary["Response"] as? [String: Any],
              let status = dictionary["Status"] as? [String: Any]
        else {
            throw URLError(.badServerResponse)
        }
        
        let errorCode = status["ec"] as? Int ?? 0
        guard errorCode == 0 else {
            switch errorCode {
            case -20101, -22406:
                throw AppleAPIError.incorrectCredentials
            case -22421:
                throw AppleAPIError.invalidAnisetteData
            case -20209:
                throw AppleAPIError.accountLocked
            default:
                guard let errorDescription = status["em"] as? String else {
                    throw AppleAPIError.unknown
                }
                
                let localizedDescription = "\(errorDescription) (\(errorCode))"
                throw AppleAPIError.customError(code: errorCode, message: localizedDescription)
            }
        }
        
        return dictionary
    }

    public static func makeTwoFactorCodeRequest(
        url: URL,
        dsid: String,
        idmsToken: String,
        anisetteData: AnisetteData
    ) -> URLRequest {
        let identityToken = "\(dsid):\(idmsToken)"
        let encodedIdentityToken = identityToken.data(using: .utf8)?.base64EncodedString() ?? ""
        
        let httpHeaders = [
            "Accept": "application/x-buddyml",
            "Accept-Language": "en-us",
            "Content-Type": "application/x-plist",
            "User-Agent": "Xcode",
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Apple-I-Client-Bundle-Id": "com.apple.dt.Xcode",
            "X-Apple-Client-App-Name": "Xcode",
            "X-Xcode-Version": "27.0 (27A5218g)",
            "X-Apple-Identity-Token": encodedIdentityToken,
            "X-Apple-I-MD-M": anisetteData.machineID,
            "X-Apple-I-MD": anisetteData.oneTimePassword,
            "X-Apple-I-MD-LU": anisetteData.localUserID,
            "X-Apple-I-MD-RINFO": "\(anisetteData.routingInfo)",
            "X-Mme-Device-Id": anisetteData.deviceUniqueIdentifier,
            "X-MMe-Client-Info": anisetteData.deviceDescription,
            "X-Apple-I-Client-Time": dateFormatter.string(from: anisetteData.date),
            "X-Apple-Locale": anisetteData.locale.identifier,
            "X-Apple-I-TimeZone": anisetteData.timeZone.abbreviation() ?? "PST",
            "Connection": "close"
        ]
        
        var request = URLRequest(url: url)
        httpHeaders.forEach { request.addValue($0.value, forHTTPHeaderField: $0.key) }
        
        return request
    }
    
    
    // Private funcs :3

    public static func fetchAuthToken(
        app: String,
        parameters: [String: Any],
        context: GSAContext,
        anisetteData: AnisetteData
    ) async throws -> String {
        let responseDictionary = try await sendAuthenticationRequest(
            parameters: parameters,
            anisetteData: anisetteData
        )
        
        guard let encryptedToken = responseDictionary["et"] as? Data else {
            throw URLError(.badServerResponse)
        }
        
        guard let token = encryptedToken.decryptedGCM(context: context) else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        
        guard let tokensDictionary = try PropertyListSerialization.propertyList(
            from: token,
            format: nil
        ) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        
        guard let appTokens = tokensDictionary["t"] as? [String: Any],
              let tokens = appTokens[app] as? [String: Any],
              let authToken = tokens["token"] as? String
        else {
            throw URLError(.badServerResponse)
        }
        
        return authToken
    }

    // MARK: Strata: asking for the code (trusted devices, or a text message)
    // The text message requests follow isideload (nab138, MIT): Apple's JSON API with the account's own phone numbers.
    public struct TrustedNumber: Identifiable, Sendable { public let id: Int; public let lastDigits: String }
    /// What happened to the last request for a code (for the UI).
    public nonisolated(unsafe) static var lastCodeDelivery: String = ""
    /// The account's phone numbers that can get a code by text message. Only the last digits are kept.
    public nonisolated(unsafe) static var trustedNumbers: [TrustedNumber] = []
    /// Where to write what Apple answered. Never gets account details.
    public nonisolated(unsafe) static var codeTrace: ((String) -> Void)?
    private nonisolated(unsafe) static var pendingTwoFactor: (dsid: String, idmsToken: String, anisette: AnisetteData)?
    /// Makes newer one-time data for the same computer. Apple's only works briefly, and entering a code can take minutes.
    private nonisolated(unsafe) static var renewPending: (() async -> AnisetteData?)?
    private static func freshPending() async -> (dsid: String, idmsToken: String, anisette: AnisetteData)? {
        guard let pending = pendingTwoFactor, Date().timeIntervalSince(pending.anisette.date) > 20, let newer = await renewPending?() else { return pendingTwoFactor }
        guard pendingTwoFactor?.dsid == pending.dsid else { return pendingTwoFactor }   // cancelled meanwhile
        pendingTwoFactor?.anisette = newer
        return pendingTwoFactor
    }
    /// The phone number a text message was sent to; the code is then checked against that number.
    private nonisolated(unsafe) static var smsNumber: Int?

    private static func codeRequest(_ path: String, method: String, body: [String: Any]? = nil) async throws -> (Int, [String: Any]) {
        guard let pending = await freshPending() else { throw AppleAPIError.requiresTwoFactorAuthentication }
        var request = makeTwoFactorCodeRequest(url: URL(string: "https://gsa.apple.com" + path)!, dsid: pending.dsid, idmsToken: pending.idmsToken, anisetteData: pending.anisette)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await AppleAPI.shared.session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
    }
    static func numbers(in reply: [String: Any]) -> [TrustedNumber] {
        (reply["trustedPhoneNumbers"] as? [[String: Any]] ?? []).compactMap { entry in
            (entry["id"] as? Int).map { TrustedNumber(id: $0, lastDigits: entry["lastTwoDigits"] as? String ?? "") }
        }
    }
    static func serviceError(in reply: [String: Any]) -> (code: String, message: String)? {
        guard let first = (reply["serviceErrors"] as? [[String: Any]])?.first else { return nil }
        return (first["code"] as? String ?? "unknown", first["message"] as? String ?? first["title"] as? String ?? "")
    }
    private static func loadTrustedNumbers() async {
        do {
            let (status, reply) = try await codeRequest("/auth", method: "GET")
            trustedNumbers = numbers(in: reply)
            codeTrace?("phone numbers: HTTP \(status), \(trustedNumbers.count) found")
        } catch { codeTrace?("phone numbers: \((error as NSError).code)") }
    }

    @discardableResult
    private static func pushTrustedDeviceCode() async -> Bool {
        guard let pending = await freshPending() else { return false }
        let request = makeTwoFactorCodeRequest(url: URL(string: "https://gsa.apple.com/auth/verify/trusteddevice")!, dsid: pending.dsid, idmsToken: pending.idmsToken, anisetteData: pending.anisette)
        do {
            let (_, response) = try await AppleAPI.shared.session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            codeTrace?("devices: HTTP \(status)")
            let sent = (200..<300).contains(status)
            lastCodeDelivery = sent ? "Apple was asked to show a code on your devices. If none appears in a few seconds, get it by text message."
                                    : "Apple didn't send a code to your devices (HTTP \(status))."
            return sent
        } catch {
            codeTrace?("devices: \((error as NSError).code)")
            lastCodeDelivery = "Couldn't ask Apple to send the code: \(error.localizedDescription)"
            return false
        }
    }
    /// Asks Apple to show the code on trusted devices again.
    public static func resendTrustedDeviceCode() async -> String {
        guard pendingTwoFactor != nil else { return "No sign-in is waiting for a code." }
        smsNumber = nil
        await pushTrustedDeviceCode()
        return lastCodeDelivery
    }
    /// Sends the code by text message to one of the account's trusted phone numbers instead (the first, if none is given).
    public static func sendCodeBySMS(to wanted: Int? = nil) async -> String {
        guard pendingTwoFactor != nil else { return "No sign-in is waiting for a code." }
        if trustedNumbers.isEmpty { await loadTrustedNumbers() }
        await textCode(to: wanted ?? trustedNumbers.first?.id ?? 1, mayRetry: true)
        return lastCodeDelivery
    }
    @discardableResult
    private static func textCode(to id: Int, mayRetry: Bool) async -> Bool {
        let digits = { trustedNumbers.first { $0.id == id }.map { $0.lastDigits.isEmpty ? "" : " ending in \($0.lastDigits)" } ?? "" }
        do {
            let (status, reply) = try await codeRequest("/auth/verify/phone", method: "PUT", body: ["phoneNumber": ["id": id], "mode": "sms"])
            let problem = serviceError(in: reply)
            codeTrace?("text message: HTTP \(status)\(problem.map { " " + $0.code } ?? "")")
            if (200..<300).contains(status) {
                smsNumber = id; lastCodeDelivery = "A code was sent by text message to your phone number\(digits())."
                return true
            }
            if let problem {
                // Apple sends no new message, but the last code still works.
                if ["-22979", "-22981"].contains(problem.code) { smsNumber = id }
                lastCodeDelivery = problem.message.isEmpty ? "Apple didn't send a text message (\(problem.code))." : problem.message
                return smsNumber == id
            }
            let known = numbers(in: reply)
            if status == 412, !known.isEmpty {
                trustedNumbers = known
                if known.contains(where: { $0.id == id }) {
                    smsNumber = id; lastCodeDelivery = "Use the code from the last text message to your phone number\(digits())."
                    return true
                }
                // The account doesn't have that number; Apple says which ones it has.
                if mayRetry { return await textCode(to: known[0].id, mayRetry: false) }
            }
            lastCodeDelivery = "Apple didn't send a text message (HTTP \(status))."
        } catch {
            codeTrace?("text message: \((error as NSError).code)")
            lastCodeDelivery = "Couldn't request a text message: \(error.localizedDescription)"
        }
        return false
    }
    /// Whether Apple accepts the code from the text message.
    private static func acceptsTextedCode(_ code: String, number: Int) async throws -> Bool {
        let (status, reply) = try await codeRequest("/auth/verify/phone/securitycode", method: "POST", body: ["securityCode": ["code": code], "phoneNumber": ["id": number], "mode": "sms"])
        let problem = serviceError(in: reply)
        codeTrace?("texted code: HTTP \(status)\(problem.map { " " + $0.code } ?? "")")
        if (200..<300).contains(status) { return true }
        if let problem, problem.code != "-21669" { throw AppleAPIError.customError(code: Int(problem.code) ?? status, message: problem.message) }
        return false
    }

    public static func requestTrustedDeviceTwoFactorCode(
        dsid: String,
        idmsToken: String,
        alreadySent: Bool = false,
        textFirst: Bool = false,
        anisetteData: AnisetteData,
        renewData: (() async -> AnisetteData?)? = nil,
        verificationHandler: @escaping (@escaping (String?) -> Void) async -> Void
    ) async throws {
        let verifyURL = URL(string: "https://gsa.apple.com/grandslam/GsService2/validate")!
        
        pendingTwoFactor = (dsid, idmsToken, anisetteData); renewPending = renewData
        smsNumber = nil; trustedNumbers = []
        defer { pendingTwoFactor = nil; renewPending = nil; smsNumber = nil }
        codeTrace?(textFirst ? "Apple wants a code by text message" : alreadySent ? "Apple wants a code and says it sent one" : "Apple wants a code from a device")
        await loadTrustedNumbers()
        // "Already sent" codes often don't show up, so ask in every case. When Apple refuses, a text message is left.
        if textFirst { _ = await sendCodeBySMS() }
        else if await pushTrustedDeviceCode() == false {
            let refusal = lastCodeDelivery
            if await !textCode(to: trustedNumbers.first?.id ?? 1, mayRetry: true), alreadySent {
                lastCodeDelivery = "Enter the code Apple shows on your devices. " + refusal
            }
        }
        
        let verificationCode = try await withCheckedThrowingContinuation { continuation in
            Task {
                await verificationHandler { code in
                    continuation.resume(returning: code)
                }
            }
        }
        
        guard let code = verificationCode else {
            throw AppleAPIError.requiresTwoFactorAuthentication
        }
        // A code from a device may be entered after asking for a text message, so that is checked below too.
        if let number = smsNumber, try await acceptsTextedCode(code, number: number) { return }
        
        var verifyRequest = makeTwoFactorCodeRequest(
            url: verifyURL,
            dsid: dsid,
            idmsToken: idmsToken,
            anisetteData: await freshPending()?.anisette ?? anisetteData
        )
        verifyRequest.allHTTPHeaderFields?["security-code"] = code
        
        let (data, _) = try await AppleAPI.shared.session.data(for: verifyRequest)
        
        guard let responseDictionary = try PropertyListSerialization.propertyList(
            from: data,
            format: nil
        ) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        
        let errorCode = responseDictionary["ec"] as? Int ?? 0
        codeTrace?("device code: \(errorCode)")
        guard errorCode == 0 else {
            switch errorCode {
            case -21669:
                throw AppleAPIError.incorrectVerificationCode
            default:
                guard let errorDescription = responseDictionary["em"] as? String else {
                    throw AppleAPIError.unknown
                }
                
                let localizedDescription = errorDescription + " (\(errorCode))"
                throw AppleAPIError.customError(code: errorCode, message: errorDescription)
            }
        }
    }

    public static func requestSMSTwoFactorCode(
        dsid: String,
        idmsToken: String,
        anisetteData: AnisetteData,
        renewData: (() async -> AnisetteData?)? = nil,
        verificationHandler: @escaping (@escaping (String?) -> Void) async -> Void
    ) async throws {
        try await requestTrustedDeviceTwoFactorCode(dsid: dsid, idmsToken: idmsToken, textFirst: true, anisetteData: anisetteData, renewData: renewData, verificationHandler: verificationHandler)
    }
}
