import Foundation

/// The APNs key the Mac signs pushes with: the `.p8` file, its
/// key id, and the team it belongs to. Set once in Settings → Control API;
/// with none, nothing is pushed.
package struct PushKeyConfig: Codable, Sendable, Equatable {
    package var keyPath: String
    package var keyID: String
    package var teamID: String

    package init(keyPath: String, keyID: String, teamID: String) {
        self.keyPath = keyPath
        self.keyID = keyID
        self.teamID = teamID
    }

    package var isComplete: Bool {
        ![keyPath, keyID, teamID].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}
