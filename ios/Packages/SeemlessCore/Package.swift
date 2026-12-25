// swift-tools-version:5.9
import PackageDescription

// The platform-independent part of Seemless for iOS: the loop detector and loop renderer ported
// from the Kotlin `loopengine` module, plus models, persistence and tag parsing. It uses only
// Foundation, so its tests also run on Linux.
let package = Package(
    name: "SeemlessCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "SeemlessCore", targets: ["SeemlessCore"]),
    ],
    targets: [
        .target(name: "CAtomics"),
        .target(name: "CStbVorbis", cSettings: [.define("STB_VORBIS_NO_PUSHDATA_API")]),
        .target(name: "SeemlessCore", dependencies: ["CAtomics", "CStbVorbis"]),
        .testTarget(
            name: "SeemlessCoreTests",
            dependencies: ["SeemlessCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
