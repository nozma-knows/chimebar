// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Chimebar",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Chimebar", targets: ["AgentPulse"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.2")],
    targets: [
        .target(name: "PulseCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "AgentPulse", dependencies: ["PulseCore", "Sparkle"]),
        .testTarget(name: "PulseCoreTests", dependencies: ["PulseCore"]),
        .testTarget(name: "AgentPulseTests", dependencies: ["AgentPulse", "PulseCore"])
    ]
)
