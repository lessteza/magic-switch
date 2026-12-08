// swift-tools-version: 5.9
// magic-switch — GPL-3.0-or-later. See LICENSE.

import PackageDescription

let package = Package(
  name: "magic-switch",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "msw", targets: ["msw"])
  ],
  targets: [
    // Pure logic: config, allow-list, addresses, run log, reports. No IOBluetooth.
    .target(name: "MagicSwitchCore"),
    // The only code that talks to IOBluetooth. Every call goes through the allow-list.
    .target(
      name: "MagicSwitchBluetooth",
      dependencies: ["MagicSwitchCore"],
      linkerSettings: [.linkedFramework("IOBluetooth")]
    ),
    // Phase-1 CLI: status / take / release / repair, by hand on each Mac.
    .executableTarget(
      name: "msw",
      dependencies: ["MagicSwitchCore", "MagicSwitchBluetooth"],
      exclude: ["Info.plist"],
      // Bluetooth access from a bare binary needs an embedded usage description,
      // or TCC kills the process.
      linkerSettings: [
        .unsafeFlags([
          "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
          "-Xlinker", "Sources/msw/Info.plist",
        ])
      ]
    ),
    // Self-checks for MagicSwitchCore (Command Line Tools ship no XCTest).
    .executableTarget(name: "core-checks", dependencies: ["MagicSwitchCore"]),
  ]
)
