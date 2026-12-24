// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WallpaperMac",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "WallpaperMacCore",
            targets: ["WallpaperMacCore"]
        ),
        .executable(
            name: "WallpaperMac",
            targets: ["WallpaperMac"]
        )
    ],
    targets: [
        .target(
            name: "WallpaperMacCore",
            path: "Sources/WallpaperMacCore",
            resources: [
                .copy("Resources/online-wallpapers.json")
            ]
        ),
        .executableTarget(
            name: "WallpaperMac",
            dependencies: ["WallpaperMacCore"],
            path: "Sources/WallpaperMac",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("WebKit")
            ]
        ),
        .testTarget(
            name: "WallpaperMacCoreTests",
            dependencies: ["WallpaperMacCore"],
            path: "Tests/WallpaperMacCoreTests"
        )
    ]
)
