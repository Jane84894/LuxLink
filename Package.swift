// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LuxLink",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "LuxLinkCore",
            targets: ["LuxLinkCore"]
        )
    ],
    targets: [
        .target(
            name: "CIOAVService",
            path: "LuxLink/Bridge/SwiftPM",
            sources: ["shim.c"],
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "LuxLinkCore",
            dependencies: ["CIOAVService"],
            path: "LuxLink",
            exclude: [
                "App",
                "Bridge",
                "Views"
            ],
            sources: [
                "Models",
                "Services"
            ],
            resources: [.process("Resources")],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "LuxLinkTests",
            dependencies: ["LuxLinkCore"],
            path: "LuxLinkTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
