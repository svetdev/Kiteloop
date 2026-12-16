import XCTest
import KiteloopCore
import KiteloopTestSupport
@testable import Kiteloop

/// Minting the control API's bearer token for the first time — the path a stock
/// install takes on first launch, as opposed to the rotation covered by
/// `KiteloopControlServerTokenRotationTests`.
///
/// The token authenticates every write endpoint, so the mode the file lands with
/// is the whole protection it has. It used to be written at whatever the umask
/// gave — 0644 on a stock install — and chmod'd afterwards, with both steps
/// `try?`, so a failed chmod left the credential world-readable and said nothing.
///
/// Every case works in a temp directory, never `~/.kiteloop/control-token`, so
/// running the suite does not disturb the developer's own credential.
@MainActor
final class KiteloopControlServerTokenCreationTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory(prefix: "control-token-creation")
    }

    override func tearDownWithError() throws {
        if let directory {
            // Restore write access first: a case that made the directory
            // read-only cannot otherwise be cleaned up.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false)
            )
        }
    }

    func testTokenCreatedAtAFreshPathIsOwnerOnly() throws {
        let url = directory.appending(path: "control-token")

        let token = KiteloopControlServer.loadOrCreateToken(in: .file(url))

        XCTAssertFalse(token.isEmpty)
        XCTAssertEqual(try mode(of: url), 0o600)
    }

    /// First launch has no `~/.kiteloop` at all, so the containing directory has
    /// to be created on the way — and the file still lands owner-only.
    func testTokenCreatedInADirectoryThatDoesNotExistYetIsOwnerOnly() throws {
        let url = directory.appending(path: "never-created/control-token")

        let token = KiteloopControlServer.loadOrCreateToken(in: .file(url))

        XCTAssertEqual(
            try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
            token
        )
        XCTAssertEqual(try mode(of: url), 0o600)
    }

    /// An existing token is adopted, not replaced — otherwise every launch would
    /// be a silent rotation — and its mode is left as it was found.
    func testExistingTokenIsReadBackRatherThanReminted() throws {
        let url = directory.appending(path: "control-token")
        let first = KiteloopControlServer.loadOrCreateToken(in: .file(url))

        let second = KiteloopControlServer.loadOrCreateToken(in: .file(url))

        XCTAssertEqual(second, first)
        XCTAssertEqual(try mode(of: url), 0o600)
    }

    /// The token is read exactly: trimmed, and never decoded lossily — a byte
    /// that is not UTF-8 answers nil rather than a wrong credential.
    func testExactTokenReaderTrimsAndRefusesBytesThatAreNotUTF8() throws {
        let url = directory.appending(path: "control-token")
        try Data("  abc123\n".utf8).write(to: url)
        XCTAssertEqual(KiteloopControlServer.readExactToken(in: .file(url)), "abc123")

        try (Data("abc".utf8) + Data([0xFF])).write(to: url)
        XCTAssertNil(KiteloopControlServer.readExactToken(in: .file(url)))
    }

    /// An empty token file is not a credential, so one is minted in its place.
    func testTokenIsMintedForAnEmptyFile() throws {
        let url = directory.appending(path: "control-token")
        try Data().write(to: url)

        let token = KiteloopControlServer.loadOrCreateToken(in: .file(url))

        XCTAssertFalse(token.isEmpty)
        XCTAssertEqual(KiteloopControlServer.readExactToken(in: .file(url)), token)
    }

    /// The write can fail — a read-only directory, a full disk — and there is
    /// nothing the server can do about it, since the caller has no other
    /// credential to start with. So the token is still returned and the server
    /// still starts; what changed is that the failure is now logged through
    /// `controlLog` instead of being swallowed by `try?`.
    func testTokenIsStillMintedWhenTheFileCannotBeWritten() throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: directory.path(percentEncoded: false)
        )
        let url = directory.appending(path: "control-token")

        let token = KiteloopControlServer.loadOrCreateToken(in: .file(url))

        XCTAssertFalse(token.isEmpty, "the server has to start with some credential")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    private func mode(of url: URL) throws -> Int {
        let attributes = try FileManager.default
            .attributesOfItem(atPath: url.path(percentEncoded: false))
        return try XCTUnwrap(attributes[.posixPermissions] as? Int)
    }

    // MARK: - A keeper in place of the file

    func testATokenMintedIntoAKeeperIsReadBackFromItAndLeavesNoFile() throws {
        let url = directory.appending(path: "control-token")
        let keeper = MemorySecrets()
        let slot = SecretSlot.kept(in: keeper, replacing: url)

        let token = KiteloopControlServer.loadOrCreateToken(in: slot)

        XCTAssertEqual(keeper.kept[slot.name], token)
        XCTAssertEqual(KiteloopControlServer.loadOrCreateToken(in: slot), token)
        XCTAssertEqual(KiteloopControlServer.readExactToken(in: slot), token)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    func testTheTokenAnEarlierVersionLeftInAFileIsKeptAndTheFileGoes() throws {
        let url = directory.appending(path: "control-token")
        try Data("inherited-token\n".utf8).write(to: url)
        let keeper = MemorySecrets()

        let token = KiteloopControlServer.loadOrCreateToken(in: .kept(in: keeper, replacing: url))

        XCTAssertEqual(token, "inherited-token", "clients holding the old token keep working")
        XCTAssertEqual(Array(keeper.kept.values), ["inherited-token"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    /// A keeper that cannot answer may hold a token, so nothing is minted over
    /// it: the run gets a token of its own and what is kept stays as it was.
    func testAKeeperThatCannotAnswerIsNotMintedOver() throws {
        let slotName = directory.appending(path: "control-token").path(percentEncoded: false)
        let keeper = MemorySecrets([slotName: "kept-token"])
        keeper.refuses = true
        let slot = SecretSlot.kept(in: keeper, replacing: directory.appending(path: "control-token"))

        let token = KiteloopControlServer.loadOrCreateToken(in: slot)

        XCTAssertFalse(token.isEmpty)
        XCTAssertNotEqual(token, "kept-token")
        XCTAssertNil(KiteloopControlServer.readExactToken(in: slot))
        XCTAssertEqual(keeper.kept, [slotName: "kept-token"])
    }

    func testRotationIntoAKeeperReplacesWhatItHoldsAndARefusalChangesNothing() async throws {
        let keeper = MemorySecrets()
        let slot = SecretSlot.kept(in: keeper, replacing: directory.appending(path: "control-token"))
        let server = KiteloopControlServer(registry: ControlSessionRegistry(), tokenSlot: slot,
                                           operatorToken: "operator")
        try await eventually("the token to be read") { !server.isWaitingForTokens }
        let first = try XCTUnwrap(keeper.kept[slot.name])

        let fresh = try XCTUnwrap(server.regenerateToken())
        XCTAssertNotEqual(fresh, first)
        XCTAssertEqual(keeper.kept[slot.name], fresh)

        keeper.refuses = true
        XCTAssertNil(server.regenerateToken())
        XCTAssertEqual(keeper.kept[slot.name], fresh)
    }
}
