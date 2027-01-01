import Security
import XCTest
@testable import KiteloopMobile

final class ConnectionStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    /// The keychain, in memory: account → token.
    private var keychain: [String: String] = [:]

    override func setUp() {
        super.setUp()
        suiteName = "ConnectionStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        keychain = [:]
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeStore(status: OSStatus = errSecSuccess) -> ConnectionStore {
        let store = ConnectionStore(defaults: defaults, tokenReader: { [unowned self] in keychain[$0] })
        store.tokenWriter = { [unowned self] account, value in
            if status == errSecSuccess { keychain[account] = value }
            return status
        }
        store.tokenDeleter = { [unowned self] in keychain[$0] = nil }
        return store
    }

    func testConfiguredIsFalseWhenBaseURLIsEmpty() {
        let store = makeStore()
        store.baseURL = ""
        store.token = "a-token"

        XCTAssertFalse(store.configured)
    }

    func testConfiguredIsFalseWhenTokenIsEmpty() {
        let store = makeStore()
        store.baseURL = "http://100.1.1.1:8787"
        store.token = ""

        XCTAssertFalse(store.configured)
    }

    func testConfiguredIsTrueOnlyWhenBothAreSet() {
        let store = makeStore()
        store.baseURL = "http://100.1.1.1:8787"
        store.token = "a-token"

        XCTAssertTrue(store.configured)
    }

    func testTokenStoreProblemIsSetWhenWriterRefuses() {
        let store = makeStore(status: errSecInteractionNotAllowed)
        store.baseURL = "http://100.1.1.1:8787"
        store.token = "a-token"

        XCTAssertNotNil(store.tokenStoreProblem)
        XCTAssertTrue(store.tokenStoreProblem?.contains("\(errSecInteractionNotAllowed)") ?? false)
        XCTAssertTrue(store.configured)
    }

    func testTokenStoreProblemIsNilWhenWriterSucceeds() {
        let store = makeStore()
        store.token = "a-token"

        XCTAssertNil(store.tokenStoreProblem)
    }

    func testTokenStoreProblemClearsAfterSuccessFollowingRefusal() {
        let store = makeStore()
        store.tokenWriter = { _, _ in errSecInteractionNotAllowed }
        store.token = "a-token"
        XCTAssertNotNil(store.tokenStoreProblem)

        store.tokenWriter = { _, _ in errSecSuccess }
        store.token = "another-token"

        XCTAssertNil(store.tokenStoreProblem)
    }

    func testAPhonePairedBeforeThereWereSeveralMacsOpensOnTheSameMac() {
        defaults.set("http://100.1.1.1:4517", forKey: ConnectionStore.legacyURLKey)
        keychain[ConnectionStore.legacyTokenAccount] = "old-token"

        let store = makeStore()

        XCTAssertEqual(store.macs.count, 1)
        XCTAssertEqual(store.baseURL, "http://100.1.1.1:4517")
        XCTAssertEqual(store.token, "old-token")
        XCTAssertTrue(store.configured)
    }

    func testPairingASecondMacKeepsTheFirstAndMakesTheNewOneCurrent() {
        let store = makeStore()
        store.pair(baseURL: "http://100.1.1.1:4517", token: "home", name: "Studio")
        store.pair(baseURL: "http://100.2.2.2:4517", token: "work", name: "Work MacBook")

        XCTAssertEqual(store.macs.map(\.name), ["Studio", "Work MacBook"])
        XCTAssertEqual(store.current?.name, "Work MacBook")
        XCTAssertEqual(store.token, "work")

        store.select(store.macs[0].id)
        XCTAssertEqual(store.baseURL, "http://100.1.1.1:4517")
        XCTAssertEqual(store.token, "home")
    }

    func testPairingTheSameMacAgainUpdatesItsTokenWithoutADuplicate() {
        let store = makeStore()
        store.pair(baseURL: "http://100.1.1.1:4517", token: "first")
        store.pair(baseURL: "http://100.1.1.1:4517/", token: "rotated")

        XCTAssertEqual(store.macs.count, 1)
        XCTAssertEqual(store.token, "rotated")
        XCTAssertEqual(keychain[store.macs[0].tokenAccount], "rotated")
    }

    func testRemovingAMacRemovesItsKeychainToken() {
        let store = makeStore()
        store.pair(baseURL: "http://100.1.1.1:4517", token: "home")
        store.pair(baseURL: "http://100.2.2.2:4517", token: "work")
        let work = store.macs[1]

        store.remove(work.id)

        XCTAssertNil(keychain[work.tokenAccount])
        XCTAssertEqual(store.macs.count, 1)
        XCTAssertEqual(store.token, "home", "removing the current Mac moves to the next one")
    }

    func testRemovingTheLastMacLeavesThePhoneUnpaired() {
        let store = makeStore()
        store.pair(baseURL: "http://100.1.1.1:4517", token: "home")

        store.remove(store.macs[0].id)

        XCTAssertFalse(store.configured)
        XCTAssertTrue(store.macs.isEmpty)
    }

    func testTheSavedMacsSurviveARelaunch() {
        let store = makeStore()
        store.pair(baseURL: "http://100.1.1.1:4517", token: "home", name: "Studio")
        store.pair(baseURL: "http://100.2.2.2:4517", token: "work", name: "Work MacBook")

        let relaunched = makeStore()

        XCTAssertEqual(relaunched.macs.map(\.name), ["Studio", "Work MacBook"])
        XCTAssertEqual(relaunched.current?.name, "Work MacBook")
        XCTAssertEqual(relaunched.token, "work")
    }

    func testTheWidgetsReadingIsForgottenWhenTheCurrentMacChanges() throws {
        let suite = "connection-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ConnectionStore(defaults: defaults, tokenReader: { _ in "t" })
        store.tokenWriter = { _, _ in errSecSuccess }
        store.tokenDeleter = { _ in }
        var forgotten = 0
        store.currentChanged = { forgotten += 1 }

        store.pair(baseURL: "http://a:4517", token: "t")
        XCTAssertEqual(forgotten, 1)
        store.pair(baseURL: "http://a:4517", token: "t2")
        XCTAssertEqual(forgotten, 1, "the same Mac again is no change")
        store.pair(baseURL: "http://b:4517", token: "t")
        XCTAssertEqual(forgotten, 2)
        store.select(store.macs[0].id)
        XCTAssertEqual(forgotten, 3)
        store.remove(store.macs[1].id)
        XCTAssertEqual(forgotten, 3, "forgetting another Mac leaves the current one's reading")
        store.remove(store.macs[0].id)
        XCTAssertEqual(forgotten, 4)
    }
}
