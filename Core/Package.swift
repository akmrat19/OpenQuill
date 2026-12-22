// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NotebookCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "NotebookCore", targets: ["NotebookCore"])],
    targets: [
        .target(name: "NotebookCore"),
        .testTarget(name: "NotebookCoreTests", dependencies: ["NotebookCore"]),
    ]
)
