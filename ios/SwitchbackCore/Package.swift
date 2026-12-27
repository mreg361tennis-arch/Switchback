// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SwitchbackCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "SwitchbackCore", targets: ["SwitchbackCore"])],
    targets: [
        .target(name: "SwitchbackCore"),
        .testTarget(name: "SwitchbackCoreTests", dependencies: ["SwitchbackCore"], resources: [.copy("Fixtures")]),
    ]
)
