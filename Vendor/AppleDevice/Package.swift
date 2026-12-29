// swift-tools-version: 5.9
import PackageDescription

// Registers a "computer" with Apple and makes its one-time sign-in data on this iPhone, so no anisette server is needed.
// apple_auth_src and apple_auth_include: github.com/apple-auth/apple-auth e262cd6 (MIT), device part only, unmodified.
// CMbedCrypto: Mbed TLS 3.6.2 (Apache-2.0 or GPL-2.0-or-later), only the files that part uses, with its own small configuration.
let package = Package(
    name: "AppleDevice",
    platforms: [.iOS(.v14), .macOS(.v12)],
    products: [.library(name: "AppleDevice", targets: ["AppleDevice"])],
    targets: [
        .target(name: "CMbedCrypto"),
        .target(name: "AppleDevice", dependencies: ["CMbedCrypto"],
                cxxSettings: [.headerSearchPath("apple_auth_src"), .headerSearchPath("apple_auth_include")]),
    ],
    cxxLanguageStandard: .cxx20
)
