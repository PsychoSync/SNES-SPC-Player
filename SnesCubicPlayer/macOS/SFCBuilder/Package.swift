// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SFCBuilder",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "SFCBuilder", targets: ["SFCBuilder"])
    ],
    targets: [
        .target(
            name: "CGme",
            path: "Sources/CGme",
            cxxSettings: [.define("VGM_YM2612_NUKED")]
        ),
        .target(
            name: "SPCBankCore",
            path: "Sources/SPCBankCore"
        ),
        .executableTarget(
            name: "SFCBuilder",
            dependencies: ["CGme", "SPCBankCore"],
            path: "Sources/SFCBuilder"
        ),
        .testTarget(
            name: "SFCBuilderTests",
            dependencies: ["SFCBuilder"]
        )
    ]
)
