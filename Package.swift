// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Kettik",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KettikCore", targets: ["KettikCore"]),
        .executable(name: "kettik", targets: ["kettik"]),
        .executable(name: "KettikApp", targets: ["KettikApp"]),
    ],
    targets: [
        // Core: models, Wine discovery, bottles, launching processes. No UI.
        .target(name: "KettikCore"),
        // Command-line tool.
        .executableTarget(name: "kettik", dependencies: ["KettikCore"]),
        // App model and windows. A separate library so the model can be covered by tests.
        .target(name: "KettikUI", dependencies: ["KettikCore"]),
        // App entry point; scripts/make_app.sh packages it into the .app.
        .executableTarget(name: "KettikApp", dependencies: ["KettikUI"]),
        // Fake Wine for tests.
        .target(name: "KettikTestSupport", dependencies: ["KettikCore"], path: "Tests/KettikTestSupport"),
        .testTarget(name: "KettikCoreTests", dependencies: ["KettikCore", "KettikTestSupport"]),
        .testTarget(name: "KettikUITests", dependencies: ["KettikUI", "KettikTestSupport"]),
    ]
)
