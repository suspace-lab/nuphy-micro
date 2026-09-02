// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "NuphyMicro",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentLightCore", targets: ["AgentLightCore"]),
        .library(name: "VIAKit", targets: ["VIAKit"]),
        .executable(name: "codex-micro-probe", targets: ["CodexMicroProbe"]),
        .executable(name: "agent-wire-probe", targets: ["AgentWireProbe"]),
        .executable(name: "nuphy-hook-bridge", targets: ["NuphyHookBridge"]),
        .executable(name: "NuphyMicro", targets: ["AgentLightApp"]),
    ],
    targets: [
        .target(
            name: "CDarwinNotify",
            publicHeadersPath: "include"
        ),
        .target(name: "AgentLightCore", dependencies: ["CDarwinNotify"]),
        .target(
            name: "VIAKit",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(
            name: "AgentLightHID",
            dependencies: ["AgentLightCore"],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
            ]
        ),
        .executableTarget(
            name: "CodexMicroProbe",
            dependencies: ["AgentLightCore"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "AgentWireProbe",
            dependencies: ["AgentLightCore", "AgentLightHID"]
        ),
        .executableTarget(
            name: "NuphyHookBridge",
            dependencies: ["AgentLightCore"]
        ),
        .executableTarget(
            name: "AgentLightApp",
            dependencies: ["AgentLightCore", "AgentLightHID"],
            exclude: [
                "Resources/AgentIcons",
                "Resources/CodexMicroShim",
                "Resources/NuphyBar.icns",
                "Resources/NuphyBarMenuBarIcon.png",
                "Resources/NuphyMicro.icns",
                "Resources/NuphyMicroMenuBarIcon.png",
            ],
            resources: [.copy("Resources/KeyboardAnimation")],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "AgentLightAppTests",
            dependencies: ["AgentLightApp", "AgentLightCore"]
        ),
        .testTarget(name: "AgentLightCoreTests", dependencies: ["AgentLightCore"]),
        .testTarget(name: "AgentLightHIDTests", dependencies: ["AgentLightHID"]),
        .testTarget(name: "VIAKitTests", dependencies: ["VIAKit"]),
    ]
)
