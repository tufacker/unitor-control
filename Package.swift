// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UnitorControl",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "UnitorKit", targets: ["UnitorKit"]),
        .executable(name: "UnitorControl", targets: ["UnitorControl"]),
        .executable(name: "unitor", targets: ["unitor"]),
        .executable(name: "unitor-probe", targets: ["unitor-probe"]),
        .executable(name: "unitor-sx", targets: ["unitor-sx"]),
    ],
    targets: [
        // The protocol, the safety rules, reading, planning and writing. No UI.
        .target(name: "UnitorKit"),
        // The Mac app.
        .executableTarget(name: "UnitorControl", dependencies: ["UnitorKit"]),
        // Read-only command line: list, read, back up.
        .executableTarget(name: "unitor", dependencies: ["UnitorKit"]),
        // Small command-line research tools.
        .executableTarget(name: "unitor-probe"),
        .executableTarget(name: "unitor-sx", dependencies: ["UnitorKit"]),
        .testTarget(name: "UnitorKitTests", dependencies: ["UnitorKit"]),
    ],
    swiftLanguageModes: [.v5]
)
