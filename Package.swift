// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "KuaidaoEditor",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "KuaidaoEditor", targets: ["KuaidaoEditor"]),
        .executable(name: "OwlPolishHelper", targets: ["OwlPolishHelper"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/swiftlang/swift-markdown.git",
            exact: "0.8.0"
        )
    ],
    targets: [
        .target(
            name: "KuaidaoCore",
            dependencies: [
                .product(name: "Markdown", package: "swift-markdown")
            ]
        ),
        .target(name: "OwlPolishIPC"),
        .executableTarget(name: "OwlPolishHelper", dependencies: ["OwlPolishIPC"]),
        .executableTarget(
            name: "KuaidaoEditor",
            dependencies: ["KuaidaoCore", "OwlPolishIPC"]
        ),
        .testTarget(name: "OwlPolishHelperTests", dependencies: ["OwlPolishHelper"]),
        .testTarget(
            name: "KuaidaoCoreTests",
            dependencies: ["KuaidaoCore"]
        ),
        .testTarget(
            name: "KuaidaoEditorTests",
            dependencies: ["KuaidaoEditor"]
        )
    ]
)
