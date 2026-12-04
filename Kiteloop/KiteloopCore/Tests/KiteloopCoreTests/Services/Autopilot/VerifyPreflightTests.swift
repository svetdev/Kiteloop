import XCTest
@testable import KiteloopCore
import KiteloopTestSupport
@testable import KiteloopAutopilot

/// A job's verify read before the job runs: a flag its script does not have
/// is found now, not after hours.
final class VerifyPreflightTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = try makeTemporaryDirectory(prefix: "verify-preflight")
        try FileManager.default.createDirectory(at: root.appending(path: "tools"), withIntermediateDirectories: true)
        let script = """
        import argparse
        parser = argparse.ArgumentParser()
        parser.add_argument("--strict", action="store_true")
        parser.add_argument("--out")
        parser.parse_args()
        """
        try script.write(to: root.appending(path: "tools/check.py"), atomically: true, encoding: .utf8)
    }

    func testAFlagTheScriptDoesNotHaveIsFound() {
        let problem = VerifyPreflight.problem(commands: ["python3 tools/check.py --check"], root: root)
        XCTAssertEqual(problem, "verify passes --check to tools/check.py, whose --help lists no such option")
    }

    func testFlagsTheScriptListsPass() {
        XCTAssertNil(VerifyPreflight.problem(commands: ["python3 -X dev tools/check.py --strict --out=x.json|grep -q ok"],
                                             root: root))
    }

    func testACdIntoTheScriptsFolderIsFollowed() {
        XCTAssertNotNil(VerifyPreflight.problem(commands: ["cd \"$(git rev-parse --show-toplevel)\" && python3 tools/check.py --check"],
                                                root: root), "the top level is the root")
        XCTAssertNotNil(VerifyPreflight.problem(commands: ["cd tools && python3 check.py --stricter"], root: root),
                        "--stricter is not --strict")
    }

    func testBrokenShellIsFound() {
        XCTAssertNotNil(VerifyPreflight.problem(commands: ["python3 tools/check.py && ("], root: root))
    }

    func testWhatCannotBeReadIsPassed() {
        XCTAssertNil(VerifyPreflight.problem(commands: ["python3 tools/missing.py --anything"], root: root))
        XCTAssertNil(VerifyPreflight.problem(commands: ["cd \"$(dirname x)\" && python3 tools/check.py --y"], root: root))
        XCTAssertNil(VerifyPreflight.problem(commands: ["make check --keep-going"], root: root))
    }
}
