// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "HyperTypo",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "HyperTypo", targets: ["HyperTypo"]),
    ],
    targets: [
        // Ядро распознавания: только Foundation, тестируется без интерфейса
        .target(name: "HyperTypoCore", path: "Sources/HyperTypoCore"),
        // Приложение для строки меню (AppKit)
        .executableTarget(name: "HyperTypo", dependencies: ["HyperTypoCore"], path: "Sources/HyperTypo"),
        .testTarget(name: "HyperTypoCoreTests", dependencies: ["HyperTypoCore"], path: "Tests/HyperTypoCoreTests"),
    ]
)
