import XCTest
@testable import KiteloopCore

final class ApprovalPathsTests: XCTestCase {

    func testTheDefaultCatchesAPreRegistrationAtAnyDepth() {
        XCTAssertEqual(ApprovalPaths.firstProtected(["README.md", "PREREG.md"], globs: ApprovalPaths.defaults),
                       "PREREG.md")
        XCTAssertEqual(ApprovalPaths.firstProtected(["study/b/PREREG-replay.md"], globs: ApprovalPaths.defaults),
                       "study/b/PREREG-replay.md")
        XCTAssertNil(ApprovalPaths.firstProtected(["study/b/RESULTS.md", "notes/prereg.txt"],
                                                  globs: ApprovalPaths.defaults))
    }

    func testAConfiguredListAddsRulesAndVendoredScripts() {
        let globs = ApprovalPaths.defaults + ["RULES.md", "vendor/gates/**"]
        XCTAssertEqual(ApprovalPaths.firstProtected(["a.py", "vendor/gates/bin/gate.py"], globs: globs),
                       "vendor/gates/bin/gate.py")
        XCTAssertEqual(ApprovalPaths.firstProtected(["RULES.md"], globs: globs), "RULES.md")
    }

    func testAnEmptyListProtectsNothing() {
        XCTAssertNil(ApprovalPaths.firstProtected(["PREREG.md"], globs: []))
        XCTAssertNil(ApprovalPaths.problem(with: []))
    }

    func testBlankAndAbsoluteGlobsAreRefused() {
        XCTAssertNotNil(ApprovalPaths.problem(with: ["  "]))
        XCTAssertNotNil(ApprovalPaths.problem(with: ["/etc/PREREG.md"]))
        XCTAssertNil(ApprovalPaths.problem(with: ["**/PREREG*.md"]))
    }

    func testTheReasonNamesTheFile() {
        XCTAssertEqual(ApprovalPaths.reason("PREREG.md"), "touches a protected path: PREREG.md")
    }
}
