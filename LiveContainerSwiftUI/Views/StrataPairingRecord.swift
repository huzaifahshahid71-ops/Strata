import Foundation
import CryptoKit

/// Validates the remote-pairing format consumed by the bundled idevice engine.
enum StrataPairingRecord {
    static func validate(_ data: Data) throws {
        guard data.count < 2_000_000 else { throw problem("That isn't a pairing file.") }
        if let old = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], old["HostID"] != nil, old["private_key"] == nil {
            throw problem("That is the older kind of pairing file, made for USB (often named .mobiledevicepairing). Strata needs a remote pairing file: export that kind in your pairing tool, or tap Pair This iPhone and Strata makes one.")
        }
        guard data.count < 2_000_000,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let publicKey = plist["public_key"] as? Data, publicKey.count == 32,
              let privateKey = plist["private_key"] as? Data, privateKey.count == 32,
              let identifier = plist["identifier"] as? String, !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: privateKey),
              key.publicKey.rawRepresentation == publicKey else {
            throw problem("That isn't a remote pairing file, or it is damaged. Choose the one your pairing tool made for this device.")
        }
    }
    private static func problem(_ text: String) -> NSError { NSError(domain: "StrataJIT", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
}
