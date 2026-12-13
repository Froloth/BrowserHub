// swift-tools-version: 6.0
import PackageDescription

// Shared by the BrowserHub Mac host and the BrowserHubMobile iOS app. Foundation and CryptoKit only: this package
// MUST NOT gain a dependency. Tools version 6.0 keeps it loadable by Xcode 16 and later; `.treatAllWarnings` needs
// 6.2, so warnings become errors through the compiler flag, which SwiftPM allows for root and local path packages.
let strict: [SwiftSetting] = [
    .unsafeFlags(["-warnings-as-errors"]),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "ABRemote",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "ABRemote", targets: ["ABRemote"]),
    ],
    targets: [
        .target(name: "ABRemote", swiftSettings: strict),
        .testTarget(name: "ABRemoteTests", dependencies: ["ABRemote"], swiftSettings: strict),
    ],
    swiftLanguageModes: [.v6]
)
