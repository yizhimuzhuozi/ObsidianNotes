// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ObsidianNotes",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ObsidianNotes", targets: ["ObsidianNotes"])
    ],
    targets: [
        .executableTarget(
            name: "ObsidianNotes",
            path: "Sources/ObsidianNotes",
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
