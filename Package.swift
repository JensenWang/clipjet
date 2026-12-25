// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ClipJet",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ClipJetCore", targets: ["ClipJetCore"]),
        .library(name: "ClipJetSystem", targets: ["ClipJetSystem"]),
        .library(name: "ClipJetUI", targets: ["ClipJetUI"]),
        .executable(name: "ClipJetApp", targets: ["ClipJetApp"]),
        .executable(name: "clipjet-cli", targets: ["ClipJetCLI"])
    ],
    targets: [
        .target(
            name: "ClipJetCore",
            dependencies: [],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .target(
            name: "ClipJetSystem",
            dependencies: ["ClipJetCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics")
            ]
        ),
        .target(
            name: "ClipJetUI",
            dependencies: ["ClipJetCore", "ClipJetSystem"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("QuickLookUI"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .executableTarget(
            name: "ClipJetApp",
            dependencies: ["ClipJetCore", "ClipJetSystem", "ClipJetUI"],
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "ClipJetCLI",
            dependencies: ["ClipJetCore"],
            linkerSettings: [
                .linkedFramework("AppKit")
            ]
        ),
        .testTarget(
            name: "ClipJetCoreTests",
            dependencies: ["ClipJetCore"]
        ),
        .testTarget(
            name: "ClipJetPasteStackTests",
            dependencies: ["ClipJetCore", "ClipJetSystem", "ClipJetUI"]
        )
    ]
)
