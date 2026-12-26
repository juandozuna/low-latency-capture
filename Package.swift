// swift-tools-version: 6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

func module(_ name: String, _ deps: [Target.Dependency] = [], linker: [LinkerSetting] = []) -> [Target] {
    [
        .target(name: name, dependencies: ["CaptureContracts"] + deps, swiftSettings: swift5, linkerSettings: linker),
        .testTarget(name: name + "Tests", dependencies: [.init(stringLiteral: name), "CaptureContracts"] + deps, swiftSettings: swift5),
    ]
}

let package = Package(
    name: "LowLatencyCapture",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CaptureKit", targets: [
            "CaptureContracts", "CoreBridge", "DeviceDiscovery", "VideoPipeline",
            "AudioPipeline", "EDIDDevices", "NDIBridge", "StudioUI", "WorkshopUI", "CaptureSessionKit",
        ]),
    ],
    targets: [
        // Portable C++20 core with a C ABI. No Apple frameworks allowed in here.
        .target(name: "LLCCore", path: "Core", exclude: ["tests", "CMakeLists.txt"], sources: ["src"], publicHeadersPath: "include"),
        .target(name: "CaptureContracts", swiftSettings: swift5),
        .testTarget(name: "CaptureContractsTests", dependencies: ["CaptureContracts"], swiftSettings: swift5),
        // NDI is loaded at run time. Built against Vendor/ndi/include when scripts/fetch-ndi.sh has run.
        .target(name: "CNDI", path: "Sources/CNDI", publicHeadersPath: "include"),
    ]
    + module("CoreBridge", ["LLCCore"])
    + module("DeviceDiscovery")
    + module("VideoPipeline")
    + module("AudioPipeline", ["LLCCore"])
    + module("EDIDDevices", ["LLCCore", "CoreBridge"])
    + module("NDIBridge", ["CNDI"])
    + module("StudioUI")
    + module("WorkshopUI")
    + module("CaptureSessionKit"),
    cxxLanguageStandard: .cxx20
)
