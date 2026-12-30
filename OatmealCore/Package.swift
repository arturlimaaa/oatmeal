// swift-tools-version: 6.2
// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
// Modified by Artur Lima for Oatmeal, 2026.

import PackageDescription

let package = Package(
    name: "OatmealCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "OatmealCore", targets: ["OatmealCore", "DesignSystem"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/Clipy/Sauce.git", from: "2.2.0"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts.git", from: "2.0.0"),
        // No traits: the default one links a prebuilt text-normalization binary that only TTS uses.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7", traits: []),
    ],
    targets: [
        .target(
            name: "OatmealCore",
            dependencies: [
                "AudioTap",
                .product(name: "GRDB", package: "GRDB.swift"),
                "Sauce",
                "KeyboardShortcuts",
                "FluidAudio",
            ],
            path: "Sources",
            exclude: ["AudioTap", "DesignSystem"]
        ),
        // Objective-C, because Swift cannot catch the NSException AVFAudio raises.
        .target(name: "AudioTap"),
        .target(
            name: "DesignSystem",
            dependencies: ["OatmealCore"],
            resources: [.copy("Fonts")]
        ),
        .executableTarget(
            name: "oatmeal-trace",
            dependencies: ["OatmealCore"],
            path: "Tools/oatmeal-trace"
        ),
        .testTarget(
            name: "OatmealCoreTests",
            dependencies: ["AudioTap", "OatmealCore"],
            path: "Tests",
            exclude: ["DesignSystemTests", "Bench"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "Bench",
            dependencies: ["OatmealCore"],
            path: "Tests/Bench",
            exclude: ["Fixtures"]
        ),
        .testTarget(
            name: "DesignSystemTests",
            dependencies: ["DesignSystem"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
