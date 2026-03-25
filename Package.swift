// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "bstats",
    platforms: [.macOS(.v15)],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "bstats",
            dependencies: [],
            path: "Sources/bstats",
            exclude: [],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ],
            linkerSettings: [
                // IOBluetooth removed — causes TCC SIGABRT crash when launched from
                // non-Bluetooth-entitled parent processes. Using IORegistry instead.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Info.plist",
                ]),
            ]
        ),
        .executableTarget(
            name: "bstats-fan-helper",
            dependencies: [],
            path: "Sources/bstats-fan-helper",
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
    ]
)
