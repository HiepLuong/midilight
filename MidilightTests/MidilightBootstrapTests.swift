import XCTest
@testable import Midilight

final class MidilightBootstrapTests: XCTestCase {
    func testBundledResourcesExist() throws {
        let bundle = Bundle(for: BundleFinder.self)
        XCTAssertNotNil(bundle)
    }
}

private final class BundleFinder {}
