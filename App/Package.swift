// swift-tools-version: 5.9
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let engine = ProcessInfo.processInfo.environment["STAGEINSERT_ENGINE_DIR"] ?? root.appendingPathComponent("build/engine").path
let bridge = root.appendingPathComponent("Bridge/include/module.modulemap").path
let package = Package(
    name: "StageInsert",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")],
    targets: [
        .executableTarget(
            name: "StageInsert",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            // SwiftPM target paths must stay inside App. Import the original Clang module directly.
            swiftSettings: [.unsafeFlags(["-Xcc", "-fmodule-map-file=" + bridge])],
            linkerSettings: [.unsafeFlags([
                "-L" + engine, "-lStageInsertEngine",
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                "-Xlinker", "-rpath", "-Xlinker", engine
            ])]
        )
    ]
)
