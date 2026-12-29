// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TopoCore",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10), .tvOS(.v17)],
    products: [
        .library(name: "TopoCore", targets: ["TopoCore"]),
        .library(name: "TopoCoreTesting", targets: ["TopoCoreTesting"]),
        // Which Topo a bundle is, on its own: the extensions link this and none of the rest.
        .library(name: "TopoIdentity", targets: ["TopoIdentity"]),
    ],
    targets: [
        .target(name: "TopoCore"),
        .target(name: "TopoIdentity"),
        .target(name: "TopoCoreTesting", dependencies: ["TopoCore"]),
        .testTarget(name: "TopoCoreTests", dependencies: ["TopoCore", "TopoCoreTesting"]),
        .testTarget(name: "TopoIdentityTests", dependencies: ["TopoIdentity"]),
    ]
)
