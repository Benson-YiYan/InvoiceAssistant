// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "InvoiceAssistant",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "InvoiceAssistant", targets: ["InvoiceAssistant"])],
    targets: [.executableTarget(name: "InvoiceAssistant"), .testTarget(name: "InvoiceTests", dependencies: ["InvoiceAssistant"])]
)
