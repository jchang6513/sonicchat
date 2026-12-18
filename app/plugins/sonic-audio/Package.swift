// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SonicAudio",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "SonicAudio", targets: ["SonicAudioPlugin"])
    ],
    dependencies: [
        .package(url: "https://github.com/ionic-team/capacitor-swift-pm.git", from: "8.0.0")
    ],
    targets: [
        // ggwave v0.4.0 C++ core (same version as the web build)
        .target(
            name: "GGWave",
            path: "ios/Sources/GGWave",
            exclude: ["LICENSE", "SOURCE.txt", "reed-solomon/LICENSE"],
            publicHeadersPath: "include",
            cxxSettings: [.headerSearchPath(".")]),
        .target(
            name: "SonicAudioPlugin",
            dependencies: [
                "GGWave",
                .product(name: "Capacitor", package: "capacitor-swift-pm")
            ],
            path: "ios/Sources/SonicAudioPlugin")
    ],
    cxxLanguageStandard: .cxx11
)
