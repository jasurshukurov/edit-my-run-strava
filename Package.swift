// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Pacefolio",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PaceCore", targets: ["PaceCore"])],
    dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20")],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "PaceCore", dependencies: ["CSQLite", "ZIPFoundation"]),
        .testTarget(name: "PaceCoreTests", dependencies: ["PaceCore"])
    ]
)
