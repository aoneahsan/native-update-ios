// swift-tools-version: 5.9
import PackageDescription

// NativeUpdateSDK: signed over-the-air asset updates, rollback and the update floor for native iOS apps.
// Built from native-update/sdk/ios in the Native Update product repository; each release is copied here and tagged.
let package = Package(
    name: "native-update-ios",
    platforms: [.iOS(.v16)],
    products: [
        .library(name: "NativeUpdateSDK", targets: ["NativeUpdateSDK"])
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", "0.9.19"..<"0.10.0")
    ],
    targets: [
        .target(
            name: "NativeUpdateSDK",
            dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")],
            path: "Sources/NativeUpdateSDK",
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(
            name: "NativeUpdateSDKTests",
            dependencies: ["NativeUpdateSDK", .product(name: "ZIPFoundation", package: "ZIPFoundation")],
            path: "Tests/NativeUpdateSDKTests"
        )
    ]
)
