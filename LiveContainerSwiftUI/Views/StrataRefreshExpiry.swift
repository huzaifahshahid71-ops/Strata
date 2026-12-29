import Foundation

enum StrataRefreshExpiry {
    static func decode(_ data: Data) -> Date? {
        guard data.count < 4_000_000,
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let dictionary = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), options: [], format: nil) as? [String: Any] else { return nil }
        return dictionary["ExpirationDate"] as? Date
    }
    static func installedExpiry() -> Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let data = try? Data(contentsOf: url) else { return nil }
        // A profile-only refresh renews the profile on the iPhone, not the copy inside Strata.
        return [decode(data), StrataRenewedExpiry.current()].compactMap { $0 }.max()
    }
}
