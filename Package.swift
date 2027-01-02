// swift-tools-version: 5.10
import PackageDescription
import Foundation

let store = ProcessInfo.processInfo.environment["CHIMEBAR_STORE"] == "1"
let settings: [SwiftSetting] = store ? [.define("APP_STORE")] : []

let package = Package(
    name: "Chimebar",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Chimebar", targets: ["AgentPulse"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.2")],
    targets: [
        .target(name: "PulseCore", swiftSettings: settings, linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "AgentPulse", dependencies: store ? ["PulseCore"] : ["PulseCore", "Sparkle"], swiftSettings: settings),
        .testTarget(name: "PulseCoreTests", dependencies: ["PulseCore"]),
        store ? .testTarget(name: "StoreTests", dependencies: ["AgentPulse", "PulseCore"])
              : .testTarget(name: "AgentPulseTests", dependencies: ["AgentPulse", "PulseCore"])
    ]
)
