// swift-tools-version: 5.9
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let engine = root.appendingPathComponent("build/engine").path
let bridge = root.appendingPathComponent("Bridge/include/module.modulemap").path
let package = Package(
    name: "StageInsert",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "StageInsert",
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
