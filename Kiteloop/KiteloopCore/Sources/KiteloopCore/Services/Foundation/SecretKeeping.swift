import Foundation
import Security
import os

private let secretLog = Logger(subsystem: "ai.kasatkin.kiteloop", category: "secrets")

/// Somewhere a credential can be kept that a file read cannot reach.
///
/// The control tokens and the provider API keys were plain files under
/// `~/.kiteloop`, which every agent the app spawns can read. A keeper holds
/// them where reading takes more than a path.
package protocol SecretKeeping: Sendable {
    /// What is kept under `name`; nil when nothing is. Throws when the keeper
    /// could not answer — which is not "nothing is kept", and a caller that
    /// treated it so would mint a new credential over the one it could not see.
    func read(_ name: String) throws -> String?
    func write(_ value: String, as name: String) throws
    /// Removes what is kept under `name`. Removing nothing is not an error.
    func remove(_ name: String) throws
}

/// The keeper refused, in the Keychain's own status code.
package struct KeychainRefusal: Error, Equatable {
    package let status: OSStatus

    package init(status: OSStatus) {
        self.status = status
    }
}

/// The user's login Keychain. An item is readable without a prompt only by
/// the program that wrote it: anything else that asks — `security`, run by an
/// agent, included — gets a dialog a person has to answer.
package struct KeychainSecrets: SecretKeeping {
    /// The service every Kiteloop item is filed under.
    package static let service = "ai.kasatkin.kiteloop"

    package let service: String

    package init(service: String = KeychainSecrets.service) {
        self.service = service
    }

    private func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
    }

    package func read(_ name: String) throws -> String? {
        var found: CFTypeRef?
        let asked = query(name).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(asked as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainRefusal(status: status) }
        return (found as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    package func write(_ value: String, as name: String) throws {
        let data = Data(value.utf8)
        var status = SecItemUpdate(query(name) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(name).merging([kSecValueData: data]) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainRefusal(status: status) }
    }

    package func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainRefusal(status: status) }
    }
}

/// The keeper this process files its own credentials with, when it has one.
///
/// Nil until the app installs one at launch, and nil for good in a test run
/// or a tool: those keep the files, so nothing that is not the app itself
/// reaches into the user's Keychain or moves their tokens.
package enum SecretHome {
    private static let installed = OSAllocatedUnfairLock<(any SecretKeeping)?>(initialState: nil)

    package static var keeper: (any SecretKeeping)? {
        get { installed.withLock { $0 } }
        set { installed.withLock { $0 = newValue } }
    }
}

/// One credential and where it lives: a file of its own, or a keeper — which
/// takes over from the file it used to be in the first time it is read.
package struct SecretSlot: Sendable {
    private let file: URL
    private let keeper: (any SecretKeeping)?

    /// A credential in a file only its owner may read.
    package static func file(_ url: URL) -> SecretSlot {
        SecretSlot(file: url, keeper: nil)
    }

    /// A credential in `keeper`, under the path of the file it replaces.
    package static func kept(in keeper: any SecretKeeping, replacing file: URL) -> SecretSlot {
        SecretSlot(file: file, keeper: keeper)
    }

    /// The credential `~/.kiteloop/<fileName>` names: in the installed keeper
    /// when there is one, else in that file.
    package static func inHome(_ fileName: String) -> SecretSlot {
        SecretSlot(file: KiteloopHome.url.appending(path: ".kiteloop").appending(path: fileName),
                   keeper: SecretHome.keeper)
    }

    /// The name the keeper files it under: the path of the file it replaces,
    /// so two homes on one Mac keep two credentials.
    package var name: String { file.path(percentEncoded: false) }

    /// Where a person would look for it, for a message that has to say.
    package var whereabouts: String {
        keeper == nil ? name : "the Keychain (service \(KeychainSecrets.service), account \(name))"
    }

    /// The credential, trimmed; nil when there is none. Throws only when a
    /// keeper could not answer.
    package func read() throws -> String? {
        guard let keeper else { return fileContents }
        if let kept = try keeper.read(name) { return kept }
        guard let inherited = fileContents, !inherited.isEmpty else { return nil }
        takeOver(inherited, into: keeper)
        return inherited
    }

    package func write(_ value: String) throws {
        guard let keeper else {
            // The mode is set at creation rather than by a chmod after, so the
            // file is never briefly readable by anyone else.
            try AtomicFileWriter.write(Data(value.utf8), to: file, mode: 0o600)
            return
        }
        try keeper.write(value, as: name)
        try? FileManager.default.removeItem(at: file)
    }

    /// The file's contents, read strictly: bytes that are not UTF-8 are no
    /// credential, since one decoded lossily would be a wrong one.
    private var fileContents: String? {
        guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Moves a credential found in the old file into the keeper. The file goes
    /// only once the keeper holds it; a keeper that refuses leaves it be.
    private func takeOver(_ inherited: String, into keeper: any SecretKeeping) {
        do {
            try keeper.write(inherited, as: name)
            try FileManager.default.removeItem(at: file)
            secretLog.info("moved \(name, privacy: .public) into the keeper")
        } catch {
            secretLog.error("""
                \(name, privacy: .public) stays a file: \
                \(String(describing: error), privacy: .public)
                """)
        }
    }
}
