// swift-tools-version: 6.0
// The host-less core: code the app runs that needs no app to run it — no
// SwiftUI, no AppKit, no process that has to be Kiteloop.app. Its tests run
// under `swift test`, with no test host, so they are safe to run while the app
// is up and the autopilot's own verify can run them. What moves here is what
// the dependency graph allows: a file whose every reference is already in here.
//
// One target per area, all reading the same source root: a target is the area's
// folders under `Models/` and `Services/`, and its `dependencies` are the only
// areas its files may name. `KiteloopCore` is the umbrella that re-exports them
// all, so the app and the tests go on importing one module. A file that needs
// another area says `import Kiteloop<Area>`; if that area is not among its own
// target's dependencies the build fails, which is the point — the areas below
// do not learn about the ones above. Chat lives in the Agents target and Push
// in Control: each pair names the other's types in both directions.
import PackageDescription

let package = Package(
    name: "KiteloopCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KiteloopCore", targets: ["KiteloopCore"]),
        // The test helpers both test targets share; the app's test bundle links
        // this product so the helpers exist once.
        .library(name: "KiteloopTestSupport", targets: ["KiteloopTestSupport"]),
    ],
    targets: [
        .target(name: "KiteloopAgents", dependencies: ["KiteloopFoundation", "KiteloopSettings"], path: "Sources/KiteloopCore", sources: ["Models/Agents", "Models/Chat", "Runtime", "Services/Agents", "Services/Chat"]),
        .target(name: "KiteloopAutopilot", dependencies: ["KiteloopAgents", "KiteloopBacklog", "KiteloopFoundation", "KiteloopGit", "KiteloopQA", "KiteloopSettings", "KiteloopWorkflow"], path: "Sources/KiteloopCore", sources: ["Models/Autopilot", "Services/Autopilot"]),
        .target(name: "KiteloopBacklog", dependencies: ["KiteloopAgents", "KiteloopFoundation", "KiteloopSettings"], path: "Sources/KiteloopCore", sources: ["Models/Backlog", "Services/Backlog"]),
        .target(name: "KiteloopControl", dependencies: ["KiteloopAgents", "KiteloopBacklog", "KiteloopCoordinator", "KiteloopFoundation", "KiteloopOutcomes", "KiteloopRoutines", "KiteloopSettings"], path: "Sources/KiteloopCore", sources: ["Services/Control", "Services/Push"]),
        .target(name: "KiteloopCoordinator", dependencies: ["KiteloopAgents", "KiteloopAutopilot", "KiteloopBacklog", "KiteloopFoundation", "KiteloopSettings"], path: "Sources/KiteloopCore", sources: ["Models/Coordinator", "Services/Coordinator"]),
        .target(name: "KiteloopFoundation", dependencies: [], path: "Sources/KiteloopCore", sources: ["Extensions", "Models/Foundation", "Services/Foundation"]),
        .target(name: "KiteloopGit", dependencies: ["KiteloopAgents", "KiteloopBacklog", "KiteloopFoundation", "KiteloopSettings", "KiteloopWorkflow"], path: "Sources/KiteloopCore", sources: ["Services/Git"]),
        .target(name: "KiteloopMemory", dependencies: ["KiteloopFoundation"], path: "Sources/KiteloopCore", sources: ["Models/Memory", "Services/Memory"]),
        .target(name: "KiteloopMetrics", dependencies: ["KiteloopAgents", "KiteloopAutopilot", "KiteloopFoundation", "KiteloopSettings"], path: "Sources/KiteloopCore", sources: ["Models/Metrics", "Services/Metrics"]),
        .target(name: "KiteloopOutcomes", dependencies: ["KiteloopFoundation"], path: "Sources/KiteloopCore", sources: ["Models/Outcomes", "Services/Outcomes"]),
        .target(name: "KiteloopProjects", dependencies: ["KiteloopAgents", "KiteloopBacklog", "KiteloopFoundation", "KiteloopRoutines", "KiteloopSettings"], path: "Sources/KiteloopCore", sources: ["Models/Projects", "Services/Projects"]),
        .target(name: "KiteloopQA", dependencies: ["KiteloopFoundation", "KiteloopSettings", "KiteloopWorkflow"], path: "Sources/KiteloopCore", sources: ["Services/QA"]),
        .target(name: "KiteloopRoutines", dependencies: ["KiteloopFoundation", "KiteloopMetrics", "KiteloopSettings"], path: "Sources/KiteloopCore", sources: ["Models/Routines", "Services/Routines"]),
        .target(name: "KiteloopSettings", dependencies: ["KiteloopFoundation"], path: "Sources/KiteloopCore", sources: ["Models/Settings", "Services/Settings"]),
        .target(name: "KiteloopWorkflow", dependencies: ["KiteloopAgents", "KiteloopFoundation"], path: "Sources/KiteloopCore", sources: ["Models/Workflow", "Services/Workflow"]),
        // The umbrella: `import KiteloopCore` is every area at once, which is what the app and most tests want.
        .target(name: "KiteloopCore", dependencies: ["KiteloopAgents", "KiteloopAutopilot", "KiteloopBacklog", "KiteloopControl", "KiteloopCoordinator", "KiteloopFoundation", "KiteloopGit", "KiteloopMemory", "KiteloopMetrics", "KiteloopOutcomes", "KiteloopProjects", "KiteloopQA", "KiteloopRoutines", "KiteloopSettings", "KiteloopWorkflow"], path: "Sources/KiteloopCore", sources: ["KiteloopCore.swift"]),
        // C, for the one thing Swift has no spelling of: a load-time
        // constructor. It points this process's Kiteloop logs at a temporary
        // directory before any test runs — see Tests/KiteloopTestLogRedirect.
        .target(name: "KiteloopTestLogRedirect", path: "Tests/KiteloopTestLogRedirect"),
        .target(name: "KiteloopTestSupport", dependencies: ["KiteloopCore", "KiteloopTestLogRedirect"],
                path: "Tests/KiteloopTestSupport",
                linkerSettings: [.linkedFramework("XCTest")]),
        .testTarget(name: "KiteloopCoreTests", dependencies: ["KiteloopCore", "KiteloopTestSupport"], path: "Tests/KiteloopCoreTests"),
    ],
    swiftLanguageModes: [.v6]
)
