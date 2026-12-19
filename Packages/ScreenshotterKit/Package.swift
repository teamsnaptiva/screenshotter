// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ScreenshotterKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AnnotationKit", targets: ["AnnotationKit"]),
        .library(name: "CaptureKit", targets: ["CaptureKit"]),
        .library(name: "ExportKit", targets: ["ExportKit"]),
        .library(name: "RecordingKit", targets: ["RecordingKit"]),
        .library(name: "SettingsKit", targets: ["SettingsKit"]),
        .library(name: "SharedUI", targets: ["SharedUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.1.0"),
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode", from: "1.6.0"),
    ],
    targets: [
        .target(name: "AnnotationKit"),
        .target(name: "CaptureKit"),
        .target(
            name: "ExportKit",
            dependencies: ["AnnotationKit", .product(name: "libwebp", package: "libwebp-Xcode")]
        ),
        .target(
            name: "RecordingKit",
            dependencies: ["AnnotationKit", "CaptureKit", "ExportKit"]
        ),
        .target(
            name: "SettingsKit",
            dependencies: [
                "AnnotationKit",
                "ExportKit",
                "RecordingKit",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
            ]
        ),
        .target(
            name: "SharedUI",
            dependencies: [
                "AnnotationKit",
                "CaptureKit",
                "ExportKit",
                "RecordingKit",
                "SettingsKit",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "AnnotationKitTests", dependencies: ["AnnotationKit"], exclude: ["__Snapshots__"]),
        .testTarget(name: "CaptureKitTests", dependencies: ["CaptureKit"]),
        .testTarget(name: "ExportKitTests", dependencies: ["ExportKit", "AnnotationKit"]),
        .testTarget(name: "RecordingKitTests", dependencies: ["RecordingKit", "AnnotationKit"], exclude: ["__Snapshots__"]),
        .testTarget(name: "SettingsKitTests", dependencies: ["SettingsKit"]),
        .testTarget(
            name: "SharedUITests", dependencies: ["SharedUI", "AnnotationKit", "CaptureKit", "SettingsKit", "ExportKit", "RecordingKit"],
            exclude: ["marketing-wallpaper.png"]),
    ]
)
