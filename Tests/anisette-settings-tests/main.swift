import Foundation
// Built with the part of StrataAnisetteSettings.swift above its view; see run.sh.
enum LCUtils { static let appGroupUserDefault: UserDefaults = { let d = UserDefaults(suiteName: "strata.anisette.test")!; d.removePersistentDomain(forName: "strata.anisette.test"); return d }() }
enum StrataOnDeviceAnisette { static let route = "on-device", clientInfo = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>", sharedSerial = "C02000000000", userAgent = "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0" }
let d = LCUtils.appGroupUserDefault
var failed = 0
func check(_ ok: Bool, _ name: String) { if !ok { failed += 1 }; print(ok ? "PASS" : "FAIL", name) }
for (text, want) in [("ani.example.com", "https://ani.example.com"), (" https://ani.example.com/ ", "https://ani.example.com"), ("https://a.example:8443/x", "https://a.example:8443/x"),
                     ("http://192.168.1.20:6969", "http://192.168.1.20:6969"), ("http://10.0.0.2", "http://10.0.0.2"), ("http://mac.local:6969", "http://mac.local:6969"), ("http://172.16.0.1", "http://172.16.0.1")] {
    check(StrataAnisette.address(text)?.absoluteString == want, "accepts \(text)")
}
for text in ["", "  ", "http://ani.example.com", "http://8.8.8.8", "http://172.32.0.1", "http://10.evil.com", "http://192.168.1.20.evil.com", "ftp://a.b", "https://u:p@a.b", "https://a.b?x=1", "file:///etc"] {
    check(StrataAnisette.address(text) == nil, "refuses “\(text)”")
}
typealias A = StrataAnisette
let me = StrataOnDeviceAnisette.route
check(A.source == .automatic && A.newRoutes() == [me, A.fallbacks[0]] + A.fallbacks, "default: this iPhone, then servers")
d.set(false, forKey: "StrataOnDeviceSignIn"); check(A.source == .server && !A.newRoutes().contains(me), "the old switch, off, still means servers")
d.set("iPhone", forKey: A.sourceKey); check(A.newRoutes() == [me], "only this iPhone")
d.set("server", forKey: A.sourceKey); d.set("http://192.168.1.20:6969", forKey: A.serverKey); d.set(false, forKey: A.othersKey)
check(A.newRoutes() == ["http://192.168.1.20:6969"], "only the own server"); check(A.routes(savedRoute: me) == [me] && A.routes(savedRoute: "https://x.y") == ["https://x.y"], "a saved sign-in keeps its source")
d.set("http://bad.example", forKey: A.serverKey); check(A.server == A.defaultServer, "an unusable saved address falls back")
typealias I = StrataAnisetteIdentity
check(I.standard.problem == nil && I.current == .standard, "the defaults are valid")
var x = I.standard; x.clientInfo = "<Mac14,2> <macOS;15.0;24A335> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"; check(x.problem != nil, "macOS is refused")
x = .standard; x.clientInfo = "MacBook"; check(x.problem != nil, "wrong form is refused"); x = .standard; x.userAgent = "a\r\nX: y"; check(x.problem != nil, "line breaks are refused"); x = .standard; x.serial = "abc"; check(x.problem != nil, "short serial is refused")
x = .standard; x.serial = "C02ABCDEF123"; x.save(); check(I.current == x && x.problem == nil, "saved and read"); x = .standard; x.serial = "C02000000000"; check(x.problem != nil, "the shared serial number is refused")
d.set(["clientInfo": x.clientInfo, "serial": x.serial, "userAgent": x.userAgent], forKey: "StrataAnisetteIdentity"); check(I.current == .standard, "a saved shared serial number becomes automatic")
I.standard.save(); check(I.current == .standard && d.dictionary(forKey: "StrataAnisetteIdentity") == nil, "defaults restored")
I.renew = true; check(I.renew, "renew on"); I.renew = false; check(!I.renew, "renew off")
print(failed == 0 ? "ALL PASS" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
