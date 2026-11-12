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
        // Ядро: модели, поиск Wine, бутылки, запуск процессов. Без интерфейса.
        .target(name: "KettikCore"),
        // Командная строка.
        .executableTarget(name: "kettik", dependencies: ["KettikCore"]),
        // Модель и окна приложения. Отдельная библиотека, чтобы модель покрывалась тестами.
        .target(name: "KettikUI", dependencies: ["KettikCore"]),
        // Точка входа приложения; в .app её упаковывает scripts/make_app.sh.
        .executableTarget(name: "KettikApp", dependencies: ["KettikUI"]),
        // Поддельный Wine для тестов.
        .target(name: "KettikTestSupport", dependencies: ["KettikCore"], path: "Tests/KettikTestSupport"),
        .testTarget(name: "KettikCoreTests", dependencies: ["KettikCore", "KettikTestSupport"]),
        .testTarget(name: "KettikUITests", dependencies: ["KettikUI", "KettikTestSupport"]),
    ]
)
