// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Robot",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RobotCore", targets: ["RobotCore"]),
        .executable(name: "RobotApp", targets: ["RobotApp"]),
    ],
    targets: [
        .target(name: "RobotCore"),
        .executableTarget(name: "RobotApp", dependencies: ["RobotCore"]),
        .testTarget(name: "RobotCoreTests", dependencies: ["RobotCore"]),
    ]
)
