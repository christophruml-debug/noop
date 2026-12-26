// swift-tools-version: 5.9
import PackageDescription

// Fork only: reading glucose values through LibreLinkUp. Pure Foundation, no UIKit or Bluetooth.
let package = Package(
    name: "GlucoseKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "GlucoseKit", targets: ["GlucoseKit"])],
    targets: [
        .target(name: "GlucoseKit"),
        .testTarget(name: "GlucoseKitTests", dependencies: ["GlucoseKit"]),
    ]
)
