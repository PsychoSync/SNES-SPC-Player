// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ROMBankBuilder",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ROMBankBuilder", targets: ["ROMBankBuilder"])
    ],
    targets: [
        .executableTarget(name: "ROMBankBuilder")
    ]
)
