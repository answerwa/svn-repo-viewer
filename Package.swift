// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SvnRepoViewer",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "SvnRepoViewer", targets: ["SvnRepoViewer"])
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "SvnRepoViewer",
            dependencies: []
        ),
        .testTarget(
            name: "SvnRepoViewerTests",
            dependencies: ["SvnRepoViewer"]
        )
    ]
)