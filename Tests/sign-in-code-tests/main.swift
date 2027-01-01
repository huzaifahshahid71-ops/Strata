// Checks how Strata asks for and checks Apple's verification code, against made-up answers. Never contacts Apple.
import Foundation
struct AnisetteData { var machineID = "m", oneTimePassword = "o", localUserID = "l", routingInfo: UInt64 = 1, deviceUniqueIdentifier = "d", deviceDescription = "c", date = Date(), locale = Locale.current, timeZone = TimeZone.current }
enum AppleAPIError: Error { case requiresTwoFactorAuthentication, incorrectVerificationCode, unknown, customError(code: Int, message: String) }
final class AppleAPI { static let shared = AppleAPI(); let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [Fake.self]; return URLSession(configuration: c) }() }
final class Fake: URLProtocol {
    nonisolated(unsafe) static var answers: [String: [(Int, String)]] = [:]; nonisolated(unsafe) static var calls: [String] = []; nonisolated(unsafe) static var passwords: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let s = request.httpBodyStream { s.open(); var b = [UInt8](repeating: 0, count: 4096); while case let n = s.read(&b, maxLength: 4096), n > 0 { body.append(contentsOf: b[0..<n]) } }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let key = request.httpMethod! + " " + request.url!.path
        Fake.passwords.append(request.value(forHTTPHeaderField: "X-Apple-I-MD") ?? "")
        Fake.calls.append(key + ((json?["phoneNumber"] as? [String: Any])?["id"].map { " #\($0)" } ?? ""))
        var list = Fake.answers[key] ?? [(500, "")]; let answer = list.removeFirst(); if !list.isEmpty { Fake.answers[key] = list }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: answer.0, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.1.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
}
let numbers = #"{"trustedPhoneNumbers":[{"id":3,"lastTwoDigits":"42","numberWithDialCode":"x","pushMode":"sms"}]}"#
let good = #"<plist version="1.0"><dict><key>ec</key><integer>0</integer></dict></plist>"#
let wrong = #"<plist version="1.0"><dict><key>ec</key><integer>-21669</integer><key>em</key><string>no</string></dict></plist>"#
let info = "GET /auth", push = "GET /auth/verify/trusteddevice", text = "PUT /auth/verify/phone", check = "POST /auth/verify/phone/securitycode", device = "GET /grandslam/GsService2/validate"
nonisolated(unsafe) var failed = 0
func run(_ name: String, _ answers: [String: [(Int, String)]], alreadySent: Bool = false, textFirst: Bool = false, askText: Bool = false, expect: [String], accepted: Bool = true, says: String) async {
    Fake.answers = answers; Fake.calls = []; var said = "", ok = true
    do {
        try await Authentication.requestTrustedDeviceTwoFactorCode(dsid: "1", idmsToken: "t", alreadySent: alreadySent, textFirst: textFirst, anisetteData: AnisetteData()) { done in
            if askText { _ = await Authentication.sendCodeBySMS() }
            said = Authentication.lastCodeDelivery; done("123456")
        }
    } catch { ok = false }
    let pass = Fake.calls == expect && ok == accepted && said.contains(says); if !pass { failed += 1 }
    print(pass ? "PASS" : "FAIL", name, pass ? "" : "\(Fake.calls) ok=\(ok) \(said)")
}
/// Apple's one-time data is renewed when entering the code takes long, and the old data is kept when that fails.
func renewal(_ name: String, age: TimeInterval, renews: Bool, expect: [String]) async {
    Fake.answers = [info: [(200, numbers)], push: [(200, "")], device: [(200, good)]]; Fake.calls = []; Fake.passwords = []
    var old = AnisetteData(); old.date = Date().addingTimeInterval(-age)
    try? await Authentication.requestTrustedDeviceTwoFactorCode(dsid: "1", idmsToken: "t", anisetteData: old, renewData: { renews ? { var n = AnisetteData(); n.oneTimePassword = "new"; return n }() : nil }) { $0("123456") }
    let pass = Fake.passwords == expect; if !pass { failed += 1 }
    print(pass ? "PASS" : "FAIL", name, pass ? "" : "\(Fake.passwords)")
}
await renewal("old one-time data is renewed", age: 90, renews: true, expect: ["new", "new", "new"])
await renewal("fresh one-time data is kept", age: 0, renews: true, expect: ["o", "o", "o"])
await renewal("no newer data: the old is used", age: 90, renews: false, expect: ["o", "o", "o"])
await run("device code", [info: [(200, numbers)], push: [(200, "")], device: [(200, good)]], expect: [info, push, device], says: "asked to show")
await run("already sent is asked for too", [info: [(200, numbers)], push: [(200, "")], device: [(200, good)]], alreadySent: true, expect: [info, push, device], says: "asked to show")
await run("refused by devices, texts by itself", [info: [(200, numbers)], push: [(403, "")], text: [(200, "")], check: [(200, "")]], alreadySent: true, expect: [info, push, text + " #3", check + " #3"], says: "ending in 42")
await run("everything refused still takes a code", [info: [(403, "")], push: [(403, "")], text: [(403, "")], device: [(200, good)]], alreadySent: true, expect: [info, push, text + " #1", device], says: "Enter the code Apple shows")
await run("stale number is corrected once", [info: [(500, "")], push: [(200, "")], text: [(412, numbers), (200, "")], check: [(200, "")]], askText: true, expect: [info, push, info, text + " #1", text + " #3", check + " #3"], says: "ending in 42")
await run("text already active", [info: [(200, numbers)], push: [(200, "")], text: [(412, numbers)], check: [(200, "")]], askText: true, expect: [info, push, text + " #3", check + " #3"], says: "last text message")
await run("too many texts, last code works", [info: [(200, numbers)], push: [(200, "")], text: [(423, #"{"serviceErrors":[{"code":"-22981","message":"Try later"}]}"#)], check: [(200, "")]], askText: true, expect: [info, push, text + " #3", check + " #3"], says: "Try later")
await run("device code after asking for a text", [info: [(200, numbers)], push: [(200, "")], text: [(200, "")], check: [(400, #"{"serviceErrors":[{"code":"-21669"}]}"#)], device: [(200, good)]], askText: true, expect: [info, push, text + " #3", check + " #3", device], says: "ending in 42")
await run("account that only gets texts", [info: [(200, numbers)], text: [(200, "")], check: [(200, "")]], textFirst: true, expect: [info, text + " #3", check + " #3"], says: "ending in 42")
await run("wrong code", [info: [(200, numbers)], push: [(200, "")], device: [(200, wrong)]], expect: [info, push, device], accepted: false, says: "asked to show")
print(failed == 0 ? "ALL PASS" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
