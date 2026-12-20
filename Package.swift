// swift-tools-version: 6.0
import PackageDescription
import Foundation

let plugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let clt: [SwiftSetting] = FileManager.default.fileExists(atPath:plugin)
    ? [.unsafeFlags(["-plugin-path", plugin])] : []

let package = Package(
    name: "BackgroundContext",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "BackgroundContext",resources:[.copy("Resources/VoiceCatalog.json")]),
        .testTarget(name: "BackgroundContextTests", dependencies: ["BackgroundContext"], swiftSettings: clt)
    ],
    swiftLanguageModes: [.v5]
)
