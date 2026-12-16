// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MuseAccounts",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MuseAccounts", targets: ["MuseAccounts"])
    ],
    targets: [
        .executableTarget(
            name: "MuseAccounts",
            path: "Sources/MuseAccounts",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
