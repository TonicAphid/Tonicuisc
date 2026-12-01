// swift-tools-version: 6.0
import PackageDescription

/// 三端共享的 Swift Package。
///
/// 分层：
/// - `TonicCore`   模型 / 网络 / 登录 / 播放器（纯 Foundation + AVFoundation，可单测）
/// - `TonicDesign` 设计令牌（颜色、字号、间距）
/// - `TonicUI`     SwiftUI 界面 + 会话装配
///
/// 依赖只向下：UI → Design → Core，Core 不认识任何 UI 类型。
let package = Package(
    name: "TonicKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(name: "TonicCore", targets: ["TonicCore"]),
        .library(name: "TonicDesign", targets: ["TonicDesign"]),
        .library(name: "TonicUI", targets: ["TonicUI"])
    ],
    targets: [
        .target(
            name: "TonicCore",
            path: "Sources/TonicCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "TonicDesign",
            dependencies: ["TonicCore"],
            path: "Sources/TonicDesign",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "TonicUI",
            dependencies: ["TonicCore", "TonicDesign"],
            path: "Sources/TonicUI",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TonicCoreTests",
            dependencies: ["TonicCore"],
            path: "Tests/TonicCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
