// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MacCharge",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MacChargeDischargeCore"),
        .target(name: "MacChargeDischargeIPC"),
        .target(name: "MacChargeSMC", exclude: ["LICENSE.reference"], linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "MacChargeDischargeHelper", dependencies: ["MacChargeDischargeCore", "MacChargeDischargeIPC", "MacChargeSMC"],
            swiftSettings: [.enableUpcomingFeature("ApproachableConcurrency")]),
        .executableTarget(name: "MacCharge", dependencies: ["MacChargeDischargeIPC"], resources: [.copy("Resources/MenuBarIcons"), .copy("Resources/ReferenceUI")], swiftSettings: [
            .enableUpcomingFeature("ApproachableConcurrency")
        ]),
        .executableTarget(name: "MacChargePower", linkerSettings: [.linkedFramework("Foundation")]),
        .executableTarget(name: "MacChargeSMCProbe", exclude: ["LICENSE.reference"],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .testTarget(name: "MacChargeTests", dependencies: ["MacCharge", "MacChargeDischargeCore", "MacChargeDischargeIPC"], swiftSettings: [
            .enableUpcomingFeature("ApproachableConcurrency")
        ])
    ]
)
