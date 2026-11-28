import XCTest
import KiteloopTestSupport
@testable import KiteloopCore
@testable import KiteloopFoundation

/// One credential and where it lives: a file of its own, or a keeper that
/// takes over from the file an earlier version left.
final class SecretSlotTests: XCTestCase {

    private var file: URL!

    override func setUpWithError() throws {
        file = try makeTemporaryDirectory(prefix: "secret-slot").appending(path: "control-token")
    }

    private func mode(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return try XCTUnwrap(attributes[.posixPermissions] as? Int)
    }

    private var fileExists: Bool { FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) }

    // MARK: - A file

    func testAFileSlotKeepsTheCredentialInAFileOnlyItsOwnerMayRead() throws {
        let slot = SecretSlot.file(file)
        XCTAssertNil(try slot.read())

        try slot.write("abc123")

        XCTAssertEqual(try slot.read(), "abc123")
        XCTAssertEqual(try mode(of: file), 0o600)
        XCTAssertEqual(slot.whereabouts, file.path(percentEncoded: false))
    }

    func testAFileIsReadTrimmedAndBytesThatAreNotTextAreNoCredential() throws {
        try Data("  abc123\n".utf8).write(to: file)
        XCTAssertEqual(try SecretSlot.file(file).read(), "abc123")

        try Data([0xFF, 0xFE, 0xFD]).write(to: file)
        XCTAssertNil(try SecretSlot.file(file).read())
    }

    // MARK: - A keeper

    func testAKeptCredentialNeverTouchesTheFile() throws {
        let keeper = MemorySecrets()
        let slot = SecretSlot.kept(in: keeper, replacing: file)
        XCTAssertNil(try slot.read())

        try slot.write("abc123")

        XCTAssertEqual(try slot.read(), "abc123")
        XCTAssertEqual(keeper.kept, [file.path(percentEncoded: false): "abc123"])
        XCTAssertFalse(fileExists)
        XCTAssertTrue(slot.whereabouts.hasPrefix("the Keychain"))
    }

    func testTheFirstReadMovesTheOldFilesCredentialIntoTheKeeper() throws {
        try Data("old-token\n".utf8).write(to: file)
        let keeper = MemorySecrets()
        let slot = SecretSlot.kept(in: keeper, replacing: file)

        XCTAssertEqual(try slot.read(), "old-token")

        XCTAssertEqual(keeper.kept[slot.name], "old-token")
        XCTAssertFalse(fileExists, "the file goes once the keeper holds what was in it")
        XCTAssertEqual(try slot.read(), "old-token")
    }

    func testWhatTheKeeperHoldsWinsOverAFileLeftBehind() throws {
        try Data("stale".utf8).write(to: file)
        let slot = SecretSlot.kept(in: MemorySecrets([file.path(percentEncoded: false): "current"]), replacing: file)

        XCTAssertEqual(try slot.read(), "current")
    }

    func testWritingToAKeeperRemovesTheFileItReplaces() throws {
        try Data("stale".utf8).write(to: file)
        let slot = SecretSlot.kept(in: MemorySecrets([file.path(percentEncoded: false): "current"]), replacing: file)

        try slot.write("rotated")

        XCTAssertEqual(try slot.read(), "rotated")
        XCTAssertFalse(fileExists)
    }

    func testAKeeperThatCannotAnswerIsAnErrorAndNotAnEmptySlot() throws {
        let keeper = MemorySecrets(["x": "y"])
        keeper.refuses = true
        let slot = SecretSlot.kept(in: keeper, replacing: file)

        XCTAssertThrowsError(try slot.read())
        XCTAssertThrowsError(try slot.write("abc123"))
    }

    /// A keeper that takes reads and refuses writes: the old file is all
    /// there is, so it has to survive the attempt to move it.
    private struct ReadOnlyKeeper: SecretKeeping {
        func read(_ name: String) throws -> String? { nil }
        func write(_ value: String, as name: String) throws { throw MemorySecrets.Refused() }
        func remove(_ name: String) throws {}
    }

    func testAnOldFileStaysWhenTheKeeperWillNotTakeIt() throws {
        try Data("old-token".utf8).write(to: file)
        let slot = SecretSlot.kept(in: ReadOnlyKeeper(), replacing: file)

        XCTAssertEqual(try slot.read(), "old-token")
        XCTAssertTrue(fileExists)
    }

    // MARK: - The home slot

    func testAHomeSlotIsAFileUnderTheHomeUntilAKeeperIsInstalled() throws {
        XCTAssertNil(SecretHome.keeper, "a test run installs no keeper")
        let slot = SecretSlot.inHome("control-token")
        XCTAssertEqual(slot.name, KiteloopHome.url.appending(path: ".kiteloop/control-token").path(percentEncoded: false))
        XCTAssertEqual(slot.whereabouts, slot.name)

        SecretHome.keeper = MemorySecrets()
        defer { SecretHome.keeper = nil }
        XCTAssertTrue(SecretSlot.inHome("control-token").whereabouts.hasPrefix("the Keychain"))
    }

    // MARK: - The Keychain itself

    /// Against the real login Keychain, under a service of this test's own
    /// that is emptied again: an item this process wrote is its own to read.
    func testTheKeychainKeepsReplacesAndForgetsACredential() throws {
        let keychain = KeychainSecrets(service: "ai.kasatkin.kiteloop.tests.\(UUID().uuidString)")
        addTeardownBlock { try? keychain.remove("token") }
        XCTAssertNil(try keychain.read("token"))

        try keychain.write("first", as: "token")
        XCTAssertEqual(try keychain.read("token"), "first")

        try keychain.write("second", as: "token")
        XCTAssertEqual(try keychain.read("token"), "second")

        try keychain.remove("token")
        XCTAssertNil(try keychain.read("token"))
        XCTAssertNoThrow(try keychain.remove("token"), "removing nothing is not an error")
    }

    func testAKeychainRefusalCarriesItsStatus() {
        XCTAssertEqual(KeychainRefusal(status: errSecAuthFailed), KeychainRefusal(status: errSecAuthFailed))
        XCTAssertNotEqual(KeychainRefusal(status: errSecAuthFailed).status, errSecSuccess)
    }
}
