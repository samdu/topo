// swift-tools-version: 6.0
import PackageDescription

// The mind on a Mac: a `Brain` that answers through a resident native Claude Code process, and
// the hub's answering loop over it (`HubMind`). macOS only, since it spawns `claude` and holds its
// process group.
let package = Package(
    name: "TopoMind",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TopoMind", targets: ["TopoMind"]),
    ],
    dependencies: [
        .package(path: "../TopoCore"),
        .package(path: "../TopoTurn"),
        .package(path: "../TopoAuth"),
        // `topo secret`, which the hub serves its mind as the phone serves its guest.
        .package(path: "../TopoProxy"),
    ],
    targets: [
        .target(name: "TopoMind", dependencies: [
            .product(name: "TopoCore", package: "TopoCore"),
            .product(name: "TopoTurn", package: "TopoTurn"),
            .product(name: "TopoAuth", package: "TopoAuth"),
            .product(name: "TopoTools", package: "TopoProxy"),
        ]),
        .testTarget(name: "TopoMindTests", dependencies: [
            "TopoMind",
            .product(name: "TopoCoreTesting", package: "TopoCore"),
        ], resources: [.copy("Fixtures")]),
    ]
)
