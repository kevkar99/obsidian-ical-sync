// swift-tools-version:5.10
import Foundation
import PackageDescription

// Embedding an Info.plist in the binary gives it a bundle id and a usage description, so the
// calendar permission prompt also works when the tool is started by launchd.
let infoPlist = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("Sources/obsidian-ical-sync/Info.plist").path

let package = Package(
    name: "obsidian-ical-sync",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "obsidian-ical-sync", targets: ["obsidian-ical-sync"]),
    ],
    targets: [
        .target(name: "ICalSyncCore"),
        .executableTarget(
            name: "obsidian-ical-sync",
            dependencies: ["ICalSyncCore"],
            exclude: ["Info.plist"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                              "-Xlinker", "__info_plist", "-Xlinker", infoPlist]),
            ]
        ),
        .testTarget(name: "ICalSyncCoreTests", dependencies: ["ICalSyncCore"]),
    ]
)
