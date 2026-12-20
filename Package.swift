// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Monitor",
    platforms: [.macOS(.v14)],
    targets: [
        // Symlinks to the library in the sibling mos65xx checkout.
        .target(name: "CM6502"),
        .target(name: "Machine", dependencies: ["CM6502"]),
        .executableTarget(name: "Monitor", dependencies: ["Machine"]),
        .testTarget(name: "MachineTests", dependencies: ["Machine"]),
    ],
    cLanguageStandard: .c17
)
