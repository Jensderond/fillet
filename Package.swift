// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FilletKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "FilletKit", targets: ["FilletKernel", "FilletCore", "FilletViewport", "FilletAgent"]),
        // One command, two names: agents set up before 0.11 start it as `fillet-mcp`.
        .executable(name: "fillet", targets: ["fillet-cli"]),
        .executable(name: "fillet-mcp", targets: ["fillet-cli"]),
        .executable(name: "fillet-bench", targets: ["fillet-bench"]),
        .executable(name: "texture-lab", targets: ["texture-lab"]),
    ],
    targets: [
        // Built by scripts/build-occt.sh: OpenCascade (with scripts/occt-patches) as one dynamic
        // OCCT.framework per platform (macOS, iOS, iOS simulator), embedded in the app (LGPL 2.1).
        .binaryTarget(name: "OCCT", path: "vendor/OCCT.xcframework"),
        .target(
            name: "CFilletKernel",
            dependencies: ["OCCT"],
            exclude: ["occt"],
            cxxSettings: [
                // Symlink to vendor/occt-include (OCCT headers, created by the build script).
                .headerSearchPath("occt"),
            ]
        ),
        .target(name: "FilletKernel", dependencies: ["CFilletKernel"]),
        .target(name: "FilletCore", dependencies: ["FilletKernel"]),
        .target(name: "FilletViewport", dependencies: ["FilletKernel"]),
        // MCP server: agents model through the same document, recompute and renderer as the app.
        .target(name: "FilletAgent", dependencies: ["FilletCore", "FilletKernel", "FilletViewport"],
                resources: [
                    // The guides agents ask for. In the code, since the command is a single file.
                    .embedInCode("Skills"),
                ]),
        // JavaScript that designs with the agent tools. Only for the command, not the apps.
        .target(name: "FilletScript", dependencies: ["FilletAgent", "FilletCore"]),
        // The `fillet` command: scripts, a REPL, single tools, skills and the MCP server, without a window.
        .executableTarget(name: "fillet-cli", dependencies: ["FilletAgent", "FilletCore", "FilletScript"]),
        // Recompute benchmark: `swift run -c release fillet-bench [design.fillet]` (see docs/performance.md).
        .executableTarget(name: "fillet-bench", dependencies: ["FilletCore", "FilletKernel"]),
        // Surface-texture workbench: `swift run -c release texture-lab help` (renders, export, mesh checks, samples).
        .executableTarget(name: "texture-lab", dependencies: ["FilletAgent", "FilletCore", "FilletKernel", "FilletViewport"]),
        .testTarget(name: "FilletKernelTests", dependencies: ["FilletKernel", "CFilletKernel"]),
        .testTarget(name: "FilletCoreTests", dependencies: ["FilletCore"]),
        .testTarget(name: "FilletViewportTests", dependencies: ["FilletViewport"]),
        .testTarget(name: "FilletScriptTests", dependencies: ["FilletScript", "FilletAgent", "FilletCore"]),
        .testTarget(name: "FilletAgentTests", dependencies: ["FilletAgent", "FilletCore", "FilletKernel", "FilletViewport"]),
    ],
    cxxLanguageStandard: .cxx17
)
