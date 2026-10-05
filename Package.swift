// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MemoryAtlas",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "MemoryAtlas", targets: ["MemoryAtlasApp"])],
    targets: [.executableTarget(name: "MemoryAtlasApp")]
)
