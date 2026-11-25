import XCTest
import AuroraKit

final class PackageSmokeTests: XCTestCase {
    func testGeneratedPackageUsesRootSourceAndLoadsCoreResource() {
        XCTAssertEqual(AuroraBase.version, "1.0.0")
        XCTAssertEqual(AuroraCore.greeting(), "Hello from the AuroraKit text resource")
    }
}
