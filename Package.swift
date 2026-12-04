// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Deskmix",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Deskmix",
            path: "Sources/Deskmix",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("ApplicationServices"),
            ]
        )
    ]
)
