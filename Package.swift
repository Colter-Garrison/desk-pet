// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DeskPet",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "DeskPet", path: "Sources/DeskPet")
    ]
)
