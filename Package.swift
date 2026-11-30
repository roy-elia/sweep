// swift-tools-version:6.2
import PackageDescription

let package = Package(
  name: "Sweep",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "Sweep", targets: ["Sweep"]),
    .library(name: "SweepCore", targets: ["SweepCore"]),
  ],
  targets: [
    // libyara 4.5.8 (BSD-3-Clause), vendored unmodified. See Sources/CYara/README.sweep.
    .target(
      name: "CYara",
      exclude: ["LICENSE", "README.sweep", "modules/module_list"],
      cSettings: [
        .headerSearchPath("."),
        .define("USE_MACH_PROC"), .define("HAVE_SCAN_PROC_IMPL", to: "1"),
        .define("HASH_MODULE"), .define("HAVE_COMMONCRYPTO_COMMONCRYPTO_H"), .define("MACHO_MODULE"),
        .define("HAVE_STDBOOL_H"), .define("HAVE_STRLCPY"), .define("HAVE_STRLCAT"), .define("HAVE_MEMMEM"),
        .define("HAVE_TIMEGM"), .define("HAVE_CLOCK_GETTIME"),
        .define("BUCKETS_128", to: "1"), .define("CHECKSUM_1B", to: "1"), .define("NDEBUG"),
        // The matcher is the hot loop of the scan; keep it optimized in debug builds and tests too.
        .unsafeFlags(["-O2"]),
      ]),
    .target(name: "SweepCore", dependencies: ["CYara"], swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "Sweep", dependencies: ["SweepCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    // Optional root helper that only measures system cache and log folders (see SweepCore/PrivilegedHelper.swift).
    .executableTarget(name: "SweepHelper", dependencies: ["SweepCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    // Native messaging host for Sweep's browser extension (see SweepCore/BrowserTabs/BrowserBridge.swift).
    .executableTarget(name: "SweepBrowserHost", dependencies: ["SweepCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "SweepCoreTests", dependencies: ["SweepCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
  ]
)
