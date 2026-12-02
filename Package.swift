// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacQoL",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "MacQoL", targets: ["MacQoL"])
    ],
    targets: [
        .executableTarget(
            name: "MacQoL",
            path: "Sources/MacQoL",
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("IOKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("Vision")
            ]
        )
    ]
)
