import XCTest
@testable import KiteloopCore

final class TestHostCopyTests: XCTestCase {

    func testTheSuitesCopyOpenedByAPersonNamesTheRealApp() {
        XCTAssertEqual(TestHostCopy.realIdentifier(for: "ai.kasatkin.kiteloop.tests", isTesting: false),
                       "ai.kasatkin.kiteloop")
    }

    func testATestRunAndTheAppItselfAreLeftAlone() {
        XCTAssertNil(TestHostCopy.realIdentifier(for: "ai.kasatkin.kiteloop.tests", isTesting: true))
        XCTAssertNil(TestHostCopy.realIdentifier(for: "ai.kasatkin.kiteloop", isTesting: false))
        XCTAssertNil(TestHostCopy.realIdentifier(for: "ai.kasatkin.kiteloop.qa", isTesting: false))
        XCTAssertNil(TestHostCopy.realIdentifier(for: nil, isTesting: false))
        XCTAssertNil(TestHostCopy.realIdentifier(for: ".tests", isTesting: false))
    }

    func testTheInstalledCopyIsOpenedBeforeABuildFolders() {
        let built = URL(fileURLWithPath: "/Users/me/Library/Developer/Xcode/DerivedData/K/Build/Products/Debug/Kiteloop.app")
        let installed = URL(fileURLWithPath: "/Applications/Kiteloop.app")
        let folders = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/Users/me/Applications")]

        XCTAssertEqual(TestHostCopy.pick(from: [built, installed], installed: folders), installed)
        XCTAssertEqual(TestHostCopy.pick(from: [built], installed: folders), built, "with none installed, a build will do")
        XCTAssertNil(TestHostCopy.pick(from: [], installed: folders))
    }
}
